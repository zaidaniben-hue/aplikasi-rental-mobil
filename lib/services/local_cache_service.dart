import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'local_crypto.dart';
import 'local_key_store.dart';
import 'privacy_security_service.dart';

enum SyncOperationType {
  createBooking('create_booking', 'Booking Sewa'),
  checkOut('check_out', 'Serah Terima (Check-Out)'),
  checkIn('check_in', 'Pengembalian (Check-In)'),
  completeMaintenance('complete_maintenance', 'Penyelesaian Servis'),
  upsertVehicle('upsert_vehicle', 'Simpan Unit Armada'),
  upsertCustomer('upsert_customer', 'Simpan Data Pelanggan'),
  upsertMaintenanceRule('upsert_maintenance_rule', 'Simpan Jadwal Servis'),
  deleteMaintenanceRule('delete_maintenance_rule', 'Hapus Jadwal Servis'),
  anonymizeCustomerPii('anonymize_customer_pii', 'Anonimisasi PII Retensi'),
  upsertManagerPin('upsert_manager_pin', 'Simpan PIN Manajer');

  final String code;
  final String label;
  const SyncOperationType(this.code, this.label);

  static SyncOperationType fromCode(String code) {
    return SyncOperationType.values.firstWhere(
      (e) => e.code == code,
      orElse: () => SyncOperationType.upsertVehicle,
    );
  }
}

class SyncOperation {
  final String id;
  final SyncOperationType type;
  final Map<String, dynamic> payload;
  final DateTime createdAt;
  final int retryCount;
  final String? lastError;

  /// Set once the operation has failed [AppState.maxSyncRetries] times. Dead
  /// letters stay visible in the queue but are no longer retried automatically,
  /// so one poisoned operation cannot block every later one forever.
  final bool isDeadLetter;

  const SyncOperation({
    required this.id,
    required this.type,
    required this.payload,
    required this.createdAt,
    this.retryCount = 0,
    this.lastError,
    this.isDeadLetter = false,
  });

  SyncOperation copyWith({int? retryCount, String? lastError, bool? isDeadLetter}) {
    return SyncOperation(
      id: id,
      type: type,
      payload: payload,
      createdAt: createdAt,
      retryCount: retryCount ?? this.retryCount,
      lastError: lastError ?? this.lastError,
      isDeadLetter: isDeadLetter ?? this.isDeadLetter,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type.code,
    'payload': payload,
    'created_at': createdAt.toIso8601String(),
    'retry_count': retryCount,
    'last_error': lastError,
    'is_dead_letter': isDeadLetter,
  };

  factory SyncOperation.fromJson(Map<String, dynamic> json) {
    return SyncOperation(
      id: json['id']?.toString() ?? '',
      type: SyncOperationType.fromCode(json['type']?.toString() ?? ''),
      payload: Map<String, dynamic>.from(json['payload'] ?? const {}),
      createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ?? DateTime.now(),
      retryCount: (json['retry_count'] as num?)?.toInt() ?? 0,
      lastError: json['last_error']?.toString(),
      isDeadLetter: json['is_dead_letter'] == true,
    );
  }
}

class CachedAppSnapshot {
  final List<Vehicle> vehicles;
  final List<Customer> customers;
  final List<MaintenanceRule> maintenanceRules;
  final List<Rental> rentals;
  final List<Inspection> inspections;
  final DateTime cachedAt;
  final DateTime? lastSyncedAt;

  const CachedAppSnapshot({
    required this.vehicles,
    required this.customers,
    required this.maintenanceRules,
    required this.rentals,
    required this.inspections,
    required this.cachedAt,
    this.lastSyncedAt,
  });
}

/// Offline-first local cache backed by SharedPreferences.
///
/// The entire snapshot and pending-sync queue are AES-256-GCM encrypted at
/// rest, with the account scope bound in as associated data. The encryption
/// key lives in the platform keystore. On web the cache is memory-only so no
/// customer PII is written to `localStorage`.
class LocalCacheService {
  LocalCacheService({LocalKeyStore? keyStore, bool? enablePersistence})
      : _keyStore = keyStore ?? SecureLocalKeyStore(),
        _enablePersistence = enablePersistence ?? !kIsWeb;

  static const String _snapshotKeyPrefix = 'rentdesk_offline_snapshot_v3_';
  static const String _queueKeyPrefix = 'rentdesk_pending_sync_queue_v3_';
  static const String _legacyV1SnapshotKey = 'rentdesk_offline_snapshot_v1';
  static const String _legacyV1QueueKey = 'rentdesk_pending_sync_queue_v1';
  static const String _legacySnapshotKeyPrefix = 'rentdesk_offline_snapshot_v2_';
  static const String _legacyQueueKeyPrefix = 'rentdesk_pending_sync_queue_v2_';

  final LocalKeyStore _keyStore;
  final bool _enablePersistence;
  Future<void>? _initFuture;

