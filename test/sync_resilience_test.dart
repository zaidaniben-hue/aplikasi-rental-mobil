import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentdesk/models/models.dart';
import 'package:rentdesk/providers/app_state.dart';
import 'package:rentdesk/services/connectivity_service.dart';
import 'package:rentdesk/services/supabase_service.dart';

import 'support/test_cache.dart';

class _SyncFakeSupabase extends SupabaseService {
  _SyncFakeSupabase({this.remoteVehicles = const []}) : super.forTesting();

  List<Vehicle> remoteVehicles;
  bool failFetches = false;
  bool failBookingRpc = false;
  int bookingAttempts = 0;

  @override
  bool get isConnected => true;

  @override
  Future<bool> seedDatabaseIfEmpty({
    required List<Vehicle> vehicles,
    required List<Customer> customers,
    required List<MaintenanceRule> rules,
    required List<Rental> rentals,
    required List<Inspection> inspections,
  }) async =>
      false;

  @override
  Future<List<Vehicle>?> fetchVehicles() async =>
      failFetches ? null : remoteVehicles;

  @override
  Future<List<Customer>?> fetchCustomers() async =>
      failFetches ? null : const [];

  @override
  Future<List<MaintenanceRule>?> fetchMaintenanceRules() async =>
      failFetches ? null : const [];

  @override
  Future<List<Rental>?> fetchRentals() async => failFetches ? null : const [];

  @override
  Future<List<Inspection>?> fetchInspections() async =>
      failFetches ? null : const [];

  @override
  Future<Map<String, dynamic>> createBookingRpc({
    required String customerId,
    required String vehicleId,
    required DateTime startTime,
    required DateTime plannedEndTime,
    double downPayment = 0,
    double depositAmount = 0,
    String? notes,
    String? clientRequestId,
    String? rentalId,
  }) async {
    bookingAttempts++;
    if (failBookingRpc) {
      throw Exception('server down');
    }
    return {'success': true};
  }
}

Vehicle _remoteVehicle() => Vehicle(
      id: 'remote-veh-1',
      plateNumber: 'B 9999 SRV',
      vin: 'VIN-REMOTE-1',
      engineNumber: 'ENG-REMOTE-1',
      brand: 'Honda',
      model: 'Brio',
      yearMade: 2023,
      transmission: 'OTOMATIS',
      fuelType: 'BENSIN',
      category: 'CITY_CAR',
      odometerCurrent: 12000,
      status: VehicleStatus.tersedia,
      dailyRate: 350000,
    );

AppState _buildState(SupabaseService supabase) => AppState(
      localCacheService: createTestLocalCacheService(),
      connectivityService: ConnectivityService(customProbe: () async => true),
      supabaseService: supabase,
      enableAutoMonitor: false,
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('a failed fetch keeps last-known-good data instead of wiping it', () async {
    final fake = _SyncFakeSupabase(remoteVehicles: [_remoteVehicle()]);
    final state = _buildState(fake);
    await state.loadInitialData();

    await state.syncWithSupabase();
    expect(state.syncError, isNull);
    expect(state.vehicles.any((v) => v.id == 'remote-veh-1'), isTrue);

    fake.failFetches = true;
    await state.syncWithSupabase();

    expect(state.vehicles.any((v) => v.id == 'remote-veh-1'), isTrue);
    expect(state.vehicles, isNotEmpty);
    expect(state.syncError, contains('Gagal mengambil data'));
  });

  test('an empty successful read does not raise a sync error (unlike a failure)', () async {
    final fake = _SyncFakeSupabase(remoteVehicles: [_remoteVehicle()]);
    final state = _buildState(fake);
    await state.loadInitialData();

    await state.syncWithSupabase();
    expect(state.vehicles.any((v) => v.id == 'remote-veh-1'), isTrue);

    // Demo accounts keep their local seed when the server is empty; Google
    // accounts would adopt the empty result. Either way, empty != failure.
    fake.remoteVehicles = const [];
    await state.syncWithSupabase();
    expect(state.syncError, isNull);

    fake.failFetches = true;
    await state.syncWithSupabase();
    expect(state.syncError, contains('Gagal mengambil data'));
  });

  test('repeated failures become a dead letter and stop retrying', () async {
    final fake = _SyncFakeSupabase()..failBookingRpc = true;
    final state = _buildState(fake);
    await state.loadInitialData();

    final customer = state.customers.firstWhere((c) => !c.isBlacklisted);
    final vehicle = state.vehicles.firstWhere((v) => v.status == VehicleStatus.tersedia);
    final error = state.createBooking(
      customerId: customer.id,
      vehicleId: vehicle.id,
      startTime: DateTime.now().add(const Duration(days: 2)),
      plannedEndTime: DateTime.now().add(const Duration(days: 4)),
      dailyRate: vehicle.dailyRate,
    );
    expect(error, isNull);

    // Let the immediate enqueue attempt finish, then keep retrying.
    for (var i = 0; i < AppState.maxSyncRetries + 2; i++) {
      await Future<void>.delayed(Duration.zero);
      await state.flushPendingSyncQueue();
    }

    expect(state.failedSyncCount, 1);
    expect(state.pendingSyncQueue.single.isDeadLetter, isTrue);
    expect(state.pendingSyncQueue.single.retryCount, AppState.maxSyncRetries);

    final attemptsAtDeadLetter = fake.bookingAttempts;
    await state.flushPendingSyncQueue();
    expect(fake.bookingAttempts, attemptsAtDeadLetter);

    await state.clearFailedSyncOperations();
    expect(state.failedSyncCount, 0);
    expect(state.pendingSyncCount, 0);
  });

  test('booking with unknown ids returns a domain error instead of throwing', () async {
    final state = _buildState(_SyncFakeSupabase());
    await state.loadInitialData();

    final vehicle = state.vehicles.first;
    final missingCustomer = state.createBooking(
      customerId: 'does-not-exist',
      vehicleId: vehicle.id,
      startTime: DateTime.now().add(const Duration(days: 2)),
      plannedEndTime: DateTime.now().add(const Duration(days: 4)),
      dailyRate: vehicle.dailyRate,
    );
    expect(missingCustomer, contains('Pelanggan tidak ditemukan'));

    final customer = state.customers.first;
    final missingVehicle = state.createBooking(
      customerId: customer.id,
      vehicleId: 'does-not-exist',
      startTime: DateTime.now().add(const Duration(days: 2)),
      plannedEndTime: DateTime.now().add(const Duration(days: 4)),
      dailyRate: 100000,
    );
    expect(missingVehicle, isNotNull);
  });

  test('checkout and check-in with unknown rental ids return errors', () async {
    final state = _buildState(_SyncFakeSupabase());
    await state.loadInitialData();

    expect(
      state.processCheckOut(
        rentalId: 'missing-rental',
        odometerStart: 1,
        fuelLevel: 8,
        defects: const [],
      ),
      contains('tidak ditemukan'),
    );

    final result = state.processCheckIn(
      rentalId: 'missing-rental',
      odometerEnd: 1,
      fuelLevelEnd: 8,
      actualEndTime: DateTime.now(),
      defectsEnd: const [],
    );
    expect(result?['error'], contains('tidak ditemukan'));
  });
}
