import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/models.dart';
import 'privacy_security_service.dart';

enum SyncOperationType {
  createBooking('create_booking', 'Booking Sewa'),
  checkOut('check_out', 'Serah Terima (Check-Out)'),
  checkIn('check_in', 'Pengembalian (Check-In)'),
  completeMaintenance('complete_maintenance', 'Penyelesaian Servis'),
  upsertVehicle('upsert_vehicle', 'Simpan Unit Armada'),
  upsertCustomer('upsert_customer', 'Simpan Data Pelanggan'),
  anonymizeCustomerPii('anonymize_customer_pii', 'Anonimisasi PII Retensi');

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

  const SyncOperation({
    required this.id,
    required this.type,
    required this.payload,
    required this.createdAt,
    this.retryCount = 0,
    this.lastError,
  });

  SyncOperation copyWith({int? retryCount, String? lastError}) {
    return SyncOperation(
      id: id,
      type: type,
      payload: payload,
      createdAt: createdAt,
      retryCount: retryCount ?? this.retryCount,
      lastError: lastError ?? this.lastError,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type.code,
    'payload': payload,
    'created_at': createdAt.toIso8601String(),
    'retry_count': retryCount,
    'last_error': lastError,
  };

  factory SyncOperation.fromJson(Map<String, dynamic> json) {
    return SyncOperation(
      id: json['id']?.toString() ?? '',
      type: SyncOperationType.fromCode(json['type']?.toString() ?? ''),
      payload: Map<String, dynamic>.from(json['payload'] ?? const {}),
      createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ?? DateTime.now(),
      retryCount: (json['retry_count'] as num?)?.toInt() ?? 0,
      lastError: json['last_error']?.toString(),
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
/// Customer identity fields are encrypted via PrivacySecurityService before persistence.
class LocalCacheService {
  static const String _snapshotKey = 'rentdesk_offline_snapshot_v1';
  static const String _queueKey = 'rentdesk_pending_sync_queue_v1';

  Future<SharedPreferences?> _prefs() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (e) {
      debugPrint('LocalCacheService SharedPreferences unavailable: $e');
      return null;
    }
  }

  Future<void> saveSnapshot({
    required List<Vehicle> vehicles,
    required List<Customer> customers,
    required List<MaintenanceRule> maintenanceRules,
    required List<Rental> rentals,
    required List<Inspection> inspections,
    DateTime? lastSyncedAt,
  }) async {
    final prefs = await _prefs();
    if (prefs == null) return;

    final payload = {
      'cached_at': DateTime.now().toIso8601String(),
      if (lastSyncedAt != null) 'last_synced_at': lastSyncedAt.toIso8601String(),
      'vehicles': vehicles.map((v) => v.toJson()).toList(),
      // Encrypt sensitive NIK/SIM/KTP fields before persisting locally
      'customers': customers.map(PrivacySecurityService.sealCustomerJson).toList(),
      'maintenance_rules': maintenanceRules.map((r) => r.toJson()).toList(),
      'rentals': rentals.map((r) => r.toJson()).toList(),
      'inspections': inspections.map((i) => i.toJson()).toList(),
    };

    await prefs.setString(_snapshotKey, jsonEncode(payload));
  }

  Future<CachedAppSnapshot?> loadSnapshot() async {
    final prefs = await _prefs();
    if (prefs == null) return null;

    final raw = prefs.getString(_snapshotKey);
    if (raw == null || raw.isEmpty) return null;

    try {
      final decoded = Map<String, dynamic>.from(jsonDecode(raw));
      final vehicles = (decoded['vehicles'] as List? ?? [])
          .map((e) => Vehicle.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      final customers = (decoded['customers'] as List? ?? [])
          .map((e) => PrivacySecurityService.unsealCustomerJson(Map<String, dynamic>.from(e)))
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
        customers: customers,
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
      return null;
    }
  }

  Future<List<SyncOperation>> loadQueue() async {
    final prefs = await _prefs();
    if (prefs == null) return [];

    final raw = prefs.getString(_queueKey);
    if (raw == null || raw.isEmpty) return [];

    try {
      final list = jsonDecode(raw) as List;
      return list.map((e) {
        final op = SyncOperation.fromJson(Map<String, dynamic>.from(e));
        if (op.type == SyncOperationType.upsertCustomer && op.payload['customer'] is Map) {
          final customerMap = Map<String, dynamic>.from(op.payload['customer']);
          final unsealed = PrivacySecurityService.unsealCustomerJson(customerMap);
          return SyncOperation(
            id: op.id,
            type: op.type,
            payload: {'customer': unsealed.toJson()},
            createdAt: op.createdAt,
            retryCount: op.retryCount,
            lastError: op.lastError,
          );
        }
        return op;
      }).toList();
    } catch (e) {
      debugPrint('LocalCacheService failed to parse queue: $e');
      return [];
    }
  }

  Future<void> saveQueue(List<SyncOperation> operations) async {
    final prefs = await _prefs();
    if (prefs == null) return;

    final serialized = operations.map((op) {
      if (op.type == SyncOperationType.upsertCustomer && op.payload['customer'] is Map) {
        final customer = Customer.fromJson(Map<String, dynamic>.from(op.payload['customer']));
        return SyncOperation(
          id: op.id,
          type: op.type,
          payload: {'customer': PrivacySecurityService.sealCustomerJson(customer)},
          createdAt: op.createdAt,
          retryCount: op.retryCount,
          lastError: op.lastError,
        ).toJson();
      }
      return op.toJson();
    }).toList();

    await prefs.setString(_queueKey, jsonEncode(serialized));
  }

  Future<void> clearAll() async {
    final prefs = await _prefs();
    if (prefs == null) return;
    await prefs.remove(_snapshotKey);
    await prefs.remove(_queueKey);
  }
}
