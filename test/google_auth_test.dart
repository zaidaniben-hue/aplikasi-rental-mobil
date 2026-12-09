import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:rentdesk/main.dart';
import 'package:rentdesk/models/models.dart';
import 'package:rentdesk/providers/app_state.dart';
import 'package:rentdesk/services/connectivity_service.dart';
import 'package:rentdesk/services/supabase_service.dart';
import 'support/test_cache.dart';

class _GoogleFakeSupabaseService extends SupabaseService {
  bool connected;
  Session? session;
  Map<String, dynamic>? profile;
  bool signOutCalled = false;

  _GoogleFakeSupabaseService({this.connected = true, this.profile}) : super.forTesting();

  @override
  bool get isConnected => connected;

  @override
  Session? get currentAuthSession => session;

  @override
  User? get currentAuthUser => session?.user;

  @override
  Stream<AuthState>? get authStateChanges => const Stream.empty();

  @override
  Future<bool> signInWithGoogle() async {
    if (!connected) return false;
    session = Session(
      accessToken: 'fake-jwt-token',
      tokenType: 'bearer',
      user: User(
        id: 'google-uid-123',
        appMetadata: const {'provider': 'google'},
        userMetadata: const {'full_name': 'Rani Google'},
        aud: 'authenticated',
        email: 'rani.kasir@gmail.com',
        createdAt: DateTime.now().toIso8601String(),
      ),
    );
    return true;
  }

  @override
  Future<Map<String, dynamic>?> fetchOrCreateCurrentProfile({
    UserRole preferredRole = UserRole.frontDesk,
  }) async {
    return profile ??
        {
          'id': 'google-uid-123',
          'full_name': 'Rani Google',
          'email': 'rani.kasir@gmail.com',
          'role': preferredRole.code,
        };
  }

  @override
  Future<void> signOut() async {
    signOutCalled = true;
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
  Future<List<Vehicle>?> fetchVehicles() async => [];

  @override
  Future<List<Customer>?> fetchCustomers() async => [];

  @override
  Future<List<MaintenanceRule>?> fetchMaintenanceRules() async => [];

  @override
  Future<List<Rental>?> fetchRentals() async => [];

  @override
  Future<List<Inspection>?> fetchInspections() async => [];
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('LoginView shows Google Sign-In as primary login and expandable local login without demo shortcuts',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final appState = AppState(
      localCacheService: createTestLocalCacheService(),
      connectivityService: ConnectivityService(customProbe: () async => false),
      supabaseService: _GoogleFakeSupabaseService(connected: false),
      enableAutoMonitor: false,
    );

    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: appState,
        child: const RentDeskApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Masuk dengan Google'), findsOneWidget);
    expect(find.text('Masuk Mode Offline / Demo'), findsOneWidget);
    // No demo shortcuts anywhere on the login page.
    expect(find.text('Pintasan Uji Coba Cepat (Demo):'), findsNothing);
    expect(find.text('kasir@rentdesk.id'), findsNothing);

    await tester.tap(find.text('Masuk Mode Offline / Demo'));
    await tester.pumpAndSettle();

    // The local login form opens, still without demo chips or prefilled credentials.
    expect(find.text('Nama Pengguna atau Email (Lokal)'), findsOneWidget);
    expect(find.text('Masuk Lokal / Offline'), findsOneWidget);
    expect(find.text('Pintasan Uji Coba Cepat (Demo):'), findsNothing);
    expect(find.text('kasir@rentdesk.id'), findsNothing);
  });

  test('AppState.loginWithGoogle uses server profile for identity but keeps the local UI persona', () async {
    final fakeSupabase = _GoogleFakeSupabaseService(
      connected: true,
      profile: {
        'id': 'google-uid-123',
        'full_name': 'Rani Google',
        'email': 'rani.kasir@gmail.com',
        'role': 'MECHANIC',
      },
    );

    final state = AppState(
      localCacheService: createTestLocalCacheService(),
      connectivityService: ConnectivityService(customProbe: () async => true),
      supabaseService: fakeSupabase,
      enableAutoMonitor: false,
    );
    await state.loadInitialData();

    final err = await state.loginWithGoogle(preferredRole: UserRole.frontDesk);
    expect(err, isNull);
    expect(state.isAuthenticated, isTrue);
    expect(state.isGoogleAuthenticated, isTrue);
    expect(state.currentUsername, 'Rani Google');

    // Step 2: `profiles.role` is server-assigned (MANAGER) for ownership, but it
    // must not override the local UI persona chosen at login.
    expect(state.currentRole, UserRole.frontDesk);
    expect(state.activeTabs.length, 4);

    state.logout();
    expect(state.isAuthenticated, isFalse);
    expect(state.isGoogleAuthenticated, isFalse);
    expect(fakeSupabase.signOutCalled, isTrue);
  });

  test('AppState.loginWithGoogle returns helpful offline error when offline', () async {
    final state = AppState(
      localCacheService: createTestLocalCacheService(),
      connectivityService: ConnectivityService(customProbe: () async => false),
      supabaseService: _GoogleFakeSupabaseService(connected: true),
      enableAutoMonitor: false,
    );
    await state.loadInitialData();

    final err = await state.loginWithGoogle(preferredRole: UserRole.frontDesk);
    expect(err, isNotNull);
    expect(err!.toLowerCase(), contains('offline'));
    expect(state.isAuthenticated, isFalse);
  });
}