  String _scopeHash(String accountKey) {
    final normalized = accountKey.trim().toLowerCase();
    if (normalized.isEmpty) return 'default';
    return PrivacySecurityService.hashNik(normalized).substring(0, 16);
  }

  String _snapshotKey(String accountKey) => '$_snapshotKeyPrefix${_scopeHash(accountKey)}';
  String _queueKey(String accountKey) => '$_queueKeyPrefix${_scopeHash(accountKey)}';

  String _associatedData(String accountKey) =>
      'rentdesk-local-cache:${_scopeHash(accountKey)}';

  @visibleForTesting
  String debugSnapshotStorageKey(String accountKey) => _snapshotKey(accountKey);

  @visibleForTesting
  String debugQueueStorageKey(String accountKey) => _queueKey(accountKey);

  Future<SharedPreferences?> _prefs() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (e) {
      debugPrint('LocalCacheService SharedPreferences unavailable: $e');
      return null;
    }
  }

  Future<void> _ensureInitialized() async {
    final existing = _initFuture;
    if (existing != null) return existing;

    final future = _removeLegacyCaches().then((ok) {
      // A transient failure (e.g. SharedPreferences unavailable) must not
      // permanently disable legacy cleanup for this instance.
      if (!ok) _initFuture = null;
    });
    _initFuture = future;
    return future;
  }

  /// Older caches (v1 sealed-PII with a hardcoded key, v2 hardcoded-key) must
  /// not survive the upgrade. Delete every legacy blob so no weakly-protected
  /// PII remains. Returns false when the store was unavailable.
  Future<bool> _removeLegacyCaches() async {
    final prefs = await _prefs();
    if (prefs == null) return false;
    final legacyKeys = prefs.getKeys().where(
          (key) =>
              key == _legacyV1SnapshotKey ||
              key == _legacyV1QueueKey ||
              key.startsWith(_legacySnapshotKeyPrefix) ||
              key.startsWith(_legacyQueueKeyPrefix),
        );
    for (final key in legacyKeys.toList()) {
      await prefs.remove(key);
    }
    return true;
  }

  // ---------------------------------------------------------------------------
  // Manager-view PIN (device-level, deliberately NOT account-scoped)
  // ---------------------------------------------------------------------------
  // Only the SHA-256 hash is stored, and it must survive logout so the gate
  // keeps working on this browser. `clearAll` therefore never touches it.

  static const String _managerPinHashKey = 'rentdesk_manager_pin_hash_v1';

  /// Stores the PIN hash for this device. A null/blank hash clears it (back to
  /// the build-time default PIN).
  Future<void> saveManagerPinHash(String? hash) async {
    final prefs = await _prefs();
    if (prefs == null) return;
    final trimmed = hash?.trim() ?? '';
    try {
      if (trimmed.isEmpty) {
        await prefs.remove(_managerPinHashKey);
      } else {
        await prefs.setString(_managerPinHashKey, trimmed);
      }
    } catch (e) {
      debugPrint('LocalCacheService saveManagerPinHash error: $e');
    }
  }

  /// Returns the PIN hash stored on this device, or null when none is set.
  Future<String?> loadManagerPinHash() async {
    final prefs = await _prefs();
    if (prefs == null) return null;
    try {
      final value = prefs.getString(_managerPinHashKey)?.trim() ?? '';
      return value.isEmpty ? null : value;
    } catch (e) {
      debugPrint('LocalCacheService loadManagerPinHash error: $e');
      return null;
    }
  }

  Future<Uint8List?> _key() => _keyStore.getOrCreateKey();

  Future<String?> _encryptForAccount(String plainText, String accountKey) async {
    final key = await _key();
    if (key == null) return null;
    return LocalCrypto.encrypt(
      plainText,
      key: key,
      associatedData: _associatedData(accountKey),
    );
  }

  Future<String?> _decryptForAccount(String raw, String accountKey) async {
    final key = await _key();
    if (key == null) return null;
    return LocalCrypto.decrypt(
      raw,
      key: key,
      associatedData: _associatedData(accountKey),
    );
  }

  List<Customer> _redactExpiredCustomers(Iterable<Customer> customers) {
    final now = DateTime.now();
    return customers.map((customer) {
      if (PrivacySecurityService.isRetentionExpired(customer, now: now)) {
        return PrivacySecurityService.anonymizeCustomer(customer);
      }
      return customer;
    }).toList();
  }

