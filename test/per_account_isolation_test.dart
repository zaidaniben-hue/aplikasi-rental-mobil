import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:rentdesk/main.dart';
import 'package:rentdesk/models/models.dart';
import 'package:rentdesk/providers/app_state.dart';
import 'package:rentdesk/services/connectivity_service.dart';
import 'package:rentdesk/services/manager_access.dart';
import 'package:rentdesk/services/supabase_service.dart';
import 'support/test_cache.dart';

class _MultiAccountFakeSupabase extends SupabaseService {
  Session? session;
  final Map<String, String> remoteRolesByUid = {};
  final Map<String, List<Vehicle>> remoteVehiclesByUid = {};
  List<Customer> remoteCustomers = const [];
  int fetchVehiclesCalls = 0;

  _MultiAccountFakeSupabase() : super.forTesting();

  @override
  bool get isConnected => true;

  @override
  Session? get currentAuthSession => session;

  @override
  User? get currentAuthUser => session?.user;

  @override
  Stream<AuthState>? get authStateChanges => const Stream.empty();

  void setGoogleUser(String uid, String email, String name) {
    session = Session(
      accessToken: 'jwt-$uid',
      tokenType: 'bearer',
      user: User(
        id: uid,
        appMetadata: const {'provider': 'google'},
        userMetadata: {'full_name': name},
        aud: 'authenticated',
        email: email,
        createdAt: DateTime.now().toIso8601String(),
      ),
    );
  }

  @override
  Future<bool> signInWithGoogle() async => session != null;

  @override
  Future<Map<String, dynamic>?> fetchOrCreateCurrentProfile({
    UserRole preferredRole = UserRole.frontDesk,
  }) async {
    final u = session?.user;
    if (u == null) return null;
    final role = remoteRolesByUid[u.id] ?? preferredRole.code;
    return {
      'id': u.id,
      'full_name': u.userMetadata?['full_name'] ?? 'User',
      'email': u.email,
      'role': role,
    };
  }

  @override
  Future<void> signOut() async {
    session = null;
  }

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
  Future<List<Vehicle>?> fetchVehicles() async {
    fetchVehiclesCalls++;
    final uid = session?.user.id;
    if (uid == null) return [];
    return List<Vehicle>.from(remoteVehiclesByUid[uid] ?? const []);
  }

  @override
  Future<List<Customer>?> fetchCustomers() async => remoteCustomers;

  @override
  Future<List<MaintenanceRule>?> fetchMaintenanceRules() async => [];

  @override
  Future<List<Rental>?> fetchRentals() async => [];

  @override
  Future<List<Inspection>?> fetchInspections() async => [];

  @override
  Future<void> upsertVehicle(Vehicle vehicle) async {
    final uid = session?.user.id;
    if (uid != null) {
      final list = remoteVehiclesByUid.putIfAbsent(uid, () => []);
      list.removeWhere((v) => v.id == vehicle.id);
      list.add(vehicle);
    }
  }

  final Map<String, List<MaintenanceRule>> remoteRulesByUid = {};

  @override
  Future<void> upsertMaintenanceRules(List<MaintenanceRule> rules) async {
    final uid = session?.user.id;
    if (uid == null) return;
    final stored = remoteRulesByUid.putIfAbsent(uid, () => []);
    for (final rule in rules) {
      stored.removeWhere((existing) => existing.id == rule.id);
      stored.add(rule);
    }
  }

  final Map<String, String> remotePinHashByUid = {};

  @override
  Future<String?> fetchManagerPinHash() async {
    final uid = session?.user.id;
    if (uid == null) return null;
    return remotePinHashByUid[uid];
  }

  @override
  Future<void> upsertManagerPinHash(String hash) async {
    final uid = session?.user.id;
    if (uid == null) return;
    remotePinHashByUid[uid] = hash;
  }

