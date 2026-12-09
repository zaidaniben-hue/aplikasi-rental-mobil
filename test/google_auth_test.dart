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
  bool passwordSignInAccepted = false;
  int passwordSignInCalls = 0;
  int seedCalls = 0;
  String? lastPasswordEmail;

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
  Future<Session?> signInWithPassword({
    required String email,
    required String password,
  }) async {
    passwordSignInCalls++;
    lastPasswordEmail = email;
    if (!passwordSignInAccepted) {
      throw Exception('Invalid login credentials');
    }
    session = Session(
      accessToken: 'fake-password-jwt',
      tokenType: 'bearer',
      user: User(
        id: 'password-uid-123',
        appMetadata: const {'provider': 'email'},
        userMetadata: const {'full_name': 'Kasir Demo'},
        aud: 'authenticated',
        email: email,
        createdAt: DateTime.now().toIso8601String(),
      ),
    );
    return session;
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
  }) async {
    seedCalls++;
    return false;
  }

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

  testWidgets('LoginView shows Google Sign-In plus an always-visible local login form without demo shortcuts',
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

    // The local form is always visible - there is no expander anymore.
    expect(find.text('Masuk Mode Offline / Demo'), findsNothing);
    expect(find.text('Nama Pengguna atau Email'), findsOneWidget);
    expect(find.text('Kata Sandi'), findsOneWidget);
    expect(find.text('Login'), findsOneWidget);

    // No demo shortcuts and no prefilled credentials anywhere.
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

  test('loginWithPassword falls back to the local demo account when offline', () async {
    final fakeSupabase = _GoogleFakeSupabaseService(connected: true);
    final state = AppState(
      localCacheService: createTestLocalCacheService(),
      connectivityService: ConnectivityService(customProbe: () async => false),
      supabaseService: fakeSupabase,
      enableAutoMonitor: false,
    );
    await state.loadInitialData();

    final err = await state.loginWithPassword(
      usernameOrEmail: 'kasir@rentdesk.id',
      password: 'rentdesk123',
      preferredRole: UserRole.frontDesk,
    );

    expect(err, isNull);
    expect(state.isAuthenticated, isTrue);
    expect(state.isGoogleAuthenticated, isFalse); // local mode
    expect(state.lastLoginNotice, isNull); // genuinely offline: stay silent
    expect(fakeSupabase.passwordSignInCalls, 0); // never even tried online
    expect(state.vehicles, isNotEmpty); // demo fleet intact locally
  });

  test('loginWithPassword falls back with a notice when Supabase rejects the demo credentials online', () async {
    // connected, but passwordSignInAccepted stays false -> rejected.
    final fakeSupabase = _GoogleFakeSupabaseService(connected: true);
    final state = AppState(
      localCacheService: createTestLocalCacheService(),
      connectivityService: ConnectivityService(customProbe: () async => true),
      supabaseService: fakeSupabase,
      enableAutoMonitor: false,
    );
    await state.loadInitialData();

    final err = await state.loginWithPassword(
      usernameOrEmail: 'kasir@rentdesk.id',
      password: 'rentdesk123',
      preferredRole: UserRole.frontDesk,
    );

    expect(err, isNull); // the local fallback still worked
    expect(state.isAuthenticated, isTrue);
    expect(state.isGoogleAuthenticated, isFalse);
    expect(fakeSupabase.passwordSignInCalls, 1);
    expect(state.lastLoginNotice, isNotNull);
    expect(state.lastLoginNotice, contains('lokal'));
  });

  test('loginWithPassword signs in online and applies the session like Google login', () async {
    final fakeSupabase = _GoogleFakeSupabaseService(connected: true)
      ..passwordSignInAccepted = true;
    final state = AppState(
      localCacheService: createTestLocalCacheService(),
      connectivityService: ConnectivityService(customProbe: () async => true),
      supabaseService: fakeSupabase,
      enableAutoMonitor: false,
    );
    await state.loadInitialData();

    // A bare username resolves to the matching local account's email.
    final err = await state.loginWithPassword(
      usernameOrEmail: 'kasir',
      password: 'rentdesk123',
      preferredRole: UserRole.frontDesk,
    );

    expect(err, isNull);
    expect(state.lastLoginNotice, isNull);
    expect(state.isAuthenticated, isTrue);
    expect(state.isGoogleAuthenticated, isTrue); // full online session
    expect(fakeSupabase.passwordSignInCalls, 1);
    expect(fakeSupabase.lastPasswordEmail, 'kasir@rentdesk.id');
    expect(fakeSupabase.seedCalls, 1); // one-time demo fleet seed attempted
  });
}