  Future<void> saveSnapshot({
    String accountKey = 'default',
    required List<Vehicle> vehicles,
    required List<Customer> customers,
    required List<MaintenanceRule> maintenanceRules,
    required List<Rental> rentals,
    required List<Inspection> inspections,
    DateTime? lastSyncedAt,
  }) async {
    await _ensureInitialized();
    if (!_enablePersistence) return;

    final prefs = await _prefs();
    if (prefs == null) return;

    final safeCustomers = _redactExpiredCustomers(customers);
    final payload = {
      'cached_at': DateTime.now().toIso8601String(),
      if (lastSyncedAt != null) 'last_synced_at': lastSyncedAt.toIso8601String(),
      'vehicles': vehicles.map((v) => v.toJson()).toList(),
      'customers': safeCustomers.map((c) => c.toJson()).toList(),
      'maintenance_rules': maintenanceRules.map((r) => r.toJson()).toList(),
      'rentals': rentals.map((r) => r.toJson()).toList(),
      'inspections': inspections.map((i) => i.toJson()).toList(),
    };

    final encrypted = await _encryptForAccount(jsonEncode(payload), accountKey);
    if (encrypted == null) return;
    await prefs.setString(_snapshotKey(accountKey), encrypted);
  }

  Future<CachedAppSnapshot?> loadSnapshot({String accountKey = 'default'}) async {
    await _ensureInitialized();
    if (!_enablePersistence) return null;

    final prefs = await _prefs();
    if (prefs == null) return null;

    final storageKey = _snapshotKey(accountKey);
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return null;

    final decrypted = await _decryptForAccount(raw, accountKey);
    if (decrypted == null) {
      // Tampered, wrong key, or an old plaintext value: discard and re-sync.
      await prefs.remove(storageKey);
      return null;
    }

    try {
      final decoded = Map<String, dynamic>.from(jsonDecode(decrypted));
      final vehicles = (decoded['vehicles'] as List? ?? [])
          .map((e) => Vehicle.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      final customers = (decoded['customers'] as List? ?? [])
          .map((e) => Customer.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      final rules = (decoded['maintenance_rules'] as List? ?? [])
          .map((e) => MaintenanceRule.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      final rentals = (decoded['rentals'] as List? ?? [])
          .map((e) => Rental.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      final inspections = (decoded['inspections'] as List? ?? [])
          .map((e) => Inspection.fromJson(Map<String, dynamic>.from(e)))
          .toList();

      for (final r in rentals) {
        r.vehicle ??= vehicles.where((v) => v.id == r.vehicleId).firstOrNull;
        r.customer ??= customers.where((c) => c.id == r.customerId).firstOrNull;
      }

      return CachedAppSnapshot(
        vehicles: vehicles,
        customers: _redactExpiredCustomers(customers),
        maintenanceRules: rules,
        rentals: rentals,
        inspections: inspections,
        cachedAt: DateTime.tryParse(decoded['cached_at']?.toString() ?? '') ?? DateTime.now(),
        lastSyncedAt: decoded['last_synced_at'] != null
            ? DateTime.tryParse(decoded['last_synced_at'].toString())
            : null,
      );
    } catch (e) {
      debugPrint('LocalCacheService failed to parse snapshot: $e');
      await prefs.remove(storageKey);
      return null;
    }
  }

  Future<List<SyncOperation>> loadQueue({String accountKey = 'default'}) async {
    await _ensureInitialized();
    if (!_enablePersistence) return [];

    final prefs = await _prefs();
    if (prefs == null) return [];

    final storageKey = _queueKey(accountKey);
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return [];

    final decrypted = await _decryptForAccount(raw, accountKey);
    if (decrypted == null) {
      await prefs.remove(storageKey);
      return [];
    }

    try {
      final list = jsonDecode(decrypted) as List;
      return list
          .map((e) => SyncOperation.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (e) {
      debugPrint('LocalCacheService failed to parse queue: $e');
      await prefs.remove(storageKey);
      return [];
    }
  }

  Future<void> saveQueue(List<SyncOperation> operations, {String accountKey = 'default'}) async {
    await _ensureInitialized();
    if (!_enablePersistence) return;

    final prefs = await _prefs();
    if (prefs == null) return;

    final serialized = operations.map((op) => op.toJson()).toList();
    final encrypted = await _encryptForAccount(jsonEncode(serialized), accountKey);
    if (encrypted == null) return;
    await prefs.setString(_queueKey(accountKey), encrypted);
  }

  /// Removes this account's cached snapshot and (unless [keepQueue] is true)
  /// its pending sync queue.
  ///
  /// Logout keeps the queue: unsynced rentals are real work, and the queue is
  /// stored encrypted under this account's scope, so it is unreadable to any
  /// other account on the device.
  Future<void> clearAll({String accountKey = 'default', bool keepQueue = false}) async {
    await _ensureInitialized();
    final prefs = await _prefs();
    if (prefs == null) return;

    await prefs.remove(_snapshotKey(accountKey));
    if (!keepQueue) {
      await prefs.remove(_queueKey(accountKey));
    }
    // Also clear any legacy leftovers for the same account.
    await prefs.remove(_legacyV1SnapshotKey);
    await prefs.remove(_legacyV1QueueKey);
    await prefs.remove('$_legacySnapshotKeyPrefix${_scopeHash(accountKey)}');
    await prefs.remove('$_legacyQueueKeyPrefix${_scopeHash(accountKey)}');
  }
}
