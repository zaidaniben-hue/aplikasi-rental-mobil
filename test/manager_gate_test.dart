import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:rentdesk/models/models.dart';
import 'package:rentdesk/providers/app_state.dart';
import 'package:rentdesk/services/connectivity_service.dart';
import 'package:rentdesk/services/local_cache_service.dart';
import 'package:rentdesk/services/manager_access.dart';
import 'package:rentdesk/services/supabase_service.dart';
import 'package:rentdesk/shell/role_switcher.dart';

import 'support/test_cache.dart';

/// Supabase double whose reachability the test flips with [online]. When the
/// network is "down" every write throws, exactly like a real transport error.
class _PinFakeSupabase extends SupabaseService {
  bool online = true;
  Session? session;
  String? remotePinHash;
  int upsertPinCalls = 0;

  _PinFakeSupabase() : super.forTesting();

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
    return {
      'id': u.id,
      'full_name': u.userMetadata?['full_name'] ?? 'User',
      'email': u.email,
      'role': preferredRole.code,
    };
  }

  @override
  Future<void> signOut() async {
    session = null;
  }

  @override
  Future<String?> fetchManagerPinHash() async {
    if (!online) return null;
    return remotePinHash;
  }

  @override
  Future<void> upsertManagerPinHash(String hash) async {
    if (!online) {
      throw Exception('Network request failed.');
    }
    upsertPinCalls++;
    remotePinHash = hash;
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
  Future<List<Vehicle>?> fetchVehicles() async => const [];

  @override
  Future<List<Customer>?> fetchCustomers() async => const [];

  @override
  Future<List<MaintenanceRule>?> fetchMaintenanceRules() async => const [];

  @override
  Future<List<Rental>?> fetchRentals() async => const [];

  @override
  Future<List<Inspection>?> fetchInspections() async => const [];
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ManagerAccess.reset();
  });

  Future<AppState> buildState(_PinFakeSupabase fake) async {
    final state = AppState(
      localCacheService: createTestLocalCacheService(),
      connectivityService: ConnectivityService(customProbe: () async => fake.online),
      supabaseService: fake,
      enableAutoMonitor: false,
      enableMlTraining: false,
    );
    await state.loadInitialData();
    addTearDown(state.dispose);
    return state;
  }

  /// changeManagerPin() enqueues the offline write fire-and-forget, so give
  /// the queue a moment to settle before asserting on it.
  Future<void> waitForQueuedPinOps(AppState state, {int expected = 1}) async {
    for (var i = 0; i < 100; i++) {
      final count = state.pendingSyncQueue
          .where((op) => op.type == SyncOperationType.upsertManagerPin)
          .length;
      if (count >= expected) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  group('Gerbang PIN Manajer', () {
    test('masuk ke Manajer tanpa PIN ditolak dan tidak mengubah tampilan', () async {
      final state = await buildState(_PinFakeSupabase());

      expect(state.currentRole, UserRole.frontDesk);
      final tabsBefore = state.activeTabs;

      final ok = await state.switchActiveRole(UserRole.manager);
      expect(ok, isFalse);
      expect(state.currentRole, UserRole.frontDesk);
      expect(state.activeTabs, tabsBefore);
      expect(state.lastAuthError, contains('PIN'));
    });

    test('PIN salah ditolak, PIN benar diterima, keluar dari Manajer bebas', () async {
      final state = await buildState(_PinFakeSupabase());

      expect(await state.switchActiveRole(UserRole.manager, managerPin: 'salah-salah'), isFalse);
      expect(state.currentRole, UserRole.frontDesk);

      expect(
        await state.switchActiveRole(UserRole.manager, managerPin: ManagerAccess.fallbackPin),
        isTrue,
      );
      expect(state.currentRole, UserRole.manager);
      expect(state.activeTabs.length, 6);

      // Leaving the Manajer view never asks for anything.
      expect(await state.switchActiveRole(UserRole.mechanic), isTrue);
      expect(state.currentRole, UserRole.mechanic);
      expect(state.activeTabs.length, 4);
    });

    test('login demo owner memerlukan PIN dan menjelaskan alasannya', () async {
      final state = await buildState(_PinFakeSupabase());

      final rejected = state.login(
        usernameOrEmail: 'owner@rentdesk.id',
        password: 'rentdesk123',
        role: UserRole.manager,
      );
      expect(rejected, isFalse);
      expect(state.isAuthenticated, isFalse);
      expect(state.lastAuthError, contains('PIN'));

      final accepted = state.login(
        usernameOrEmail: 'owner@rentdesk.id',
        password: 'rentdesk123',
        role: UserRole.manager,
        managerPin: ManagerAccess.fallbackPin,
      );
      expect(accepted, isTrue);
      expect(state.currentRole, UserRole.manager);
    });

    test('login Google ke mode Manajer ditolak sebelum OAuth dimulai', () async {
      final fake = _PinFakeSupabase();
      final state = await buildState(fake);
      fake.setGoogleUser('uid-pin', 'pin@rentdesk.id', 'Pin Tester');

      final rejected = await state.loginWithGoogle(preferredRole: UserRole.manager);
      expect(rejected, isNotNull);
      expect(rejected, contains('PIN'));
      expect(state.isAuthenticated, isFalse);

      final accepted = await state.loginWithGoogle(
        preferredRole: UserRole.manager,
        managerPin: ManagerAccess.fallbackPin,
      );
      expect(accepted, isNull);
      expect(state.isAuthenticated, isTrue);
      expect(state.currentRole, UserRole.manager);
    });

    test('switchUser ke profil owner juga terlindungi PIN', () async {
      final state = await buildState(_PinFakeSupabase());
      final owner = state.users.firstWhere((u) => u.role == UserRole.manager);

      expect(state.switchUser(owner), isFalse);
      expect(state.currentRole, UserRole.frontDesk);

      expect(state.switchUser(owner, managerPin: ManagerAccess.fallbackPin), isTrue);
      expect(state.currentRole, UserRole.manager);
    });
  });

  group('Ganti PIN Manajer', () {
    test('validasi menolak PIN saat ini salah, PIN pendek, konfirmasi beda, dan PIN sama', () async {
      final state = await buildState(_PinFakeSupabase());

      expect(
        await state.changeManagerPin(currentPin: 'bukan-ini', newPin: '1234', confirmPin: '1234'),
        contains('saat ini'),
      );
      expect(
        await state.changeManagerPin(
          currentPin: ManagerAccess.fallbackPin,
          newPin: '12',
          confirmPin: '12',
        ),
        contains('minimal'),
      );
      expect(
        await state.changeManagerPin(
          currentPin: ManagerAccess.fallbackPin,
          newPin: '5678',
          confirmPin: '5679',
        ),
        contains('cocok'),
      );
      expect(
        await state.changeManagerPin(
          currentPin: ManagerAccess.fallbackPin,
          newPin: ManagerAccess.fallbackPin,
          confirmPin: ManagerAccess.fallbackPin,
        ),
        contains('berbeda'),
      );

      // Nothing changed: the old PIN still opens the view.
      expect(ManagerAccess.verify(ManagerAccess.fallbackPin), isTrue);
      expect(ManagerAccess.hasCustomPin, isFalse);
    });

    test('PIN baru langsung menggantikan PIN lama dan tersimpan ke server', () async {
      final fake = _PinFakeSupabase();
      final state = await buildState(fake);
      fake.setGoogleUser('uid-change', 'change@rentdesk.id', 'Change Tester');
      await state.loginWithGoogle(preferredRole: UserRole.frontDesk);

      expect(
        await state.changeManagerPin(
          currentPin: ManagerAccess.fallbackPin,
          newPin: '9876',
          confirmPin: '9876',
        ),
        isNull,
      );

      expect(ManagerAccess.hasCustomPin, isTrue);
      expect(ManagerAccess.verify('9876'), isTrue);
      expect(ManagerAccess.verify(ManagerAccess.fallbackPin), isFalse);
      expect(fake.remotePinHash, ManagerAccess.hashPin('9876'));
      expect(fake.upsertPinCalls, 1);
      // Written directly, so nothing had to be queued.
      expect(
        state.pendingSyncQueue.where((op) => op.type == SyncOperationType.upsertManagerPin),
        isEmpty,
      );

      // The gate enforces the new PIN from now on.
      expect(await state.switchActiveRole(UserRole.manager), isFalse);
      expect(await state.switchActiveRole(UserRole.manager, managerPin: '9876'), isTrue);
    });

    test('perubahan saat offline langsung berlaku lokal dan diantrekan untuk sinkronisasi', () async {
      final fake = _PinFakeSupabase();
      final state = await buildState(fake);
      fake.setGoogleUser('uid-offline', 'offline@rentdesk.id', 'Offline Tester');
      expect(await state.loginWithGoogle(preferredRole: UserRole.frontDesk), isNull);

      // The signal drops after login: every write now fails at the transport.
      fake.online = false;

      expect(
        await state.changeManagerPin(
          currentPin: ManagerAccess.fallbackPin,
          newPin: '1111',
          confirmPin: '1111',
        ),
        isNull,
      );

      // Effective immediately on this device...
      expect(ManagerAccess.verify('1111'), isTrue);
      expect(await state.switchActiveRole(UserRole.manager, managerPin: '1111'), isTrue);

      // ...and waiting in the queue for the next successful sync.
      await waitForQueuedPinOps(state);
      final queued =
          state.pendingSyncQueue.where((op) => op.type == SyncOperationType.upsertManagerPin).toList();
      expect(queued, hasLength(1));
      expect(queued.single.payload['manager_pin_hash'], ManagerAccess.hashPin('1111'));

      // Connectivity returns: the queued change reaches the server.
      fake.online = true;
      final flushed = await state.flushPendingSyncQueue();
      expect(flushed, greaterThanOrEqualTo(1));
      expect(fake.remotePinHash, ManagerAccess.hashPin('1111'));
      expect(
        state.pendingSyncQueue.where((op) => op.type == SyncOperationType.upsertManagerPin),
        isEmpty,
      );
    });

    test('nilai server dipakai saat tidak ada perubahan lokal yang menunggu', () async {
      final fake = _PinFakeSupabase();
      final state = await buildState(fake);
      fake.setGoogleUser('uid-server', 'server@rentdesk.id', 'Server Tester');
      await state.loginWithGoogle(preferredRole: UserRole.frontDesk);

      fake.remotePinHash = ManagerAccess.hashPin('5555');
      await state.refreshManagerPin();

      expect(ManagerAccess.verify('5555'), isTrue);
      expect(ManagerAccess.verify(ManagerAccess.fallbackPin), isFalse);
      expect(await state.switchActiveRole(UserRole.manager, managerPin: '5555'), isTrue);
    });

    test('perubahan lokal yang masih antre tidak ditimpa oleh nilai server', () async {
      final fake = _PinFakeSupabase();
      final state = await buildState(fake);
      fake.setGoogleUser('uid-pending', 'pending@rentdesk.id', 'Pending Tester');
      expect(await state.loginWithGoogle(preferredRole: UserRole.frontDesk), isNull);

      // Offline change: queued, never written to the server.
      fake.online = false;
      expect(
        await state.changeManagerPin(
          currentPin: ManagerAccess.fallbackPin,
          newPin: '2222',
          confirmPin: '2222',
        ),
        isNull,
      );
      await waitForQueuedPinOps(state);
      expect(
        state.pendingSyncQueue.where((op) => op.type == SyncOperationType.upsertManagerPin),
        hasLength(1),
      );

      // Let any in-flight offline flush attempt finish, then the server comes
      // back with a different (older) value.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      fake.online = true;
      fake.remotePinHash = ManagerAccess.hashPin('3333');
      await state.refreshManagerPin();

      expect(ManagerAccess.verify('2222'), isTrue);
      expect(ManagerAccess.verify('3333'), isFalse);
    });
  });

  group('Dialog & chip PIN Manajer', () {
    testWidgets('chip Manajer membuka dialog PIN dan hanya berpindah setelah PIN benar', (tester) async {
      final state = AppState(enableMlTraining: false);
      addTearDown(state.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: Center(child: RoleSwitcher(state: state))),
        ),
      );

      // Tap the Manajer chip -> the PIN dialog appears, nothing has changed.
      await tester.tap(find.text('Manajer'));
      await tester.pumpAndSettle();
      expect(find.text('Masuk Mode Manajer'), findsOneWidget);
      expect(state.currentRole, UserRole.frontDesk);

      // Wrong PIN keeps the dialog open and explains why.
      await tester.enterText(find.byType(TextField).first, 'keliru');
      await tester.tap(find.text('Lanjutkan'));
      await tester.pumpAndSettle();
      expect(find.text('Masuk Mode Manajer'), findsOneWidget);
      expect(find.text('PIN Manajer tidak valid.'), findsOneWidget);
      expect(state.currentRole, UserRole.frontDesk);

      // Correct PIN switches the view and closes the dialog.
      await tester.enterText(find.byType(TextField).first, ManagerAccess.fallbackPin);
      await tester.tap(find.text('Lanjutkan'));
      await tester.pumpAndSettle();
      expect(find.text('Masuk Mode Manajer'), findsNothing);
      expect(state.currentRole, UserRole.manager);
    });

    testWidgets('membatalkan dialog PIN meninggalkan tampilan semula', (tester) async {
      final state = AppState(enableMlTraining: false);
      addTearDown(state.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: Center(child: RoleSwitcher(state: state))),
        ),
      );

      await tester.tap(find.text('Manajer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Batal'));
      await tester.pumpAndSettle();

      expect(find.text('Masuk Mode Manajer'), findsNothing);
      expect(state.currentRole, UserRole.frontDesk);
    });

    test('verifikasi PIN menolak input kosong dan null', () {
      // The dialog contract used by every call site (role switcher, app bar
      // popup, login view): only a non-empty match passes.
      expect(ManagerAccess.verify(ManagerAccess.fallbackPin), isTrue);
      expect(ManagerAccess.verify(''), isFalse);
      expect(ManagerAccess.verify(null), isFalse);
      expect(ManagerAccess.verify('   '), isFalse);
    });
  });
}
