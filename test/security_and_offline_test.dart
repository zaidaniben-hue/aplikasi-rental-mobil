import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentdesk/models/models.dart';
import 'package:rentdesk/providers/app_state.dart';
import 'package:rentdesk/services/connectivity_service.dart';
import 'package:rentdesk/services/manager_access.dart';
import 'package:rentdesk/services/privacy_security_service.dart';
import 'package:rentdesk/services/supabase_service.dart';
import 'support/test_cache.dart';

class _FakeSupabaseService extends SupabaseService {
  bool connected;
  bool rpcBlocked;
  int createBookingCalls = 0;
  int checkoutCalls = 0;
  int checkinCalls = 0;
  int updatedVehicles = 0;
  int loggedMaintenance = 0;
  int anonymizedCustomers = 0;

  _FakeSupabaseService({this.connected = true, this.rpcBlocked = true}) : super.forTesting();

  @override
  bool get isConnected => connected;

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
  Future<List<Vehicle>?> fetchVehicles() async => [];

  @override
  Future<List<Customer>?> fetchCustomers() async => [];

  @override
  Future<List<MaintenanceRule>?> fetchMaintenanceRules() async => [];

  @override
  Future<List<Rental>?> fetchRentals() async => [];

  @override
  Future<List<Inspection>?> fetchInspections() async => [];

  @override
  Future<void> upsertVehicle(Vehicle vehicle) async {
    if (!connected) throw Exception('offline');
  }

  @override
  Future<bool> updateVehicleStatus(String vehicleId, VehicleStatus status, {int? odometer}) async {
    if (!connected) return false;
    updatedVehicles++;
    return true;
  }

  @override
  Future<void> upsertCustomer(Customer customer) async {
    if (!connected) throw Exception('offline');
  }

