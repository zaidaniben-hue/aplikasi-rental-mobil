import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentdesk/models/models.dart';
import 'package:rentdesk/providers/app_state.dart';
import 'package:rentdesk/services/connectivity_service.dart';
import 'package:rentdesk/services/local_cache_service.dart';
import 'package:rentdesk/services/privacy_security_service.dart';
import 'package:rentdesk/services/supabase_service.dart';

class _FakeSupabaseService extends SupabaseService {
  bool connected;
  int insertedRentals = 0;
  int updatedRentals = 0;
  int insertedInspections = 0;
  int updatedVehicles = 0;
  int loggedMaintenance = 0;
  int anonymizedCustomers = 0;

  _FakeSupabaseService({this.connected = true}) : super.forTesting();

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
  Future<List<Vehicle>> fetchVehicles() async => [];

  @override
  Future<List<Customer>> fetchCustomers() async => [];

  @override
  Future<List<MaintenanceRule>> fetchMaintenanceRules() async => [];

  @override
  Future<List<Rental>> fetchRentals() async => [];

  @override
  Future<List<Inspection>> fetchInspections() async => [];

  @override
  Future<bool> upsertVehicle(Vehicle vehicle) async => connected;

  @override
  Future<bool> updateVehicleStatus(String vehicleId, VehicleStatus status, {int? odometer}) async {
    if (!connected) return false;
    updatedVehicles++;
    return true;
  }

  @override
  Future<bool> upsertCustomer(Customer customer) async => connected;

  @override
  Future<bool> anonymizeCustomerPii(String customerId) async {
    if (!connected) return false;
    anonymizedCustomers++;
    return true;
  }

  @override
  Future<bool> insertRental(Rental rental) async {
    if (!connected) return false;
    insertedRentals++;
    return true;
  }

  @override
  Future<bool> updateRental(Rental rental) async {
    if (!connected) return false;
    updatedRentals++;
    return true;
  }

  @override
  Future<bool> insertInspection(Inspection inspection) async {
    if (!connected) return false;
    insertedInspections++;
    return true;
  }

  @override
  Future<bool> updateMaintenanceRule({
    required String vehicleId,
    required String serviceType,
    required int lastServiceKm,
    required DateTime lastServiceDate,
  }) async =>
      connected;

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

    test('Local storage seals customer PII with AES-like stream cipher + HMAC integrity check', () {
      final customer = Customer(
        id: 'cust-seal',
        nik: '3201019908870004',
        fullName: 'Siti Rahma',
        simNumber: '870811223344',
        phoneNumber: '081987654321',
        ktpPhotoUrl: 'identity-docs/cust-seal/ktp.jpg',
        address: 'Jl. Merdeka No. 10',
      );

      final sealed = PrivacySecurityService.sealCustomerJson(customer);
      final encoded = jsonEncode(sealed);

      // Raw NIK/SIM/address must NOT appear in plaintext inside local cache JSON
      expect(encoded.contains('3201019908870004'), isFalse);
      expect(encoded.contains('870811223344'), isFalse);
      expect(encoded.contains('Jl. Merdeka No. 10'), isFalse);
      expect(sealed['nik'].toString().startsWith('enc:v1:'), isTrue);
      expect(sealed['nik_hash'], PrivacySecurityService.hashNik(customer.nik));

      // Unsealing restores original values
      final unsealed = PrivacySecurityService.unsealCustomerJson(sealed);
      expect(unsealed.nik, customer.nik);
      expect(unsealed.simNumber, customer.simNumber);
      expect(unsealed.phoneNumber, customer.phoneNumber);
      expect(unsealed.ktpPhotoUrl, customer.ktpPhotoUrl);
      expect(unsealed.address, customer.address);

      // Tampering with MAC rejects decryption safely
      final tampered = Map<String, dynamic>.from(sealed);
      tampered['nik'] = '${sealed['nik']}tamper';
      final unsealedTampered = PrivacySecurityService.unsealCustomerJson(tampered);
      expect(unsealedTampered.nik, '');
    });

    test('Retention policy allows only Manager to purge expired PII and blocks active rentals', () async {
      final fakeSupabase = _FakeSupabaseService(connected: false);
      final state = AppState(
        localCacheService: LocalCacheService(),
        connectivityService: ConnectivityService(customProbe: () async => false),
        supabaseService: fakeSupabase,
        enableAutoMonitor: false,
      );
      await state.loadInitialData();

      // Add an expired customer with no active rentals
      final expiredCust = Customer(
        id: 'cust-expired-01',
        nik: '3175091122330009',
        fullName: 'Penyewa Lama',
        simNumber: '991122334455',
        phoneNumber: '081111222333',
        retentionExpiresAt: DateTime.now().subtract(const Duration(days: 5)),
      );
      state.addCustomer(expiredCust);

      // Kasir cannot purge PII
      state.login(usernameOrEmail: 'kasir@rentdesk.id', password: 'rentdesk123', role: UserRole.frontDesk);
      expect(state.anonymizeCustomerPii('cust-expired-01'), isNotNull);
      expect(state.purgeExpiredCustomerPii(), 0);

      // Manager can purge expired PII
      state.login(usernameOrEmail: 'owner@rentdesk.id', password: 'rentdesk123', role: UserRole.manager);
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
        localCacheService: LocalCacheService(),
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
        serviceType: 'Ganti Oli Mesin',
        completedOdometer: maintVehicle.odometerCurrent + 250,
        workshopName: 'Garasi Internal RentDesk',
        cost: 425000,
      );

      // Allow async local cache persistence microtasks to complete
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(offlineState.pendingSyncCount, 3);
      expect(fakeSupabase.insertedRentals, 0);
      expect(fakeSupabase.insertedInspections, 0);

      // 3. Simulate app restart while STILL offline -> restored from LocalCacheService
      final restartedOfflineState = AppState(
        localCacheService: LocalCacheService(),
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
      expect(fakeSupabase.insertedRentals, 1);
      expect(fakeSupabase.insertedInspections, 1);
      expect(fakeSupabase.updatedRentals, 1);
      expect(fakeSupabase.loggedMaintenance, 1);
    });
  });
}
