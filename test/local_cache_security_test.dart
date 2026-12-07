import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rentdesk/models/models.dart';
import 'package:rentdesk/services/local_cache_service.dart';
import 'package:rentdesk/services/local_crypto.dart';
import 'package:rentdesk/services/local_key_store.dart';

import 'support/test_cache.dart';

Customer _customer({
  String id = 'cust-1',
  String nik = '3201019908870004',
  String fullName = 'Siti Rahma',
  String phone = '081987654321',
  DateTime? retentionExpiresAt,
}) {
  return Customer(
    id: id,
    nik: nik,
    fullName: fullName,
    simNumber: '870811223344',
    phoneNumber: phone,
    address: 'Jl. Merdeka No. 10',
    retentionExpiresAt: retentionExpiresAt,
  );
}

Vehicle _vehicle({String id = 'veh-1'}) {
  return Vehicle(
    id: id,
    plateNumber: 'B 1234 XYZ',
    vin: 'VIN-0001',
    engineNumber: 'ENG-0001',
    brand: 'Toyota',
    model: 'Avanza',
    yearMade: 2022,
    transmission: 'OTOMATIS',
    fuelType: 'BENSIN',
    category: 'MPV',
    odometerCurrent: 42000,
    status: VehicleStatus.tersedia,
    dailyRate: 400000,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('snapshot and sync queue are encrypted at rest with AES-256-GCM', () async {
    final account = 'owner@rentdesk.id';
    final service = createTestLocalCacheService();
    final customer = _customer();
    final vehicle = _vehicle();

    await service.saveSnapshot(
      accountKey: account,
      vehicles: [vehicle],
      customers: [customer],
      maintenanceRules: const [],
      rentals: const [],
      inspections: const [],
    );
    await service.saveQueue(
      [
        SyncOperation(
          id: 'op-1',
          type: SyncOperationType.createBooking,
          payload: {
            'customer_id': customer.id,
            'vehicle_id': vehicle.id,
            'notes': 'NIK ${customer.nik}',
          },
          createdAt: DateTime.utc(2026, 1, 1),
        ),
      ],
      accountKey: account,
    );

    final prefs = await SharedPreferences.getInstance();
    final rawSnapshot =
        prefs.getString(service.debugSnapshotStorageKey(account))!;
    final rawQueue = prefs.getString(service.debugQueueStorageKey(account))!;

    expect(LocalCrypto.isEnvelope(rawSnapshot), isTrue);
    expect(LocalCrypto.isEnvelope(rawQueue), isTrue);
    expect(rawSnapshot.contains(customer.nik), isFalse);
    expect(rawSnapshot.contains(customer.fullName), isFalse);
    expect(rawSnapshot.contains(customer.phoneNumber), isFalse);
    expect(rawQueue.contains(customer.nik), isFalse);

    final loaded = await service.loadSnapshot(accountKey: account);
    expect(loaded, isNotNull);
    expect(loaded!.customers.single.nik, customer.nik);
    expect(loaded.customers.single.fullName, customer.fullName);
    expect(loaded.vehicles.single.id, vehicle.id);

    final queue = await service.loadQueue(accountKey: account);
    expect(queue.single.type, SyncOperationType.createBooking);
    expect(queue.single.payload['notes'], 'NIK ${customer.nik}');
  });

  test('tampered ciphertext is rejected and the cache is discarded', () async {
    final account = 'owner@rentdesk.id';
    final service = createTestLocalCacheService();
    await service.saveSnapshot(
      accountKey: account,
      vehicles: [_vehicle()],
      customers: [_customer()],
      maintenanceRules: const [],
      rentals: const [],
      inspections: const [],
    );

    final prefs = await SharedPreferences.getInstance();
    final storageKey = service.debugSnapshotStorageKey(account);
    final envelope = prefs.getString(storageKey)!;
    final parts = envelope.substring(LocalCrypto.envelopePrefix.length).split(':');
    final cipherText = Uint8List.fromList(base64Decode(parts[1]));
    cipherText[0] ^= 0xFF;
    final tampered =
        '${LocalCrypto.envelopePrefix}${parts[0]}:${base64Encode(cipherText)}';
    await prefs.setString(storageKey, tampered);

    expect(await service.loadSnapshot(accountKey: account), isNull);
    expect(prefs.getString(storageKey), isNull);
  });

  test('a blob cannot be decrypted under another account scope', () async {
    final accountA = 'a@rentdesk.id';
    final accountB = 'b@rentdesk.id';
    final service = createTestLocalCacheService();
    await service.saveSnapshot(
      accountKey: accountA,
      vehicles: [_vehicle()],
      customers: [_customer()],
      maintenanceRules: const [],
      rentals: const [],
      inspections: const [],
    );

    final prefs = await SharedPreferences.getInstance();
    final blob = prefs.getString(service.debugSnapshotStorageKey(accountA))!;
    await prefs.setString(service.debugSnapshotStorageKey(accountB), blob);

    expect(await service.loadSnapshot(accountKey: accountB), isNull);
    expect(prefs.getString(service.debugSnapshotStorageKey(accountB)), isNull);
    // The original owner's cache is untouched.
    expect(await service.loadSnapshot(accountKey: accountA), isNotNull);
  });

  test('expired customer PII is only persisted in anonymized form', () async {
    final account = 'owner@rentdesk.id';
    final service = createTestLocalCacheService();
    final expired = _customer(
      retentionExpiresAt: DateTime.now().subtract(const Duration(days: 5)),
    );

    await service.saveSnapshot(
      accountKey: account,
      vehicles: [_vehicle()],
      customers: [expired],
      maintenanceRules: const [],
      rentals: const [],
      inspections: const [],
    );

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(service.debugSnapshotStorageKey(account))!;
    expect(raw.contains(expired.nik), isFalse);

    final loaded = await service.loadSnapshot(accountKey: account);
    final anonymized = loaded!.customers.single;
    expect(anonymized.isPiiAnonymized, isTrue);
    expect(anonymized.nik.startsWith('ANON-'), isTrue);
    expect(anonymized.simNumber, 'REDACTED');
  });

  test('clearAll removes the snapshot and queue for an account', () async {
    final account = 'owner@rentdesk.id';
    final service = createTestLocalCacheService();
    await service.saveSnapshot(
      accountKey: account,
      vehicles: [_vehicle()],
      customers: [_customer()],
      maintenanceRules: const [],
      rentals: const [],
      inspections: const [],
    );
    await service.saveQueue(
      [
        SyncOperation(
          id: 'op-1',
          type: SyncOperationType.createBooking,
          payload: const {},
          createdAt: DateTime.utc(2026, 1, 1),
        ),
      ],
      accountKey: account,
    );

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(service.debugSnapshotStorageKey(account)), isNotNull);
    expect(prefs.getString(service.debugQueueStorageKey(account)), isNotNull);

    await service.clearAll(accountKey: account);

    expect(prefs.getString(service.debugSnapshotStorageKey(account)), isNull);
    expect(prefs.getString(service.debugQueueStorageKey(account)), isNull);
    expect(await service.loadSnapshot(accountKey: account), isNull);
    expect(await service.loadQueue(accountKey: account), isEmpty);
  });

  test('clearAll can keep the encrypted queue for a later login', () async {
    final account = 'owner@rentdesk.id';
    final service = createTestLocalCacheService();
    await service.saveSnapshot(
      accountKey: account,
      vehicles: [_vehicle()],
      customers: [_customer()],
      maintenanceRules: const [],
      rentals: const [],
      inspections: const [],
    );
    await service.saveQueue(
      [
        SyncOperation(
          id: 'op-1',
          type: SyncOperationType.createBooking,
          payload: const {'rental_id': 'r-1'},
          createdAt: DateTime.utc(2026, 1, 1),
          retryCount: 2,
          lastError: 'timeout',
        ),
      ],
      accountKey: account,
    );

    await service.clearAll(accountKey: account, keepQueue: true);

    expect(await service.loadSnapshot(accountKey: account), isNull);
    final queue = await service.loadQueue(accountKey: account);
    expect(queue.single.id, 'op-1');
    expect(queue.single.retryCount, 2);
    expect(queue.single.lastError, 'timeout');
  });

  test('persistence can be disabled so nothing reaches the platform store', () async {
    final service = LocalCacheService(
      keyStore: FixedLocalKeyStore(testCacheKey),
      enablePersistence: false,
    );

    await service.saveSnapshot(
      accountKey: 'owner@rentdesk.id',
      vehicles: [_vehicle()],
      customers: [_customer()],
      maintenanceRules: const [],
      rentals: const [],
      inspections: const [],
    );

    expect(await service.loadSnapshot(accountKey: 'owner@rentdesk.id'), isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getKeys().any(
            (key) => key.startsWith('rentdesk_offline_snapshot_v3_'),
          ),
      isFalse,
    );
  });

  test('legacy v1/v2 cache blobs are deleted on first use', () async {
    SharedPreferences.setMockInitialValues({
      'rentdesk_offline_snapshot_v1': '{"nik":"legacy"}',
      'rentdesk_pending_sync_queue_v1': '[]',
      'rentdesk_offline_snapshot_v2_deadbeef': 'enc:v1:legacy',
      'rentdesk_pending_sync_queue_v2_deadbeef': 'enc:v1:legacy',
      'unrelated_key': 'keep-me',
    });

    final service = createTestLocalCacheService();
    await service.loadSnapshot(accountKey: 'owner@rentdesk.id');

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('rentdesk_offline_snapshot_v1'), isNull);
    expect(prefs.getString('rentdesk_pending_sync_queue_v1'), isNull);
    expect(prefs.getString('rentdesk_offline_snapshot_v2_deadbeef'), isNull);
    expect(prefs.getString('rentdesk_pending_sync_queue_v2_deadbeef'), isNull);
    expect(prefs.getString('unrelated_key'), 'keep-me');
  });

  test('wrong key cannot decrypt an envelope', () {
    final encrypted = LocalCrypto.encrypt(
      'secret',
      key: Uint8List.fromList(List<int>.filled(32, 1)),
      associatedData: 'acct-a',
    );
    final wrongKey = Uint8List.fromList(List<int>.filled(32, 2));

    expect(
      LocalCrypto.decrypt(
        encrypted,
        key: wrongKey,
        associatedData: 'acct-a',
      ),
      isNull,
    );
    expect(
      LocalCrypto.decrypt(
        encrypted,
        key: Uint8List.fromList(List<int>.filled(32, 1)),
        associatedData: 'acct-b',
      ),
      isNull,
    );
    expect(
      LocalCrypto.decrypt(
        encrypted,
        key: Uint8List.fromList(List<int>.filled(32, 1)),
        associatedData: 'acct-a',
      ),
      'secret',
    );
  });
}