  @override
  Future<void> deleteMaintenanceRules(List<String> ruleIds) async {
    final uid = session?.user.id;
    if (uid == null) return;
    remoteRulesByUid[uid]?.removeWhere((rule) => ruleIds.contains(rule.id));
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('New Google accounts start empty without mock SeedData and remain isolated', () async {
    final fakeSupabase = _MultiAccountFakeSupabase();
    final state = AppState(
      localCacheService: createTestLocalCacheService(),
      connectivityService: ConnectivityService(customProbe: () async => true),
      supabaseService: fakeSupabase,
      enableAutoMonitor: false,
    );
    await state.loadInitialData();

    // 1. Account A logs in via Google -> starts completely empty (0 mock vehicles/customers)
    fakeSupabase.setGoogleUser('uid-alice', 'alice@gmail.com', 'Alice');
    await state.loginWithGoogle(
      preferredRole: UserRole.manager,
      managerPin: ManagerAccess.fallbackPin,
    );
    expect(state.activeAccountKey, 'alice@gmail.com');
    expect(state.vehicles, isEmpty);
    expect(state.customers, isEmpty);
    expect(state.rentals, isEmpty);

    // Account A adds its own real vehicle
    state.addVehicle(
      Vehicle(
        id: 'alice-custom-v1',
        plateNumber: 'B 9999 ALI',
        vin: 'VIN-ALICE-9999',
        engineNumber: 'ENG-ALI',
        brand: 'Honda',
        model: 'Civic RS',
        yearMade: 2024,
        transmission: 'OTOMATIS',
        fuelType: 'BENSIN',
        category: 'CITY_CAR',
        odometerCurrent: 1200,
        status: VehicleStatus.tersedia,
        dailyRate: 800000,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(state.vehicles.length, 1);
    expect(state.vehicles.any((v) => v.plateNumber == 'B 9999 ALI'), isTrue);

    // 2. Logout and login as Account B -> must also start empty and NOT see Alice's vehicle
    state.logout();
    fakeSupabase.setGoogleUser('uid-bob', 'bob@gmail.com', 'Bob');
    await state.loginWithGoogle(preferredRole: UserRole.frontDesk);
    expect(state.activeAccountKey, 'bob@gmail.com');
    expect(state.vehicles, isEmpty);

    // 3. Switch back to Account A -> Alice's real vehicle is restored from Alice's isolated DB
    state.logout();
    fakeSupabase.setGoogleUser('uid-alice', 'alice@gmail.com', 'Alice');
    await state.loginWithGoogle(
      preferredRole: UserRole.manager,
      managerPin: ManagerAccess.fallbackPin,
    );
    expect(state.vehicles.length, 1);
    expect(state.vehicles.any((v) => v.plateNumber == 'B 9999 ALI'), isTrue);
  });

  test('A single account can switch across all 3 roles (Kasir, Mekanik, Manajer) and sync role', () async {
    final fakeSupabase = _MultiAccountFakeSupabase();
    final state = AppState(
      localCacheService: createTestLocalCacheService(),
      connectivityService: ConnectivityService(customProbe: () async => true),
      supabaseService: fakeSupabase,
      enableAutoMonitor: false,
    );
    await state.loadInitialData();

    fakeSupabase.setGoogleUser('uid-alice', 'alice@gmail.com', 'Alice');
    await state.loginWithGoogle(preferredRole: UserRole.frontDesk);
    final remoteCallsAfterLogin = fakeSupabase.fetchVehiclesCalls;

    // Role 1: Kasir
    expect(state.currentRole, UserRole.frontDesk);
    expect(state.activeTabs, [AppTabType.dashboard, AppTabType.fleet, AppTabType.rental, AppTabType.inspection]);
    expect(state.canViewCustomerPii, isTrue);

    // Switch same account to Role 2: Mekanik (local view mode only)
    await state.switchActiveRole(UserRole.mechanic);
    expect(state.currentUsername, 'Alice');
    expect(state.activeAccountKey, 'alice@gmail.com');
    expect(state.currentRole, UserRole.mechanic);
    expect(state.activeTabs, [AppTabType.maintenance, AppTabType.fleet, AppTabType.inspection, AppTabType.aiAnalytics]);
    expect(state.canViewCustomerPii, isFalse);

    // Switch same account to Role 3: Manajer (PIN-protected)
    final enteredManager = await state.switchActiveRole(
      UserRole.manager,
      managerPin: ManagerAccess.fallbackPin,
    );
    expect(enteredManager, isTrue);
    expect(state.currentRole, UserRole.manager);
    expect(state.activeTabs.length, 6);
    expect(state.canManageRetention, isTrue);

    // Step 2: switching persona never writes to the server or triggers a sync.
    expect(fakeSupabase.fetchVehiclesCalls, remoteCallsAfterLogin);
  });

  test('Switching to the Mekanik view mode keeps the owner customer snapshot after sync', () async {
    final fakeSupabase = _MultiAccountFakeSupabase();
    fakeSupabase.remoteCustomers = [
      Customer(
        id: 'cust-alice-1',
        nik: '3171012304900001',
        fullName: 'Siti Rahma',
        simNumber: '900412345678',
        phoneNumber: '081234567890',
      ),
    ];

    final state = AppState(
      localCacheService: createTestLocalCacheService(),
      connectivityService: ConnectivityService(customProbe: () async => true),
      supabaseService: fakeSupabase,
      enableAutoMonitor: false,
    );
    await state.loadInitialData();

    fakeSupabase.setGoogleUser('uid-alice', 'alice@gmail.com', 'Alice');
    await state.loginWithGoogle(preferredRole: UserRole.frontDesk);
    expect(state.customers.map((c) => c.id), contains('cust-alice-1'));

    await state.switchActiveRole(UserRole.mechanic);
    await state.syncWithSupabase();

    // A UI persona must not hide the owner's customer records.
    expect(state.customers.map((c) => c.id), contains('cust-alice-1'));
  });

  testWidgets('MainShell renders 3-role switcher for current account on mobile without overflow',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final fakeSupabase = _MultiAccountFakeSupabase();
    final state = AppState(
      localCacheService: createTestLocalCacheService(),
      connectivityService: ConnectivityService(customProbe: () async => true),
      supabaseService: fakeSupabase,
      enableAutoMonitor: false,
    );
    state.login(usernameOrEmail: 'alice@gmail.com', password: 'pw', role: UserRole.frontDesk);

    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: const RentDeskApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Kasir'), findsOneWidget);
    await tester.tap(find.text('Kasir'));
    await tester.pumpAndSettle();

    expect(find.text('Koordinator Armada / Mekanik'), findsOneWidget);
    await tester.tap(find.text('Koordinator Armada / Mekanik'));
    await tester.pumpAndSettle();

    expect(state.currentRole, UserRole.mechanic);
  });
}