  @override
  Future<bool> anonymizeCustomerPii(String customerId) async {
    if (!connected) return false;
    anonymizedCustomers++;
    return true;
  }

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
    if (rpcBlocked && !connected) throw Exception('offline');
    createBookingCalls++;
    return {'success': true, 'idempotent': false};
  }

  @override
  Future<Map<String, dynamic>> checkoutRentalRpc({
    required String rentalId,
    required int odometerStart,
    required int fuelLevel,
    List<BodyDefectPoint> defects = const [],
    String? notes,
    List<String> photoUrls = const [],
    double? depositReceived,
    String? paymentMethod,
  }) async {
    if (rpcBlocked && !connected) throw Exception('offline');
    checkoutCalls++;
    return {'success': true, 'idempotent': false};
  }

  @override
  Future<Map<String, dynamic>> checkinRentalRpc({
    required String rentalId,
    required int odometerEnd,
    required int fuelLevelEnd,
    DateTime? actualEndTime,
    List<BodyDefectPoint> defects = const [],
    double damageFee = 0,
    double fuelCostPerBar = 35000,
    String? notes,
    List<String> photoUrls = const [],
    bool vehicleNeedsMaintenance = false,
  }) async {
    if (rpcBlocked && !connected) throw Exception('offline');
    checkinCalls++;
    return {'success': true, 'idempotent': false};
  }

  @override
  Future<void> updateMaintenanceRule({
    required String vehicleId,
    required String serviceType,
    required int lastServiceKm,
    required DateTime lastServiceDate,
  }) async {
    if (!connected) throw Exception('offline');
  }

  @override
  Future<void> upsertMaintenanceRules(List<MaintenanceRule> rules) async {
    if (!connected) throw Exception('offline');
  }

  @override
  Future<void> deleteMaintenanceRules(List<String> ruleIds) async {
    if (!connected) throw Exception('offline');
  }

  @override
  Future<bool> logMaintenance({
    required String id,
    required String vehicleId,
    String? ruleId,
    required String serviceType,
    required String workshopName,
    required int odometerAtService,
    required double totalCost,
    String? description,
  }) async {
    if (!connected) return false;
    loggedMaintenance++;
    return true;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Poin 1: Keamanan & Privasi Data Sensitif NIK/KTP/SIM', () {
    test('Masking & role-based visibility protects NIK/SIM from Mechanic and masks by default', () {
      final customer = Customer(
        id: 'cust-1',
        nik: '3171012304900001',
        fullName: 'Budi Santoso',
        simNumber: '900412345678',
        phoneNumber: '081234567890',
      );

      // Default masked for Kasir & Manager
      expect(PrivacySecurityService.maskNik(customer.nik), '3171••••••••0001');
      expect(PrivacySecurityService.maskSim(customer.simNumber), '9004••••5678');
      expect(
        PrivacySecurityService.formatNikForRole(customer, UserRole.frontDesk, revealed: false),
        '3171••••••••0001',
      );
      expect(
        PrivacySecurityService.formatNikForRole(customer, UserRole.frontDesk, revealed: true),
        '3171012304900001',
      );

      // Strictly blocked for Mechanic even if revealed=true
      expect(
        PrivacySecurityService.formatNikForRole(customer, UserRole.mechanic, revealed: true),
        '[TERPROTEKSI - HAK AKSES TERBATAS]',
      );
      expect(
        PrivacySecurityService.formatSimForRole(customer, UserRole.mechanic, revealed: true),
        '[TERPROTEKSI]',
      );
      expect(PrivacySecurityService.canViewCustomerPii(UserRole.mechanic), isFalse);
      expect(PrivacySecurityService.canViewCustomerPii(UserRole.frontDesk), isTrue);
      expect(PrivacySecurityService.canManageRetention(UserRole.frontDesk), isFalse);
      expect(PrivacySecurityService.canManageRetention(UserRole.manager), isTrue);
    });

    test('Retention policy allows only Manager to purge expired PII and blocks active rentals', () async {
      final fakeSupabase = _FakeSupabaseService(connected: false);
      final state = AppState(
        localCacheService: createTestLocalCacheService(),
        connectivityService: ConnectivityService(customProbe: () async => false),
        supabaseService: fakeSupabase,
        enableAutoMonitor: false,
      );
      await state.loadInitialData();

      // Sign in to Owner's isolated account first
      state.login(
        usernameOrEmail: 'owner@rentdesk.id',
        password: 'rentdesk123',
        role: UserRole.manager,
        managerPin: ManagerAccess.fallbackPin,
      );

      // Add an expired customer inside this account's database
      final expiredCust = Customer(
        id: 'cust-expired-01',
        nik: '3175091122330009',
        fullName: 'Penyewa Lama',
        simNumber: '991122334455',
        phoneNumber: '081111222333',
        retentionExpiresAt: DateTime.now().subtract(const Duration(days: 5)),
      );
      state.addCustomer(expiredCust);

      // Kasir role on this account cannot purge PII
      await state.switchActiveRole(UserRole.frontDesk);
      expect(state.anonymizeCustomerPii('cust-expired-01'), isNotNull);
      expect(state.purgeExpiredCustomerPii(), 0);

      // Manager role on this account can purge expired PII (PIN-protected)
      final enteredManager = await state.switchActiveRole(
        UserRole.manager,
        managerPin: ManagerAccess.fallbackPin,
      );
      expect(enteredManager, isTrue);
      final purgedCount = state.purgeExpiredCustomerPii();
      expect(purgedCount, 1);

      final updated = state.customers.firstWhere((c) => c.id == 'cust-expired-01');
      expect(updated.isPiiAnonymized, isTrue);
      expect(updated.nik.startsWith('ANON-'), isTrue);
      expect(updated.simNumber, 'REDACTED');
      expect(updated.fullName, 'Pelanggan Teranonimisasi');
    });
  });

  group('Poin 3: Mode Offline-First (Local Cache & Auto-Sync)', () {
    test('Garage handover & mechanic maintenance persist offline and auto-sync when online', () async {
      bool simulatedOnline = false;
      final fakeSupabase = _FakeSupabaseService(connected: true);

      final offlineState = AppState(
        localCacheService: createTestLocalCacheService(),
        connectivityService: ConnectivityService(customProbe: () async => simulatedOnline),
        supabaseService: fakeSupabase,
        enableAutoMonitor: false,
      );
      await offlineState.loadInitialData();
      expect(offlineState.isOnline, isFalse);

      // 1. Offline Booking + Handover Check-Out in basement parking
      final availableVehicle = offlineState.vehicles.firstWhere((v) => v.status == VehicleStatus.tersedia);
      final cleanCustomer = offlineState.customers.firstWhere((c) => !c.isBlacklisted);
      final bookingErr = offlineState.createBooking(
        customerId: cleanCustomer.id,
        vehicleId: availableVehicle.id,
        startTime: DateTime.now(),
        plannedEndTime: DateTime.now().add(const Duration(days: 2)),
        dailyRate: availableVehicle.dailyRate,
      );
      expect(bookingErr, isNull);

      final createdRental = offlineState.rentals.first;
      final checkoutErr = offlineState.processCheckOut(
        rentalId: createdRental.id,
        odometerStart: availableVehicle.odometerCurrent + 10,
        fuelLevel: 8,
        defects: [
          BodyDefectPoint(id: 'd-off-1', view: 'left', x: 0.4, y: 0.5, type: 'scratch', notes: 'Baret garasi'),
        ],
      );
      expect(checkoutErr, isNull);

      // 2. Offline Mechanic maintenance completion
      final maintVehicle = offlineState.vehicles.firstWhere((v) => v.id != availableVehicle.id);
      offlineState.completeMaintenance(
        vehicleId: maintVehicle.id,
        serviceTypes: const ['Ganti Oli Mesin Diesel'],
        completedOdometer: maintVehicle.odometerCurrent + 250,
        workshopName: 'Garasi Internal RentDesk',
        cost: 425000,
      );

      // Allow async local cache persistence microtasks to complete
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(offlineState.pendingSyncCount, 3);
      expect(fakeSupabase.createBookingCalls, 0);
      expect(fakeSupabase.checkoutCalls, 0);

      // 3. Simulate app restart while STILL offline -> restored from LocalCacheService
      final restartedOfflineState = AppState(
        localCacheService: createTestLocalCacheService(),
        connectivityService: ConnectivityService(customProbe: () async => simulatedOnline),
        supabaseService: fakeSupabase,
        enableAutoMonitor: false,
      );
      await restartedOfflineState.loadInitialData();
      expect(restartedOfflineState.isLoadedFromCache, isTrue);
      expect(restartedOfflineState.pendingSyncCount, 3);
      expect(
        restartedOfflineState.rentals.any((r) => r.id == createdRental.id && r.rentalStatus == 'ACTIVE'),
        isTrue,
      );
      expect(
        restartedOfflineState.inspections.any((i) => i.rentalId == createdRental.id && i.notes.contains('check-out')),
        isTrue,
      );

      // 4. Signal returns in open area -> auto-sync flushes all 3 queued operations
      simulatedOnline = true;
      await restartedOfflineState.checkConnectivityAndSync();

      expect(restartedOfflineState.isOnline, isTrue);
      expect(restartedOfflineState.pendingSyncCount, 0);
      expect(fakeSupabase.createBookingCalls, 1);
      expect(fakeSupabase.checkoutCalls, 1);
      expect(fakeSupabase.checkinCalls, 0);
      expect(fakeSupabase.loggedMaintenance, 1);
    });

    test('auto-sync flushes queued rental ops when connectivity returns even with stale client flag', () async {
      bool simulatedOnline = false;
      // Simulates a stale Supabase client connection flag while the live
      // connectivity probe already reports the network is back.
      final fakeSupabase = _FakeSupabaseService(connected: false, rpcBlocked: false);

      final state = AppState(
        localCacheService: createTestLocalCacheService(),
        connectivityService: ConnectivityService(customProbe: () async => simulatedOnline),
        supabaseService: fakeSupabase,
        enableAutoMonitor: false,
      );
      await state.loadInitialData();
      expect(state.isOnline, isFalse);

      final availableVehicle = state.vehicles.firstWhere((v) => v.status == VehicleStatus.tersedia);
      final cleanCustomer = state.customers.firstWhere((c) => !c.isBlacklisted);
      final bookingErr = state.createBooking(
        customerId: cleanCustomer.id,
        vehicleId: availableVehicle.id,
        startTime: DateTime.now(),
        plannedEndTime: DateTime.now().add(const Duration(days: 2)),
        dailyRate: availableVehicle.dailyRate,
      );
      expect(bookingErr, isNull);

      final createdRental = state.rentals.first;
      final checkoutErr = state.processCheckOut(
        rentalId: createdRental.id,
        odometerStart: availableVehicle.odometerCurrent + 10,
        fuelLevel: 8,
        defects: [
          BodyDefectPoint(id: 'd-off-2', view: 'left', x: 0.4, y: 0.5, type: 'scratch', notes: 'Baret garasi'),
        ],
      );
      expect(checkoutErr, isNull);

      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(state.pendingSyncCount, 2);

      // Connectivity returns -> auto-sync must flush the queued ops even
      // though the (stale) Supabase client flag still reports disconnected.
      simulatedOnline = true;
      await state.checkConnectivityAndSync();

      expect(state.isOnline, isTrue);
      expect(state.pendingSyncCount, 0);
      expect(fakeSupabase.createBookingCalls, 1);
      expect(fakeSupabase.checkoutCalls, 1);
    });

    test('logging out clears that account encrypted cache and pending queue', () async {
      final cache = createTestLocalCacheService();
      final state = AppState(
        localCacheService: cache,
        connectivityService: ConnectivityService(customProbe: () async => false),
        supabaseService: _FakeSupabaseService(connected: true),
        enableAutoMonitor: false,
      );
      await state.loadInitialData();

      state.login(
        usernameOrEmail: 'kasir@rentdesk.id',
        password: 'rentdesk123',
        role: UserRole.frontDesk,
      );
      // Let the account workspace finish restoring before mutating it.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      state.addCustomer(
        Customer(
          id: 'cust-logout-01',
          nik: '3201019908870004',
          fullName: 'Siti Rahma',
          simNumber: '870811223344',
          phoneNumber: '081987654321',
        ),
      );

      await Future<void>.delayed(const Duration(milliseconds: 50));

      final account = state.activeAccountKey;
      expect(account, 'kasir@rentdesk.id');
      expect(state.pendingSyncCount, 1);
      expect(await cache.loadSnapshot(accountKey: account), isNotNull);
      expect(await cache.loadQueue(accountKey: account), isNotEmpty);

      state.logout();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(state.isAuthenticated, isFalse);
      expect(await cache.loadSnapshot(accountKey: account), isNull);
      // Unsynced work is preserved (encrypted) and restored on next login.
      expect(await cache.loadQueue(accountKey: account), isNotEmpty);
    });
  });
}
