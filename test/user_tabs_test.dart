import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:rentdesk/main.dart';
import 'package:rentdesk/models/models.dart';
import 'package:rentdesk/providers/app_state.dart';
import 'package:rentdesk/services/manager_access.dart';

void main() {
  group('Per-User Tab System Tests (Job-based fixed tabs, no admin)', () {
    late AppState state;

    setUp(() {
      state = AppState(enableMlTraining: false);
    });

    test('Only 3 job-based users exist: Kasir, Mekanik, Owner (no administrator)', () {
      expect(state.users.length, 3);
      final usernames = state.users.map((u) => u.username).toList();
      expect(usernames, containsAll(['kasir', 'mekanik', 'owner']));
      expect(usernames.contains('admin'), isFalse);
    });

    test('Each user has fixed tabs strictly matching their specific job responsibilities', () {
      final kasir = state.users.firstWhere((u) => u.username == 'kasir');
      final mekanik = state.users.firstWhere((u) => u.username == 'mekanik');
      final owner = state.users.firstWhere((u) => u.username == 'owner');

      // Kasir tabs: Pekerjaan kasir adalah melayani sewa, katalog mobil, transaksi, dan cek fisik serah terima
      expect(kasir.tabs, [
        AppTabType.dashboard,
        AppTabType.fleet,
        AppTabType.rental,
        AppTabType.inspection,
      ]);
      expect(kasir.tabs.contains(AppTabType.maintenance), isFalse);
      expect(kasir.tabs.contains(AppTabType.reports), isFalse);
      expect(kasir.tabs.contains(AppTabType.aiAnalytics), isFalse);

      // Mekanik tabs: Pekerjaan mekanik adalah servis, cek kondisi armada, log kerusakan, dan AI kelaikan bengkel
      expect(mekanik.tabs, [
        AppTabType.maintenance,
        AppTabType.fleet,
        AppTabType.inspection,
        AppTabType.aiAnalytics,
      ]);
      expect(mekanik.tabs.contains(AppTabType.rental), isFalse);
      expect(mekanik.tabs.contains(AppTabType.dashboard), isFalse);
      expect(mekanik.tabs.contains(AppTabType.reports), isFalse);

      // Owner tabs: Pekerjaan manajer/owner adalah memantau semua ringkasan, armada, sewa, servis, laporan keuangan, dan AI
      expect(owner.tabs, [
        AppTabType.dashboard,
        AppTabType.fleet,
        AppTabType.rental,
        AppTabType.maintenance,
        AppTabType.reports,
        AppTabType.aiAnalytics,
      ]);
    });

    test('Login detects user profile and loads role and user-specific fixed tabs', () {
      // 1. Login as Mekanik
      final loginMekanik = state.login(
        usernameOrEmail: 'mekanik@rentdesk.id',
        password: 'rentdesk123',
        role: UserRole.mechanic,
      );
      expect(loginMekanik, isTrue);
      expect(state.currentRole, UserRole.mechanic);
      expect(state.activeTabs, contains(AppTabType.maintenance));
      expect(state.activeTabs, contains(AppTabType.aiAnalytics));
      expect(state.activeTabs.contains(AppTabType.rental), isFalse);

      // 2. Logout and login as Kasir
      state.logout();
      expect(state.isAuthenticated, isFalse);

      final loginKasir = state.login(
        usernameOrEmail: 'kasir@rentdesk.id',
        password: 'rentdesk123',
        role: UserRole.frontDesk,
      );
      expect(loginKasir, isTrue);
      expect(state.currentRole, UserRole.frontDesk);
      expect(state.activeTabs, contains(AppTabType.rental));
      expect(state.activeTabs, contains(AppTabType.inspection));
      expect(state.activeTabs.contains(AppTabType.maintenance), isFalse);
      expect(state.activeTabs.contains(AppTabType.aiAnalytics), isFalse);
    });

    test('Switching user switches fixed tabs immediately', () {
      final kasirUser = state.users.firstWhere((u) => u.username == 'kasir');
      final mekanikUser = state.users.firstWhere((u) => u.username == 'mekanik');
      final ownerUser = state.users.firstWhere((u) => u.username == 'owner');

      state.switchUser(kasirUser);
      expect(state.activeTabs.length, 4);
      expect(state.activeTabs, contains(AppTabType.rental));

      state.switchUser(mekanikUser);
      expect(state.activeTabs.length, 4);
      expect(state.activeTabs, contains(AppTabType.maintenance));
      expect(state.activeTabs.contains(AppTabType.rental), isFalse);

      // The Manajer persona is PIN-protected: without it, nothing changes.
      expect(state.switchUser(ownerUser), isFalse);
      expect(state.currentRole, UserRole.mechanic);

      expect(state.switchUser(ownerUser, managerPin: ManagerAccess.fallbackPin), isTrue);
      expect(state.activeTabs.length, 6);
      expect(state.activeTabs, contains(AppTabType.reports));
    });

    test('navigateToTab only navigates if tab is part of user job', () {
      state.login(
        usernameOrEmail: 'kasir@rentdesk.id',
        password: 'rentdesk123',
        role: UserRole.frontDesk,
      );

      // Navigate to existing tab (rental) succeeds
      final navigatedRental = state.navigateToTab(AppTabType.rental);
      expect(navigatedRental, isTrue);
      expect(state.activeTabs[state.currentTabIndex], AppTabType.rental);

      // Navigate to maintenance tab fails for kasir because it is not part of their job
      final navigatedMaint = state.navigateToTab(AppTabType.maintenance);
      expect(navigatedMaint, isFalse);
      expect(state.activeTabs.contains(AppTabType.maintenance), isFalse);
    });
  });

  testWidgets('App renders user tabs dynamically based on logged in user', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final appState = AppState(enableMlTraining: false);
    // Pre-authenticate as Kasir
    appState.login(
      usernameOrEmail: 'kasir@rentdesk.id',
      password: 'rentdesk123',
      role: UserRole.frontDesk,
    );

    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: appState,
        child: const RentDeskApp(),
      ),
    );
    await tester.pumpAndSettle();

    // Verify Kasir tabs are present in sidebar
    expect(find.text('Pusat Kasir'), findsWidgets);
    expect(find.text('Transaksi Sewa'), findsWidgets);
    expect(find.text('Inspeksi Fisik'), findsWidgets);
    expect(find.text('Jadwal Servis'), findsNothing);
  });
}
