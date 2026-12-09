import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/models.dart';
import '../services/connectivity_service.dart';
import '../services/local_cache_service.dart';
import '../services/maintenance_schedule.dart';
import '../services/manager_access.dart';
import '../services/mock_data.dart';
import '../services/privacy_security_service.dart';
import '../services/rental_pricing.dart';
import '../services/rental_service.dart';
import '../services/supabase_service.dart';
import '../services/sync_engine.dart';
import '../services/machine_learning/ml_service.dart';
import '../models/car_recommendation.dart';
import '../services/car_recommendation_service.dart';

class AppState extends ChangeNotifier {
  final LocalCacheService _localCache;
  final ConnectivityService _connectivity;
  final SupabaseService _supabase;
  final bool _enableAutoMonitor;
  StreamSubscription<AuthState>? _authSubscription;

  AppState({
    LocalCacheService? localCacheService,
    ConnectivityService? connectivityService,
    SupabaseService? supabaseService,
    CarRecommendationService? carRecommendationService,
    bool enableAutoMonitor = true,
    bool enableMlTraining = true,
  })  : _localCache = localCacheService ?? LocalCacheService(),
        _connectivity = connectivityService ?? ConnectivityService(),
        _supabase = supabaseService ?? SupabaseService(),
        _enableAutoMonitor = enableAutoMonitor,
        _enableMlTraining = enableMlTraining {
    _carRecommendationService =
        carRecommendationService ?? CarRecommendationService(supabaseService: _supabase);
    _syncEngine = SyncEngine(
      execute: _executeSyncOperation,
      persist: (queue) => _localCache.saveQueue(queue, accountKey: activeAccountKey),
      onChanged: notifyListeners,
      maxRetries: maxSyncRetries,
    );
  }

  late final SyncEngine _syncEngine;

  @override
  void dispose() {
    _disposed = true;
    _authSubscription?.cancel();
    _connectivity.stopMonitoring();
    super.dispose();
  }

  bool _disposed = false;
  // Predefined System Users (Tab tetap untuk setiap pengguna sesuai pekerjaannya)
  static final List<AppUser> initialUsers = [
    AppUser(
      id: 'usr-frontdesk-01',
      username: 'kasir',
      email: 'kasir@rentdesk.id',
      fullName: 'Siti Kasir (Front Desk)',
      password: 'rentdesk123',
      role: UserRole.frontDesk,
      avatarInitials: 'SK',
      tabs: const [
        AppTabType.dashboard,
        AppTabType.fleet,
        AppTabType.rental,
        AppTabType.inspection,
      ],
    ),
    AppUser(
      id: 'usr-mechanic-01',
      username: 'mekanik',
      email: 'mekanik@rentdesk.id',
      fullName: 'Bambang Bengkel (Mekanik)',
      password: 'rentdesk123',
      role: UserRole.mechanic,
      avatarInitials: 'BB',
      tabs: const [
        AppTabType.maintenance,
        AppTabType.fleet,
        AppTabType.inspection,
        AppTabType.aiAnalytics,
      ],
    ),
    AppUser(
      id: 'usr-manager-01',
      username: 'owner',
      email: 'owner@rentdesk.id',
      fullName: 'Hendra Gunawan (Owner/Manajer)',
      password: 'rentdesk123',
      role: UserRole.manager,
      avatarInitials: 'HG',
      tabs: const [
        AppTabType.dashboard,
        AppTabType.fleet,
        AppTabType.rental,
        AppTabType.maintenance,
        AppTabType.reports,
        AppTabType.aiAnalytics,
      ],
    ),
  ];

  static List<AppTabType> getDefaultTabsForRole(UserRole role) {
    switch (role) {
      case UserRole.frontDesk:
        return const [
          AppTabType.dashboard,
          AppTabType.fleet,
          AppTabType.rental,
          AppTabType.inspection,
        ];
      case UserRole.mechanic:
        return const [
          AppTabType.maintenance,
          AppTabType.fleet,
          AppTabType.inspection,
          AppTabType.aiAnalytics,
        ];
      case UserRole.manager:
        return const [
          AppTabType.dashboard,
          AppTabType.fleet,
          AppTabType.rental,
          AppTabType.maintenance,
          AppTabType.reports,
          AppTabType.aiAnalytics,
        ];
    }
  }

  final List<AppUser> _users = List.from(initialUsers);
  List<AppUser> get users => List.unmodifiable(_users);

  AppUser? _currentUser;
  AppUser? get currentUser => _currentUser;

  // Authentication State
  bool _isAuthenticated = false;
  bool _isGoogleAuthenticated = false;
  bool _isApplyingAuthSession = false;
  String _currentUsername = 'Kasir Utama';
  UserRole _pendingGoogleRole = UserRole.frontDesk;

  bool get isAuthenticated => _isAuthenticated;
  bool get isGoogleAuthenticated => _isGoogleAuthenticated;
  String get currentUsername => _currentUser?.fullName ?? _currentUsername;
  String get activeAccountKey {
    final user = _currentUser;
    if (!_isAuthenticated || user == null) return 'default';
    return user.email.trim().isNotEmpty
        ? user.email.trim().toLowerCase()
        : user.id;
  }

  /// Primary login flow using Google OAuth via Supabase Auth.
  ///
  /// Entering the Manajer view requires the PIN here too, so the OAuth popup is
  /// never opened for a request that would be rejected on return.
  Future<String?> loginWithGoogle({
    UserRole preferredRole = UserRole.frontDesk,
    String? managerPin,
  }) async {
    if (preferredRole == UserRole.manager && !ManagerAccess.verify(managerPin)) {
      lastAuthError = 'PIN Manajer tidak valid.';
      return 'PIN Manajer diperlukan untuk masuk ke mode Manajer.';
    }
    lastAuthError = null;
    _pendingGoogleRole = preferredRole;

    if (_isOfflineModeForced || !_supabase.isConnected) {
      return 'Koneksi internet & Supabase diperlukan untuk masuk via Google. Gunakan mode Offline/Demo jika berada di garasi minim sinyal.';
    }

    final online = await _connectivity.checkOnline();
    _isOnline = online;
    if (!online) {
      notifyListeners();
      return 'Perangkat sedang offline. Gunakan mode Offline/Demo untuk bekerja di area minim sinyal.';
    }

    try {
      final started = await _supabase.signInWithGoogle();
      if (!started) {
        return 'Login Google dibatalkan atau gagal membuka halaman otorisasi.';
      }

      final session = _supabase.currentAuthSession;
      if (session != null) {
        await _applySupabaseSession(session, preferredRole: preferredRole);
      }
      return null;
    } catch (e) {
      debugPrint('Google OAuth login error: $e');
      return 'Gagal masuk dengan Google: $e';
    }
  }

  /// Local-form login (demo & local accounts) that also tries to go online.
  ///
  /// When Supabase is reachable the credentials are verified by Supabase Auth
  /// and the session is applied exactly like a Google login - sync, AI
  /// recommendation, RLS and the shared Manajer PIN all work - with a one-time
  /// seed of the demo fleet on the first online login.
  ///
  /// On any failure (offline, unknown user, disabled Email provider) it falls
  /// back to the pre-existing local login, so the demo never breaks. When the
  /// online attempt was rejected but the local fallback succeeded,
  /// [lastLoginNotice] is set for the UI to surface.
  ///
  /// Returns null on success or a user-facing error message.
  Future<String?> loginWithPassword({
    required String usernameOrEmail,
    required String password,
    UserRole preferredRole = UserRole.frontDesk,
    String? managerPin,
  }) async {
    lastAuthError = null;
    lastLoginNotice = null;

    // Same Manajer gate as every other entry point.
    if (preferredRole == UserRole.manager && !ManagerAccess.verify(managerPin)) {
      lastAuthError = 'PIN Manajer tidak valid.';
      return 'PIN Manajer diperlukan untuk masuk ke mode Manajer.';
    }

    final query = usernameOrEmail.trim().toLowerCase();
    var onlineRejected = false;

    // Resolve the email for the online attempt: typed addresses are used
    // as-is, bare usernames map to the matching local account.
    String? email;
    if (query.contains('@')) {
      email = query;
    } else if (query.isNotEmpty) {
      final matchIndex = _users.indexWhere(
        (u) => u.username.toLowerCase() == query || u.email.toLowerCase() == query,
      );
      if (matchIndex != -1) email = _users[matchIndex].email;
    }

    final canTryOnline = email != null &&
        email.isNotEmpty &&
        _supabase.isConnected &&
        !_isOfflineModeForced;

    if (canTryOnline) {
      final reachable = await _connectivity.checkOnline();
      _isOnline = reachable;
      if (reachable) {
        // The auth-state listener may apply the session first; give it the
        // same role this call would (mirrors loginWithGoogle).
        _pendingGoogleRole = preferredRole;
        try {
          final session = await _supabase.signInWithPassword(
            email: email,
            password: password,
          );
          if (session != null) {
            await _applySupabaseSession(
              session,
              preferredRole: preferredRole,
              seedIfEmpty: true,
            );
            return null;
          }
          onlineRejected = true;
        } catch (e) {
          debugPrint('Password sign-in rejected, falling back to local: $e');
          onlineRejected = true;
        }
      }
    }

    // Local / offline path: exactly the pre-existing behavior.
    final success = login(
      usernameOrEmail: usernameOrEmail,
      password: password,
      role: preferredRole,
      managerPin: managerPin,
    );
    if (!success) {
      return lastAuthError ?? 'Kredensial login tidak valid.';
    }
    if (onlineRejected) {
      lastLoginNotice =
          'Login online gagal - masuk mode lokal. Periksa Email provider & akun demo di Supabase.';
    }
    return null;
  }

  Future<void> _applySupabaseSession(
    Session session, {
    UserRole? preferredRole,
    bool seedIfEmpty = false,
  }) async {
    if (_isApplyingAuthSession) return;
    _isApplyingAuthSession = true;
    try {
      final user = session.user;
      final requestedRole = preferredRole ?? _pendingGoogleRole;
      final profile = await _supabase.fetchOrCreateCurrentProfile(
        preferredRole: requestedRole,
      );

      // Step 2: the server profile is always the owner (MANAGER). The selected
      // persona is a local UI view mode and does not grant server privileges.
      final resolvedRole = requestedRole;
      final meta = user.userMetadata ?? const <String, dynamic>{};
      final fullName = (profile?['full_name'] ??
              meta['full_name'] ??
              meta['name'] ??
              user.email?.split('@').first ??
              'Petugas Google')
          .toString();
      final email = user.email ?? profile?['email']?.toString() ?? 'petugas@rentdesk.id';
      final initials = fullName
          .trim()
          .split(RegExp(r'\s+'))
          .where((s) => s.isNotEmpty)
          .take(2)
          .map((s) => s[0].toUpperCase())
          .join();

      final googleUser = AppUser(
        id: user.id,
        username: email.split('@').first.toLowerCase(),
        email: email,
        fullName: fullName,
        password: '',
        role: resolvedRole,
        avatarInitials: initials.isEmpty ? 'G' : initials,
        tabs: getDefaultTabsForRole(resolvedRole),
      );

      final existingIdx = _users.indexWhere((u) => u.id == googleUser.id || u.email.toLowerCase() == email.toLowerCase());
      if (existingIdx != -1) {
        _users[existingIdx] = googleUser;
      } else {
        _users.insert(0, googleUser);
      }

      _currentUser = googleUser;
      _currentRole = resolvedRole;
      _currentUsername = fullName;
      _isGoogleAuthenticated = true;
      _isAuthenticated = true;
      _currentTabIndex = 0;

      // First online demo login: push the demo fleet so the workspace looks
      // the same online as it does in local mode. One-time per owner and
      // skipped entirely when the account already has data. Rentals and
      // inspections stay out of it - bookings are created through RPCs.
      if (seedIfEmpty) {
        await _supabase.seedDatabaseIfEmpty(
          vehicles: SeedData.getVehicles(accountScope: activeAccountKey),
          customers: SeedData.getCustomers(accountScope: activeAccountKey),
          rules: SeedData.getMaintenanceRules(accountScope: activeAccountKey),
          rentals: const [],
          inspections: const [],
        );
      }

      // Google accounts start completely empty (no mock SeedData) and load
      // only their own cached / Supabase-persisted records.
      _clearWorkspaceData();
      await _loadAccountWorkspace(accountKey: activeAccountKey);
      notifyListeners();

      await syncWithSupabase();
      // Pick up the owner's Manajer PIN hash so every signed-in device gates
      // the same way (skipped when a local change is still queued).
      unawaited(refreshManagerPin());
    } finally {
      _isApplyingAuthSession = false;
    }
  }

  // ==========================================
  // MANAGER VIEW PIN
  // ==========================================

  /// Pulls the owner's Manajer PIN hash from Supabase.
  ///
  /// Precedence: a locally queued change is newer than the server row, so the
  /// server value is ignored while one is pending. A missing row (or a missing
  /// `manager_settings` table) keeps whatever this device already has.
  Future<void> refreshManagerPin() async {
    if (_disposed) return;
    if (!_isGoogleAuthenticated || !_supabase.isConnected) return;

    final hasPendingChange = _syncEngine.queue
        .any((op) => op.type == SyncOperationType.upsertManagerPin);
    if (hasPendingChange) return;

    final remote = await _supabase.fetchManagerPinHash();
    // The refresh is often fired unawaited at login; the screen may already
    // be gone by the time Supabase answers.
    if (_disposed) return;
    if (remote == null || remote == ManagerAccess.activeHash) return;

    ManagerAccess.setActiveHash(remote);
    await _localCache.saveManagerPinHash(remote);
    if (_disposed) return;
    notifyListeners();
  }

  /// Changes the Manajer view PIN.
  ///
  /// The new hash takes effect on this device immediately; it is written to
  /// Supabase when online and queued for sync when not, so an offline change
  /// still locks this browser right away and reaches other devices later.
  /// Returns null on success or a user-facing error message.
  Future<String?> changeManagerPin({
    required String currentPin,
    required String newPin,
    required String confirmPin,
  }) async {
    final error = ManagerAccess.validatePinChange(
      currentPin: currentPin,
      newPin: newPin,
      confirmPin: confirmPin,
    );
    if (error != null) return error;

    final hash = ManagerAccess.hashPin(newPin);
    ManagerAccess.setActiveHash(hash);
    await _localCache.saveManagerPinHash(hash);

    if (!_supabase.isConnected || !_isGoogleAuthenticated) {
      // Demo / local account with no Supabase session: there is no server row
      // to sync to, so the gate is enforced on this device only.
      notifyListeners();
      return null;
    }

    try {
      await _supabase.upsertManagerPinHash(hash);
    } catch (e) {
      // Offline or rejected: queue it so this device keeps the new PIN right
      // away and other devices pick it up on the next successful sync.
      debugPrint('Manager PIN upsert failed, queued for sync: $e');
      unawaited(_enqueueAndAttemptSync(
        SyncOperation(
          id: const Uuid().v4(),
          type: SyncOperationType.upsertManagerPin,
          payload: {'manager_pin_hash': hash},
          createdAt: DateTime.now(),
        ),
      ));
    }
    notifyListeners();
    return null;
  }

  bool login({
    required String usernameOrEmail,
    required String password,
    required UserRole role,
    String? managerPin,
  }) {
    _isGoogleAuthenticated = false;
    lastAuthError = null;
    lastLoginNotice = null;
    final query = usernameOrEmail.trim().toLowerCase();
    if (query.isEmpty || password.trim().isEmpty) {
      return false;
    }

    // Cari user yang cocok berdasarkan email atau username
    final matchIndex = _users.indexWhere(
      (u) => u.email.toLowerCase() == query || u.username.toLowerCase() == query,
    );

    // The Manajer view is PIN-protected. An existing account keeps its stored
    // role (below), so gate on the role that login will actually resolve to.
    final effectiveRole = matchIndex != -1 ? _users[matchIndex].role : role;
    if (effectiveRole == UserRole.manager && !ManagerAccess.verify(managerPin)) {
      lastAuthError = managerPin == null || managerPin.trim().isEmpty
          ? 'Mode Manajer memerlukan PIN. Pilih peran Manajer lalu masukkan PIN-nya.'
          : 'PIN Manajer tidak valid.';
      return false;
    }

    if (matchIndex != -1) {
      final matched = _users[matchIndex];
      _currentUser = AppUser(
        id: matched.id,
        username: matched.username,
        email: matched.email,
        fullName: matched.fullName,
        password: matched.password,
        role: matched.role,
        avatarInitials: matched.avatarInitials,
        tabs: matched.tabs,
      );
      _currentRole = _currentUser!.role;
      _currentUsername = _currentUser!.fullName;
    } else {
      // User baru (custom) dibuatkan profil dengan tab tetap sesuai pekerjaannya/perannya
      final name = usernameOrEmail.contains('@')
          ? usernameOrEmail.split('@').first
          : usernameOrEmail.trim();
      final email = usernameOrEmail.contains('@')
          ? usernameOrEmail.trim()
          : '${usernameOrEmail.toLowerCase().replaceAll(' ', '')}@rentdesk.id';

      final newUser = AppUser(
        id: SeedData.scopedId(email.toLowerCase(), 'user-profile'),
        username: name.toLowerCase(),
        email: email,
        fullName: name,
        password: password,
        role: role,
        tabs: getDefaultTabsForRole(role),
      );
      _users.add(newUser);
      _currentUser = newUser;
      _currentRole = role;
      _currentUsername = name;
    }

    _isAuthenticated = true;
    _currentTabIndex = 0;

    // Reset & load isolated local database for this account
    _seedAccountBaseline(accountScope: activeAccountKey);
    unawaited(_loadAccountWorkspace(accountKey: activeAccountKey));
    notifyListeners();
    return true;
  }

  void logout() {
    // Capture the scope before the session is reset so this account's
    // encrypted cache and pending queue are wiped immediately.
    final previousAccountKey = activeAccountKey;

    if (_isGoogleAuthenticated) {
      unawaited(_supabase.signOut());
    }
    _isGoogleAuthenticated = false;
    _isAuthenticated = false;
    _currentUser = null;
    _currentTabIndex = 0;
    _syncEngine.clear();
    _lastSyncTime = null;
    _isLoadedFromCache = false;
    // Keep the encrypted pending queue: unsynced work is restored on the next
    // login for this account and flushed then.
    unawaited(_localCache.clearAll(accountKey: previousAccountKey, keepQueue: true));
    _seedAccountBaseline(accountScope: 'default');
    notifyListeners();
  }

  // Active UI persona. Every account owns its workspace, so switching persona
  // only changes visible tabs/labels. It never writes to the server.
  UserRole _currentRole = UserRole.frontDesk;
  UserRole get currentRole => _currentUser?.role ?? _currentRole;

  /// Reason the last [login] attempt was rejected, when it was rejected by the
  /// Manajer PIN gate rather than by bad credentials. Null otherwise.
  String? lastAuthError;

  /// Non-fatal note from [loginWithPassword]: Supabase rejected the online
  /// attempt (or it was unreachable) and the local fallback was used instead.
  /// The UI surfaces this so a missing Email-provider setup is noticeable.
  String? lastLoginNotice;

  /// Switches the visible persona.
  ///
  /// Entering [UserRole.manager] always requires the manager PIN - there is no
  /// "unlocked" state, so every switch is verified. Returns false (and changes
  /// nothing) when the PIN is missing or wrong.
  Future<bool> switchActiveRole(UserRole role, {String? managerPin}) async {
    if (role == UserRole.manager && !ManagerAccess.verify(managerPin)) {
      lastAuthError = 'PIN Manajer tidak valid.';
      return false;
    }
    lastAuthError = null;
    _currentRole = role;
    if (_currentUser != null) {
      final current = _currentUser!;
      _currentUser = AppUser(
        id: current.id,
        username: current.username,
        email: current.email,
        fullName: current.fullName,
        password: current.password,
        role: role,
        avatarInitials: current.avatarInitials,
        tabs: getDefaultTabsForRole(role),
      );
    }
    _currentTabIndex = 0;
    notifyListeners();
    return true;
  }

  /// Switches to another stored account/persona.
  ///
  /// Same Manajer PIN gate as [switchActiveRole]: a stored owner profile cannot
  /// be used to slip into the Manajer view without the PIN.
  bool switchUser(AppUser user, {String? managerPin}) {
    if (user.role == UserRole.manager && !ManagerAccess.verify(managerPin)) {
      lastAuthError = 'PIN Manajer tidak valid.';
      return false;
    }
    lastAuthError = null;
    _currentUser = user;
    _currentRole = user.role;
    _currentUsername = user.fullName;
    _currentTabIndex = 0;
    notifyListeners();
    return true;
  }

  // Tab Sistem Tetap per Pengguna sesuai Pekerjaannya
  List<AppTabType> get activeTabs {
    if (_currentUser != null && _currentUser!.tabs.isNotEmpty) {
      return List.unmodifiable(_currentUser!.tabs);
    }
    return getDefaultTabsForRole(currentRole);
  }

  bool navigateToTab(AppTabType tabType) {
    final idx = activeTabs.indexOf(tabType);
    if (idx != -1) {
      setTabIndex(idx);
      return true;
    }
    return false;
  }

  // Active Tab Index
  int _currentTabIndex = 0;
  int get currentTabIndex => _currentTabIndex;

  void setTabIndex(int index) {
    _currentTabIndex = index;
    notifyListeners();
  }

  // Supabase & Offline-First Sync Status
  bool _isSyncing = false;
  bool get isSyncing => _isSyncing;

  bool _isOnline = true;
  bool _isOfflineModeForced = false;
  bool _isLoadedFromCache = false;
  DateTime? _lastCachedAt;

  bool get isOnline => _isOnline && !_isOfflineModeForced;
  bool get isOfflineModeForced => _isOfflineModeForced;
  bool get isLoadedFromCache => _isLoadedFromCache;
  DateTime? get lastCachedAt => _lastCachedAt;

  List<SyncOperation> get pendingSyncQueue => _syncEngine.queue;
  int get pendingSyncCount => _syncEngine.pendingCount;
  int get failedSyncCount => _syncEngine.failedCount;

  /// How many times an operation may fail before it becomes a dead letter.
  static const int maxSyncRetries = 5;

  DateTime? _lastSyncTime;
  DateTime? get lastSyncTime => _lastSyncTime;

  String? _syncError;
  String? get syncError => _syncError;

  // Role-Based PII & Retention Helpers
  bool get canViewCustomerPii => PrivacySecurityService.canViewCustomerPii(currentRole);
  bool get canManageRetention => PrivacySecurityService.canManageRetention(currentRole);
  int get expiredRetentionCount =>
      _customers.where((c) => PrivacySecurityService.isRetentionExpired(c)).length;
  int get anonymizedCustomerCount =>
      _customers.where((c) => c.isPiiAnonymized).length;

  Future<void> setOfflineModeForced(bool forced) async {
    _isOfflineModeForced = forced;
    notifyListeners();
    if (!forced) {
      await checkConnectivityAndSync();
    }
  }

  Future<void> checkConnectivityAndSync() async {
    if (_isOfflineModeForced) {
      _isOnline = false;
      notifyListeners();
      return;
    }
    final reachable = await _connectivity.checkOnline();
    _isOnline = reachable;
    notifyListeners();
    if (reachable) {
      await syncWithSupabase();
    }
  }

  // Data Collections
  List<Vehicle> _vehicles = [];
  List<Customer> _customers = [];
  List<Rental> _rentals = [];
  final List<Inspection> _inspections = [];
  List<MaintenanceRule> _maintenanceRules = [];

  List<Vehicle> get vehicles => _vehicles;
  List<Customer> get customers => _customers;
  List<Rental> get rentals => _rentals;
  List<Inspection> get inspections => _inspections;
  List<MaintenanceRule> get maintenanceRules => _maintenanceRules;

  // Machine Learning Service
  final MlService _mlService = MlService();
  MlService get mlService => _mlService;

  // AI Recommendation Service (Supabase Edge Function `car-recommendation`)
  late final CarRecommendationService _carRecommendationService;
  CarRecommendationService get carRecommendationService => _carRecommendationService;

  final bool _enableMlTraining;

  void reTrainMlModels() {
    if (!_enableMlTraining || _disposed) return;
    _mlService.initAndTrainAllModels(vehicles: _vehicles, rentals: _rentals);
    notifyListeners();
  }

  bool _mlTrainingScheduled = false;

  /// Defers ML retraining to after the current frame: it trains thousands of
  /// epochs and used to block login/sync. Multiple calls coalesce into one run.
  void _scheduleMlTraining() {
    if (!_enableMlTraining || _mlTrainingScheduled || _disposed) return;
    _mlTrainingScheduled = true;

    void run() {
      _mlTrainingScheduled = false;
      if (!_disposed) reTrainMlModels();
    }

    try {
      SchedulerBinding.instance.addPostFrameCallback((_) => run());
    } catch (_) {
      // No Flutter binding (pure Dart tests): defer to the microtask queue.
      scheduleMicrotask(run);
    }
  }

  // --- ML Integration Helper Methods ---
  
  /// 1. Linear Regression: Prediksi Biaya Servis Kendaraan Berdasarkan Odometer & Usia
  double getPredictedMaintenanceCost(Vehicle vehicle) {
    final age = (DateTime.now().year - vehicle.yearMade).toDouble().clamp(1.0, 25.0);
    return _mlService.predictMaintenanceCost(
      odometerKm: vehicle.odometerCurrent.toDouble(),
      vehicleAgeYears: age,
    );
  }

  /// 2. Logistic Regression: Prediksi Risiko Keterlambatan Pengembalian
  double getPredictedRentalLateProbability(Rental rental) {
    final custId = rental.customerId;
    final pastRentals = _rentals.where((r) => r.customerId == custId && r.id != rental.id);
    final hasPastLate = pastRentals.any((r) => r.isOverdue || r.overtimeFee > 0);

    // Use this rental's real odometer readings when inspections exist;
    // otherwise fall back to the training default.
    final checkout = _inspections
        .where((i) => i.rentalId == rental.id && i.type == 'CHECK_OUT')
        .lastOrNull;
    final checkin = _inspections
        .where((i) => i.rentalId == rental.id && i.type == 'CHECK_IN')
        .lastOrNull;
    final days = rental.durationDays <= 0 ? 1 : rental.durationDays;

    var kmPerDay = 75.0;
    if (checkout != null && checkin != null) {
      kmPerDay = ((checkin.odometer - checkout.odometer) / days).clamp(1.0, 500.0).toDouble();
    } else if (checkout != null) {
      final vehicle = _vehicles.where((v) => v.id == rental.vehicleId).firstOrNull;
      if (vehicle != null && vehicle.odometerCurrent >= checkout.odometer) {
        kmPerDay = ((vehicle.odometerCurrent - checkout.odometer) / days).clamp(1.0, 500.0).toDouble();
      }
    }

    return _mlService.predictRentalLateProbability(
      durationDays: rental.durationDays.toDouble(),
      hasPastLate: hasPastLate,
      kmPerDay: kmPerDay,
      // No birthdate is stored for customers, so the model keeps its default.
      customerAge: 30.0,
    );
  }

  /// 3. Naive Bayes: Evaluasi Kelayakan & Screening Pelanggan
  NaiveBayesPrediction getCustomerEligibility(Customer customer) {
    if (customer.isBlacklisted) {
      return NaiveBayesPrediction(
        bestClass: 'TOLAK / BLACKLIST',
        probabilities: {'TOLAK / BLACKLIST': 0.98, 'VERIFIKASI KETAT': 0.02, 'LAYAK SEWA (Aman)': 0.0},
      );
    }
    final hasKtp = customer.nik.isNotEmpty;
    final hasSim = customer.simNumber.isNotEmpty;
    final docScore = (hasKtp && hasSim) ? 3.0 : (hasKtp || hasSim ? 2.0 : 1.0);
    final isLocal = (customer.address ?? '').isNotEmpty;
    return _mlService.screenCustomerEligibility(
      docScore: docScore,
      isLocalDomicile: isLocal,
      jobStatusScore: 3.0,
      hasEmergencyContact: customer.phoneNumber.isNotEmpty,
    );
  }

  /// 4. Support Vector Machine (SVM): Evaluasi Kelayakan Armada & Keputusan Jalan/Bengkel
  SvmPrediction getVehicleSafetyEvaluation(Vehicle vehicle) {
    int kmSinceService = 2500;
    final rules = _maintenanceRules.where((r) => r.vehicleId == vehicle.id).toList();
    if (rules.isNotEmpty) {
      final lastKm = rules.map((r) => r.lastServiceKm).reduce((a, b) => a > b ? a : b);
      kmSinceService = (vehicle.odometerCurrent - lastKm).clamp(0, 50000);
    } else {
      kmSinceService = (vehicle.odometerCurrent % 10000);
    }

    final vehicleInspections = _inspections.where((i) => i.vehicleId == vehicle.id);
    int defectCount = 0;
    for (var insp in vehicleInspections) {
      defectCount += insp.bodyDefects.length;
    }

    double complaintScore = vehicle.status == VehicleStatus.perawatan ? 8.0 : (defectCount > 3 ? 5.0 : 2.0);

    return _mlService.evaluateFleetSafety(
      kmSinceLastService: kmSinceService.toDouble(),
      defectCount: defectCount.toDouble(),
      complaintScore: complaintScore,
    );
  }

  int getVehicleDefectCount(String vehicleId) {
    final vehicleInspections = _inspections.where((i) => i.vehicleId == vehicleId);
    int defectCount = 0;
    for (var insp in vehicleInspections) {
      defectCount += insp.bodyDefects.length;
    }
    return defectCount;
  }

  // Selected Item for Master-Detail View
  Vehicle? _selectedVehicle;

  Vehicle? get selectedVehicle => _selectedVehicle;

  void selectVehicle(Vehicle? v) {
    _selectedVehicle = v;
    notifyListeners();
  }

  // Search & Filter State
  String _vehicleSearchQuery = '';
  VehicleStatus? _statusFilter;
  String? _transmissionFilter;
  String? _categoryFilter;

  String get vehicleSearchQuery => _vehicleSearchQuery;
  VehicleStatus? get statusFilter => _statusFilter;
  String? get transmissionFilter => _transmissionFilter;
  String? get categoryFilter => _categoryFilter;

  void setVehicleSearch(String q) {
    _vehicleSearchQuery = q.toLowerCase();
    notifyListeners();
  }

  void setStatusFilter(VehicleStatus? status) {
    _statusFilter = status;
    notifyListeners();
  }

  void setTransmissionFilter(String? trans) {
    _transmissionFilter = trans;
    notifyListeners();
  }

  void setCategoryFilter(String? cat) {
    _categoryFilter = cat;
    notifyListeners();
  }

  void clearFilters() {
    _vehicleSearchQuery = '';
    _statusFilter = null;
    _transmissionFilter = null;
    _categoryFilter = null;
    notifyListeners();
  }

  // Filtered Vehicles for Data Grid & Matrix (<200ms latency)
  List<Vehicle> get filteredVehicles {
    return _vehicles.where((v) {
      if (_statusFilter != null && v.status != _statusFilter) return false;
      if (_transmissionFilter != null && v.transmission != _transmissionFilter) return false;
      if (_categoryFilter != null && v.category != _categoryFilter) return false;

      if (_vehicleSearchQuery.isNotEmpty) {
        final matchesPlate = v.plateNumber.toLowerCase().contains(_vehicleSearchQuery);
        final matchesBrand = v.brand.toLowerCase().contains(_vehicleSearchQuery);
        final matchesModel = v.model.toLowerCase().contains(_vehicleSearchQuery);
        if (!matchesPlate && !matchesBrand && !matchesModel) return false;
      }
      return true;
    }).toList();
  }

  void _clearWorkspaceData() {
    _vehicles = [];
    _customers = [];
    _maintenanceRules = [];
    _rentals = [];
    _inspections.clear();
    _selectedVehicle = null;
    evaluateAllMaintenance();
    _scheduleMlTraining();
  }

  void _seedAccountBaseline({required String accountScope}) {
    _vehicles = SeedData.getVehicles(accountScope: accountScope);
    _customers = SeedData.getCustomers(accountScope: accountScope);
    _maintenanceRules = SeedData.getMaintenanceRules(accountScope: accountScope);
    _rentals = SeedData.getRentals(_vehicles, _customers, accountScope: accountScope);
    _inspections.clear();

    if (_rentals.isNotEmpty) {
      final activeRental = _rentals.first;
      _inspections.add(
        Inspection(
          id: SeedData.scopedId(accountScope, 'e0000000-0000-4000-a000-000000000001'),
          rentalId: activeRental.id,
          vehicleId: activeRental.vehicleId,
          type: 'CHECK_OUT',
          odometer: 48900,
          fuelLevel: 8,
          bodyDefects: [
            BodyDefectPoint(
              id: 'def-1',
              view: 'front',
              x: 0.35,
              y: 0.65,
              type: 'scratch',
              severity: 'low',
              notes: 'Goresan tipis bumper depan kiri',
            ),
          ],
          notes: 'Serah terima unit ke pelanggan',
          createdAt: activeRental.startTime,
        ),
      );
    }

    if (_vehicles.isNotEmpty) {
      _selectedVehicle = _vehicles.first;
    }

    evaluateAllMaintenance();
    _scheduleMlTraining();
  }

  Future<void> _loadAccountWorkspace({required String accountKey}) async {
    _isLoadedFromCache = false;
    _lastSyncTime = null;
    _lastCachedAt = null;
    await _restoreFromLocalCache(accountKey: accountKey);
  }

  // Initialize Data (Offline-First: Immediate baseline -> Local Cache -> Auto-Sync)
  Future<void> loadInitialData() async {
    // 0. Device-level Manajer PIN hash, so the login/role gate is correct from
    //    the very first frame (verify() is synchronous by design).
    ManagerAccess.setActiveHash(await _localCache.loadManagerPinHash());

    // 1. Instant local baseline render so UI never blocks
    _seedAccountBaseline(accountScope: activeAccountKey);
    notifyListeners();

    // 2. Restore persisted offline-first snapshot & pending sync queue if present
    await _restoreFromLocalCache(accountKey: activeAccountKey);

    // 3. Listen to Supabase Google OAuth state changes & restore existing session
    if (_supabase.isConnected) {
      _authSubscription?.cancel();
      _authSubscription = _supabase.authStateChanges?.listen((authState) {
        if ((authState.event == AuthChangeEvent.signedIn ||
                authState.event == AuthChangeEvent.initialSession) &&
            authState.session != null &&
            !_isAuthenticated) {
          unawaited(_applySupabaseSession(authState.session!));
        } else if (authState.event == AuthChangeEvent.signedOut && _isGoogleAuthenticated) {
          _isGoogleAuthenticated = false;
          _isAuthenticated = false;
          notifyListeners();
        }
      });

      final existingSession = _supabase.currentAuthSession;
      if (existingSession != null && !_isAuthenticated) {
        await _applySupabaseSession(existingSession);
      }
    }

    // 4. Start connectivity monitor for automatic sync when returning online
    if (_enableAutoMonitor) {
      _connectivity.startMonitoring(
        onStatusChanged: (online) {
          _isOnline = online;
          notifyListeners();
          if (online && !_isOfflineModeForced && _isAuthenticated) {
            syncWithSupabase();
          }
        },
      );
    }

    // 5. Probe connectivity & sync with Supabase if already authenticated
    if (_isAuthenticated) {
      await checkConnectivityAndSync();
    } else {
      _isOnline = await _connectivity.checkOnline();
      notifyListeners();
    }
  }

  Future<void> _restoreFromLocalCache({String? accountKey}) async {
    final targetKey = accountKey ?? activeAccountKey;
    final snapshot = await _localCache.loadSnapshot(accountKey: targetKey);
    final queue = await _localCache.loadQueue(accountKey: targetKey);

    _syncEngine.restore(queue);

    if (snapshot != null &&
        (snapshot.vehicles.isNotEmpty ||
            snapshot.customers.isNotEmpty ||
            snapshot.rentals.isNotEmpty ||
            _isGoogleAuthenticated)) {
      _vehicles = snapshot.vehicles;
      if (snapshot.customers.isNotEmpty || _isGoogleAuthenticated) {
        _customers = snapshot.customers;
      }
      if (snapshot.maintenanceRules.isNotEmpty || _isGoogleAuthenticated) {
        _maintenanceRules = snapshot.maintenanceRules;
      }
      _rentals = snapshot.rentals;
      _inspections
        ..clear()
        ..addAll(snapshot.inspections);
      _lastCachedAt = snapshot.cachedAt;
      _lastSyncTime = snapshot.lastSyncedAt;
      _isLoadedFromCache = true;

      // Backfill schedules for real (Google) accounts only. The demo baseline
      // already ships its own rules and should not seed extra schedules.
      // Do not queue here: the server may already have newer rules, so the
      // authoritative backfill happens after a successful fetch instead.
      if (_isGoogleAuthenticated) {
        ensureMaintenanceSchedules(queueSync: false);
      }

      _selectedVehicle = _vehicles.isEmpty
          ? null
          : _vehicles.firstWhere(
              (v) => v.id == _selectedVehicle?.id,
              orElse: () => _vehicles.first,
            );

      evaluateAllMaintenance();
      _scheduleMlTraining();
      notifyListeners();
    } else {
      await _persistSnapshotToCache(accountKey: targetKey);
    }
  }

  Future<void> _persistSnapshotToCache({String? accountKey}) async {
    _lastCachedAt = DateTime.now();
    await _localCache.saveSnapshot(
      accountKey: accountKey ?? activeAccountKey,
      vehicles: _vehicles,
      customers: _customers,
      maintenanceRules: _maintenanceRules,
      rentals: _rentals,
      inspections: _inspections,
      lastSyncedAt: _lastSyncTime,
    );
  }

  Future<void> _enqueueAndAttemptSync(SyncOperation operation) async {
    await _syncEngine.enqueue(operation);
    await _persistSnapshotToCache();

    if (isOnline) {
      await flushPendingSyncQueue();
    }
  }

  /// Flushes queued offline operations to Supabase in FIFO order.
  Future<int> flushPendingSyncQueue() {
    return _syncEngine.flush(
      isEnabled: () => !_isOfflineModeForced,
      checkReachable: () async {
        final reachable = await _connectivity.checkOnline();
        _isOnline = reachable;
        return reachable;
      },
      onAllFlushed: () async {
        _lastSyncTime = DateTime.now();
        await _persistSnapshotToCache();
      },
    );
  }

  /// Discards every dead-lettered operation, rolling back the optimistic local
  /// rows they created so no phantom unit/customer is left behind.
  Future<void> clearFailedSyncOperations() async {
    final failed = _syncEngine.queue.where((op) => op.isDeadLetter).toList();
    for (final op in failed) {
      await discardSyncOperation(op);
    }
  }

  /// Removes one queued operation (e.g. a payload the server permanently
  /// rejects) and rolls back the optimistic local row it added.
  Future<void> discardSyncOperation(SyncOperation operation) async {
    await _syncEngine.remove(operation.id);

    if (operation.type == SyncOperationType.upsertVehicle) {
      final payload = operation.payload['vehicle'];
      final vehicleId = payload is Map ? payload['id']?.toString() : null;
      if (vehicleId != null) {
        _vehicles.removeWhere((v) => v.id == vehicleId);
        // The unit's default schedule is queued as its own operation, so drop
        // those local rules and their still-pending upsert too.
        _maintenanceRules.removeWhere((r) => r.vehicleId == vehicleId);
        final orphanedRuleOps = _syncEngine.queue.where((op) {
          if (op.type != SyncOperationType.upsertMaintenanceRule) return false;
          final rules = op.payload['rules'];
          if (rules is! List || rules.isEmpty) return false;
          return rules.every((row) => row is Map && row['vehicle_id']?.toString() == vehicleId);
        }).toList();
        for (final ruleOp in orphanedRuleOps) {
          await _syncEngine.remove(ruleOp.id);
        }
      }
    } else if (operation.type == SyncOperationType.upsertCustomer) {
      final payload = operation.payload['customer'];
      final customerId = payload is Map ? payload['id']?.toString() : null;
      if (customerId != null) {
        _customers.removeWhere((c) => c.id == customerId);
      }
    }

    await _persistSnapshotToCache();
    notifyListeners();
  }

  /// Re-queues a dead-lettered operation for another sync attempt (e.g. after
  /// the server-side function has been fixed) instead of discarding it.
  Future<void> retryFailedSyncOperation(SyncOperation operation) async {
    await _syncEngine.retryDeadLetter(operation);
    if (isOnline) {
      await flushPendingSyncQueue();
    }
  }

  Future<SyncFailure?> _executeSyncOperation(SyncOperation op) async {
    try {
      switch (op.type) {
        case SyncOperationType.createBooking:
          await _executeCreateBooking(op.payload);
          return null;

        case SyncOperationType.checkOut:
          final ok = await _executeCheckOut(op.payload);
          return ok
              ? null
              : const SyncFailure('Data check-out tidak lengkap dan tidak dapat diproses ulang.', permanent: true);

        case SyncOperationType.checkIn:
          final ok = await _executeCheckIn(op.payload);
          return ok
              ? null
              : const SyncFailure('Data check-in tidak lengkap dan tidak dapat diproses ulang.', permanent: true);

        case SyncOperationType.completeMaintenance:
          final vehicleId = op.payload['vehicle_id'].toString();
          final serviceTypes = _serviceTypesFromPayload(op.payload);
          final odometer = (op.payload['odometer'] as num?)?.toInt() ?? 0;
          final workshopName = op.payload['workshop_name']?.toString() ?? '';
          final cost = (op.payload['cost'] as num?)?.toDouble() ?? 0;
          final ruleId = op.payload['rule_id']?.toString();
          final logId = op.payload['log_id'].toString();
          final completedDate = DateTime.tryParse(op.payload['completed_date']?.toString() ?? '') ?? DateTime.now();

          final okVehicle = await _supabase.updateVehicleStatus(vehicleId, VehicleStatus.tersedia, odometer: odometer);
          if (!okVehicle) {
            return const SyncFailure('Gagal memperbarui status kendaraan.');
          }

          final updatedRules = _rulesFromPayload(op.payload);
          if (updatedRules.isNotEmpty) {
            // Upsert instead of update so a rule that has never reached the
            // server (offline first run) is still persisted correctly.
            await _supabase.upsertMaintenanceRules(updatedRules);
          } else {
            // Backward compatibility for operations queued before schedules
            // carried their full rule payload.
            for (final serviceType in serviceTypes) {
              await _supabase.updateMaintenanceRule(
                vehicleId: vehicleId,
                serviceType: serviceType,
                lastServiceKm: odometer,
                lastServiceDate: completedDate,
              );
            }
          }
          final okLog = await _supabase.logMaintenance(
            id: logId,
            vehicleId: vehicleId,
            ruleId: ruleId,
            serviceType: serviceTypes.join(', '),
            workshopName: workshopName,
            odometerAtService: odometer,
            totalCost: cost,
          );
          return okLog ? null : const SyncFailure('Gagal menyimpan log perawatan.');

        case SyncOperationType.upsertVehicle:
          final vehicle = Vehicle.fromJson(Map<String, dynamic>.from(op.payload['vehicle']));
          await _supabase.upsertVehicle(vehicle);
          return null;

        case SyncOperationType.upsertCustomer:
          final customer = Customer.fromJson(Map<String, dynamic>.from(op.payload['customer']));
          await _supabase.upsertCustomer(customer);
          return null;

        case SyncOperationType.upsertMaintenanceRule:
          final rules = _rulesFromPayload(op.payload);
          if (rules.isEmpty) {
            return const SyncFailure('Payload jadwal servis kosong dan tidak dapat diproses ulang.', permanent: true);
          }
          await _supabase.upsertMaintenanceRules(rules);
          return null;

        case SyncOperationType.deleteMaintenanceRule:
          final ruleIds = (op.payload['rule_ids'] as List?)
                  ?.map((value) => value.toString())
                  .where((value) => value.isNotEmpty)
                  .toList() ??
              const <String>[];
          if (ruleIds.isEmpty) {
            return const SyncFailure('Payload hapus jadwal servis kosong dan tidak dapat diproses ulang.', permanent: true);
          }
          await _supabase.deleteMaintenanceRules(ruleIds);
          return null;

        case SyncOperationType.anonymizeCustomerPii:
          final customerId = op.payload['customer_id'].toString();
          final ok = await _supabase.anonymizeCustomerPii(customerId);
          return ok ? null : const SyncFailure('Gagal menganonimkan data pelanggan.');

        case SyncOperationType.upsertManagerPin:
          final hash = op.payload['manager_pin_hash']?.toString().trim() ?? '';
          if (hash.isEmpty) {
            return const SyncFailure('Payload PIN Manajer kosong dan tidak dapat diproses ulang.', permanent: true);
          }
          await _supabase.upsertManagerPinHash(hash);
          return null;
      }
    } catch (e) {
      debugPrint('Sync operation ${op.type.code} failed: $e');
      return _syncFailureFrom(e);
    }
  }

  /// Reads an optional `rules` list from a sync payload.
  List<MaintenanceRule> _rulesFromPayload(Map<String, dynamic> payload) {
    final raw = payload['rules'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((row) => MaintenanceRule.fromJson(Map<String, dynamic>.from(row)))
        .where((rule) => rule.id.isNotEmpty && rule.vehicleId.isNotEmpty)
        .toList();
  }

  /// Reads the service names from a completion payload, supporting both the
  /// current `service_types` list and the legacy single `service_type` value.
  List<String> _serviceTypesFromPayload(Map<String, dynamic> payload) {
    final raw = payload['service_types'];
    if (raw is List) {
      final names = raw.map((value) => value.toString().trim()).where((value) => value.isNotEmpty).toList();
      if (names.isNotEmpty) return names;
    }
    final legacy = payload['service_type']?.toString().trim() ?? '';
    return legacy.isEmpty ? const [] : [legacy];
  }

  /// Converts a thrown write error into a user-facing [SyncFailure], flagging
  /// errors that retrying cannot fix (duplicate keys, RLS, malformed rows).
  SyncFailure _syncFailureFrom(Object error) {
    if (error is PostgrestException) {
      final code = error.code ?? '';
      final message = error.message;

      if (code == '23505') {
        return SyncFailure(_describeUniqueViolation(message), permanent: true);
      }

      const permanentCodes = {
        '23502', // not-null violation
        '23503', // foreign-key violation
        '23514', // check-constraint violation
        '42501', // insufficient privilege / RLS
        '42703', // undefined column
        '42P01', // undefined table
        'PGRST204', // column not found in schema cache
      };
      if (permanentCodes.contains(code)) {
        return SyncFailure('Server menolak data: $message', permanent: true);
      }

      return SyncFailure('Server menolak data${code.isEmpty ? '' : ' ($code)'}: $message');
    }

    return SyncFailure('Gagal mengirim ke server: $error');
  }

  /// Turns Postgres unique-violation text into an actionable Indonesian message.
  String _describeUniqueViolation(String message) {
    final lower = message.toLowerCase();
    if (lower.contains('uq_vehicles_owner_vin') || lower.contains('vehicles_vin_key')) {
      return 'VIN / nomor rangka kendaraan sudah terdaftar. Gunakan VIN unit yang berbeda.';
    }
    if (lower.contains('uq_vehicles_owner_plate') || lower.contains('vehicles_plate_number_key')) {
      return 'Nomor polisi sudah terdaftar di armada.';
    }
    if (lower.contains('uq_customers_owner_nik') || lower.contains('customers_nik_key')) {
      return 'NIK pelanggan sudah terdaftar.';
    }
    if (lower.contains('uq_rentals_owner_tx') || lower.contains('rentals_transaction_code_key')) {
      return 'Kode transaksi sewa sudah digunakan.';
    }
    return 'Data sudah ada (duplikat): $message';
  }

  Future<void> _executeCreateBooking(Map<String, dynamic> payload) async {
    // Step 2 queue payload (server-authoritative RPC).
    if (payload.containsKey('rental_id') || payload.containsKey('client_request_id')) {
      final result = await _supabase.createBookingRpc(
        customerId: payload['customer_id'].toString(),
        vehicleId: payload['vehicle_id'].toString(),
        startTime: DateTime.parse(payload['start_time'].toString()),
        plannedEndTime: DateTime.parse(payload['planned_end_time'].toString()),
        downPayment: (payload['down_payment'] as num?)?.toDouble() ?? 0,
        depositAmount: (payload['deposit_amount'] as num?)?.toDouble() ?? 0,
        notes: payload['notes']?.toString(),
        clientRequestId: payload['client_request_id']?.toString(),
        rentalId: payload['rental_id']?.toString(),
      );
      _reconcileServerResult(result);
      return;
    }

    // Backward compatibility: a pre-Step-2 queue entry stored the full rental.
    final rental = Rental.fromJson(Map<String, dynamic>.from(payload['rental']));
    final result = await _supabase.createBookingRpc(
      customerId: rental.customerId,
      vehicleId: rental.vehicleId,
      startTime: rental.startTime,
      plannedEndTime: rental.plannedEndTime,
      downPayment: rental.downPayment,
      depositAmount: rental.depositAmount,
      notes: rental.notes,
      clientRequestId: rental.id,
      rentalId: rental.id,
    );
    _reconcileServerResult(result);
  }

  Future<bool> _executeCheckOut(Map<String, dynamic> payload) async {
    final inspection = payload['inspection'] != null
        ? Inspection.fromJson(Map<String, dynamic>.from(payload['inspection']))
        : null;
    final rental = payload['rental'] != null
        ? Rental.fromJson(Map<String, dynamic>.from(payload['rental']))
        : null;

    final rentalId = payload['rental_id']?.toString() ?? rental?.id;
    final odometerStart = (payload['odometer_start'] as num?)?.toInt() ??
        (payload['odometer'] as num?)?.toInt() ??
        inspection?.odometer;
    final fuelLevel = (payload['fuel_level'] as num?)?.toInt() ?? inspection?.fuelLevel;

    if (rentalId == null || odometerStart == null || fuelLevel == null) {
      return false;
    }

    final defects = _defectsFromPayload(payload, fallback: inspection?.bodyDefects);

    final result = await _supabase.checkoutRentalRpc(
      rentalId: rentalId,
      odometerStart: odometerStart,
      fuelLevel: fuelLevel,
      defects: defects,
      notes: payload['notes']?.toString() ?? inspection?.notes,
      depositReceived: (payload['deposit_received'] as num?)?.toDouble(),
    );
    _reconcileServerResult(result);
    return true;
  }

  Future<bool> _executeCheckIn(Map<String, dynamic> payload) async {
    final inspection = payload['inspection'] != null
        ? Inspection.fromJson(Map<String, dynamic>.from(payload['inspection']))
        : null;
    final rental = payload['rental'] != null
        ? Rental.fromJson(Map<String, dynamic>.from(payload['rental']))
        : null;

    final rentalId = payload['rental_id']?.toString() ?? rental?.id;
    final odometerEnd = (payload['odometer_end'] as num?)?.toInt() ??
        (payload['odometer'] as num?)?.toInt() ??
        inspection?.odometer;
    final fuelLevelEnd = (payload['fuel_level_end'] as num?)?.toInt() ?? inspection?.fuelLevel;

    if (rentalId == null || odometerEnd == null || fuelLevelEnd == null) {
      return false;
    }

    final actualEndTime = DateTime.tryParse(payload['actual_end_time']?.toString() ?? '') ??
        inspection?.createdAt ??
        DateTime.now();
    final defects = _defectsFromPayload(payload, fallback: inspection?.bodyDefects);
    final damageFee = (payload['damage_fee'] as num?)?.toDouble() ?? rental?.damageFee ?? 0;
    final fuelCostPerBar =
        (payload['fuel_cost_per_bar'] as num?)?.toDouble() ?? RentalPricing.defaultFuelCostPerBar;
    final needsMaintenance = payload['vehicle_needs_maintenance'] as bool? ??
        payload['vehicle_status']?.toString() == 'PERAWATAN';

    final result = await _supabase.checkinRentalRpc(
      rentalId: rentalId,
      odometerEnd: odometerEnd,
      fuelLevelEnd: fuelLevelEnd,
      actualEndTime: actualEndTime,
      defects: defects,
      damageFee: damageFee,
      fuelCostPerBar: fuelCostPerBar,
      notes: payload['notes']?.toString() ?? inspection?.notes,
      vehicleNeedsMaintenance: needsMaintenance,
    );
    _reconcileServerResult(result);
    return true;
  }

  /// Applies the server-authoritative rental/inspection values returned by the
  /// RPCs onto the optimistic local snapshot. Until this runs, local rows are
  /// estimates; afterwards they match PostgreSQL exactly.
  void _reconcileServerResult(Map<String, dynamic> result) {
    final rentalJson = result['rental'];
    if (rentalJson is Map) {
      try {
        final serverRental =
            Rental.fromJson(Map<String, dynamic>.from(rentalJson));
        final index = _rentals.indexWhere((r) => r.id == serverRental.id);
        if (index >= 0) {
          serverRental.vehicle = _vehicles
                  .where((v) => v.id == serverRental.vehicleId)
                  .firstOrNull ??
              _rentals[index].vehicle;
          serverRental.customer = _customers
                  .where((c) => c.id == serverRental.customerId)
                  .firstOrNull ??
              _rentals[index].customer;
          _rentals[index] = serverRental;
        }
      } catch (e) {
        debugPrint('Reconcile rental failed: $e');
      }
    }

    final inspectionJson = result['inspection'];
    if (inspectionJson is Map) {
      try {
        final serverInspection =
            Inspection.fromJson(Map<String, dynamic>.from(inspectionJson));
        _inspections.removeWhere((i) =>
            i.rentalId == serverInspection.rentalId &&
            i.type == serverInspection.type);
        _inspections.add(serverInspection);
      } catch (e) {
        debugPrint('Reconcile inspection failed: $e');
      }
    }
  }

  List<BodyDefectPoint> _defectsFromPayload(
    Map<String, dynamic> payload, {
    List<BodyDefectPoint>? fallback,
  }) {
    final raw = payload['body_defects'];
    if (raw is List) {
      return raw
          .map((d) => BodyDefectPoint.fromJson(Map<String, dynamic>.from(d)))
          .toList();
    }
    return fallback ?? const <BodyDefectPoint>[];
  }

  // Live Two-Way Sync with Supabase Database (Push pending queue -> Pull remote -> Cache)
  Future<void> syncWithSupabase() async {
    if (_isOfflineModeForced) {
      _isOnline = false;
      await _persistSnapshotToCache();
      notifyListeners();
      return;
    }

    // Trust the live connectivity probe over the (possibly stale) Supabase
    // client connection flag so a just-restored network actually flushes the
    // offline queue instead of bailing out early.
    final reachable = await _connectivity.checkOnline();
    _isOnline = reachable;
    notifyListeners();

    if (!reachable) {
      _isOnline = false;
      await _persistSnapshotToCache();
      notifyListeners();
      return;
    }

    _isSyncing = true;
    _syncError = null;
    notifyListeners();

    try {
      // 1. Flush any offline operations queued in garage/parking dead zones first
      if (_syncEngine.isNotEmpty) {
        await flushPendingSyncQueue();
      }

      if (_syncEngine.isNotEmpty || !isOnline) {
        _syncError = 'Sebagian data masih tertunda di antrean lokal ($pendingSyncCount item).';
        return;
      }

      // Fetch live data from Supabase tables (no automatic mock SeedData upload).
      // Each fetch returns null on failure; a failed read must never be treated
      // as "the account has no data", or one hiccup wipes the local workspace.
      final (
        remoteVehicles,
        remoteCustomers,
        remoteRules,
        remoteRentals,
        remoteInspections,
      ) = await (
        _supabase.fetchVehicles(),
        _supabase.fetchCustomers(),
        _supabase.fetchMaintenanceRules(),
        _supabase.fetchRentals(),
        _supabase.fetchInspections(),
      ).wait;

      // Do not overwrite locally queued edits if new mutations occurred mid-fetch
      if (_syncEngine.isNotEmpty) {
        _syncError = 'Sebagian data masih tertunda di antrean lokal ($pendingSyncCount item).';
        return;
      }

      final failedSections = <String>[];
      if (remoteVehicles == null) failedSections.add('armada');
      if (remoteCustomers == null) failedSections.add('pelanggan');
      if (remoteRules == null) failedSections.add('aturan servis');
      if (remoteRentals == null) failedSections.add('transaksi sewa');
      if (remoteInspections == null) failedSections.add('inspeksi');

      if (remoteVehicles != null && (_isGoogleAuthenticated || remoteVehicles.isNotEmpty)) {
        _vehicles = remoteVehicles;
      }
      if (remoteCustomers != null && (_isGoogleAuthenticated || remoteCustomers.isNotEmpty)) {
        // Every account owns its own customer records. The local UI persona is
        // only a view mode, so it must never hide/clear the owner's data.
        _customers = remoteCustomers;
      }
      if (remoteRules != null && (_isGoogleAuthenticated || remoteRules.isNotEmpty)) {
        _maintenanceRules = remoteRules;
      }
      if (remoteRentals != null && (_isGoogleAuthenticated || remoteRentals.isNotEmpty)) {
        _rentals = remoteRentals;
        for (final r in _rentals) {
          r.vehicle ??= _vehicles.where((v) => v.id == r.vehicleId).firstOrNull;
          r.customer ??= _customers.where((c) => c.id == r.customerId).firstOrNull;
        }
      }
      if (remoteInspections != null && (_isGoogleAuthenticated || remoteInspections.isNotEmpty)) {
        _inspections.clear();
        _inspections.addAll(remoteInspections);
      }

      // Owners who created units before scheduled maintenance existed have
      // vehicles but no rules. Backfill them once the server data is trusted.
      // Demo/local accounts keep their curated seed and never queue this.
      if (_isGoogleAuthenticated && remoteVehicles != null && remoteRules != null) {
        ensureMaintenanceSchedules();
      }

      if (_vehicles.isNotEmpty) {
        _selectedVehicle = _vehicles.firstWhere(
          (v) => v.id == _selectedVehicle?.id,
          orElse: () => _vehicles.first,
        );
      } else {
        _selectedVehicle = null;
      }

      evaluateAllMaintenance();
      _scheduleMlTraining();
      if (failedSections.isEmpty) {
        _lastSyncTime = DateTime.now();
      } else {
        // Keep the last-known-good data and tell the user what did not refresh.
        _syncError = 'Gagal mengambil data ${failedSections.join(', ')}. Data lokal dipertahankan.';
      }
      await _persistSnapshotToCache();
    } catch (e) {
      _syncError = e.toString();
      debugPrint('Supabase synchronization error: $e');
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  // Anti Double-Booking Availability Checker
  bool isVehicleAvailable({
    required String vehicleId,
    required DateTime start,
    required DateTime end,
    String? excludeRentalId,
  }) {
    final vehicle = _vehicles.where((v) => v.id == vehicleId).firstOrNull;
    if (vehicle == null) return false;
    if (vehicle.status == VehicleStatus.tidakAktif || vehicle.status == VehicleStatus.perawatan) {
      return false;
    }

    for (final r in _rentals) {
      if (r.vehicleId != vehicleId) continue;
      if (r.rentalStatus != 'BOOKED' && r.rentalStatus != 'ACTIVE') continue;
      if (excludeRentalId != null && r.id == excludeRentalId) continue;

      // Overlap condition: start < r.plannedEndTime && end > r.startTime
      if (start.isBefore(r.plannedEndTime) && end.isAfter(r.startTime)) {
        return false;
      }
    }
    return true;
  }

  // AI-Powered Car Recommendation
  /// Meminta rekomendasi kendaraan ideal via Supabase Edge Function AI
  /// (Gemini). [candidates] wajib berupa unit tersedia yang akan divalidasi
  /// server-side; respons AI yang menyarankan kendaraan tidak ada di daftar ini
  /// akan ditolak.
  Future<CarRecommendation> recommendCar({
    required String useCase,
    required DateTime startTime,
    required DateTime plannedEndTime,
    required List<Vehicle> candidates,
    double? budgetPerDay,
    int passengers = 5,
    Map<String, dynamic> customerProfile = const {},
  }) {
    return _carRecommendationService.recommendCar(
      useCase: useCase,
      startTime: startTime,
      plannedEndTime: plannedEndTime,
      candidates: candidates,
      budgetPerDay: budgetPerDay,
      passengers: passengers,
      customerProfile: customerProfile,
    );
  }

  // Create Rental / Booking
  String? createBooking({
    required String customerId,
    required String vehicleId,
    required DateTime startTime,
    required DateTime plannedEndTime,
    required double dailyRate,
    double downPayment = 0,
    double depositAmount = 0,
    String? notes,
  }) {
    // 1. Resolve the parties, then apply the shared business rules.
    final customerMaybe = _customers.where((c) => c.id == customerId).firstOrNull;
    final vehicleMaybe = _vehicles.where((v) => v.id == vehicleId).firstOrNull;
    final available = isVehicleAvailable(
      vehicleId: vehicleId,
      start: startTime,
      end: plannedEndTime,
    );

    final validation = RentalService.validateBooking(
      customer: customerMaybe,
      vehicle: vehicleMaybe,
      isVehicleAvailable: available,
    );
    if (!validation.isOk) {
      return validation.error;
    }

    final customer = customerMaybe!;
    final vehicle = vehicleMaybe!;
    final durationDays = RentalPricing.durationDays(startTime, plannedEndTime);
    final baseAmount = durationDays * dailyRate;

    final dateStr = startTime.toIso8601String().substring(0, 10).replaceAll('-', '');
    final suffix = (1000 + _rentals.length * 7).toString();
    final transactionCode = 'RNT-$dateStr-$suffix';
    final newId = const Uuid().v4();

    final newRental = Rental(
      id: newId,
      transactionCode: transactionCode,
      vehicleId: vehicleId,
      customerId: customerId,
      startTime: startTime,
      plannedEndTime: plannedEndTime,
      dailyRate: dailyRate,
      durationDays: durationDays,
      baseAmount: baseAmount,
      totalAmount: baseAmount,
      downPayment: downPayment,
      depositAmount: depositAmount,
      paymentMethod: 'TRANSFER',
      paymentStatus: downPayment > 0 ? 'DOWN_PAYMENT' : 'PENDING',
      rentalStatus: 'BOOKED',
      notes: notes,
      vehicle: vehicle,
      customer: customer,
    );

    _rentals.insert(0, newRental);

    // If starting within 24 hours, update vehicle to BOOKING
    if (startTime.difference(DateTime.now()).inHours <= 24 && vehicle.status == VehicleStatus.tersedia) {
      vehicle.status = VehicleStatus.booking;
    }

    notifyListeners();

    // Persist locally first & queue the authoritative RPC (offline-first).
    // The server ignores client pricing and recomputes everything.
    unawaited(_enqueueAndAttemptSync(
      SyncOperation(
        id: const Uuid().v4(),
        type: SyncOperationType.createBooking,
        payload: {
          'client_request_id': newId,
          'rental_id': newId,
          'customer_id': customerId,
          'vehicle_id': vehicleId,
          'start_time': startTime.toIso8601String(),
          'planned_end_time': plannedEndTime.toIso8601String(),
          'down_payment': downPayment,
          'deposit_amount': depositAmount,
          'notes': notes,
        },
        createdAt: DateTime.now(),
      ),
    ));

    return null; // Success
  }

  // Check-Out Handover
  String? processCheckOut({
    required String rentalId,
    required int odometerStart,
    required int fuelLevel,
    required List<BodyDefectPoint> defects,
    String? notes,
    double? depositReceived,
  }) {
    final rentalMaybe = _rentals.where((r) => r.id == rentalId).firstOrNull;
    final vehicleMaybe = rentalMaybe == null
        ? null
        : _vehicles.where((v) => v.id == rentalMaybe.vehicleId).firstOrNull;

    final validation = RentalService.validateCheckout(
      rental: rentalMaybe,
      vehicle: vehicleMaybe,
      fuelLevel: fuelLevel,
      odometerStart: odometerStart,
    );
    if (!validation.isOk) {
      return validation.error;
    }

    final rental = rentalMaybe!;
    final vehicle = vehicleMaybe!;

    // Record Inspection
    final inspectionId = const Uuid().v4();
    final inspection = Inspection(
      id: inspectionId,
      rentalId: rentalId,
      vehicleId: vehicle.id,
      type: 'CHECK_OUT',
      odometer: odometerStart,
      fuelLevel: fuelLevel,
      bodyDefects: defects,
      notes: notes ?? 'Inspeksi serah terima check-out',
      createdAt: DateTime.now(),
    );
    _inspections.add(inspection);

    // Update Vehicle
    vehicle.status = VehicleStatus.disewa;
    vehicle.odometerCurrent = odometerStart;

    // Update Rental
    rental.rentalStatus = 'ACTIVE';

    // A higher handover odometer can already cross a service threshold, so
    // refresh health before the next screen reads it.
    evaluateAllMaintenance();

    notifyListeners();

    // Persist locally first & queue the authoritative check-out RPC.
    unawaited(_enqueueAndAttemptSync(
      SyncOperation(
        id: const Uuid().v4(),
        type: SyncOperationType.checkOut,
        payload: {
          'rental_id': rentalId,
          'odometer_start': odometerStart,
          'fuel_level': fuelLevel,
          'body_defects': defects.map((d) => d.toJson()).toList(),
          'notes': notes,
          'deposit_received': depositReceived,
        },
        createdAt: DateTime.now(),
      ),
    ));

    return null; // Success
  }

  // Check-In Return
  Map<String, dynamic>? processCheckIn({
    required String rentalId,
    required int odometerEnd,
    required int fuelLevelEnd,
    required DateTime actualEndTime,
    required List<BodyDefectPoint> defectsEnd,
    double damageFee = 0,
    double fuelCostPerBar = 35000,
    String? notes,
    bool vehicleNeedsMaintenance = false,
  }) {
    final rentalMaybe = _rentals.where((r) => r.id == rentalId).firstOrNull;
    final vehicleMaybe = rentalMaybe == null
        ? null
        : _vehicles.where((v) => v.id == rentalMaybe.vehicleId).firstOrNull;

    Inspection? checkoutInsp;
    if (rentalMaybe != null && vehicleMaybe != null) {
      // Latest check-out inspection, with a legacy fallback for old rentals.
      checkoutInsp = _inspections.lastWhere(
        (i) => i.rentalId == rentalId && i.type == 'CHECK_OUT',
        orElse: () => Inspection(
          id: '',
          rentalId: rentalId,
          vehicleId: vehicleMaybe.id,
          type: 'CHECK_OUT',
          odometer: vehicleMaybe.odometerCurrent,
          fuelLevel: 8,
          bodyDefects: [],
          createdAt: rentalMaybe.startTime,
        ),
      );
    }

    final validation = RentalService.validateCheckin(
      rental: rentalMaybe,
      vehicle: vehicleMaybe,
      fuelLevelEnd: fuelLevelEnd,
      odometerEnd: odometerEnd,
      checkoutOdometer: checkoutInsp?.odometer ?? vehicleMaybe?.odometerCurrent ?? 0,
    );
    if (!validation.isOk) {
      return {'error': validation.error};
    }

    final rental = rentalMaybe!;
    final vehicle = vehicleMaybe!;
    final checkout = checkoutInsp!;

    final settlement = RentalPricing.settle(
      startTime: rental.startTime,
      plannedEndTime: rental.plannedEndTime,
      actualEndTime: actualEndTime,
      dailyRate: rental.dailyRate,
      baseAmount: rental.baseAmount,
      downPayment: rental.downPayment,
      depositAmount: rental.depositAmount,
      startFuelLevel: checkout.fuelLevel,
      endFuelLevel: fuelLevelEnd,
      damageFee: damageFee,
      fuelCostPerBar: fuelCostPerBar,
      vehicleNeedsMaintenance: vehicleNeedsMaintenance,
    );

    // Save Return Inspection
    final inspectionId = const Uuid().v4();
    final inspection = Inspection(
      id: inspectionId,
      rentalId: rentalId,
      vehicleId: vehicle.id,
      type: 'CHECK_IN',
      odometer: odometerEnd,
      fuelLevel: fuelLevelEnd,
      bodyDefects: defectsEnd,
      notes: notes ?? 'Inspeksi pengembalian check-in',
      createdAt: actualEndTime,
    );
    _inspections.add(inspection);

    // Update Rental (local estimate; the server RPC overwrites this on sync)
    rental.actualEndTime = actualEndTime;
    rental.overtimeHours = settlement.overtimeHours;
    rental.overtimeFee = settlement.overtimeFee;
    rental.fuelFee = settlement.fuelFee;
    rental.damageFee = settlement.damageFee;
    rental.totalAmount = settlement.totalAmount;
    rental.refundDeposit = settlement.refundDeposit;
    rental.rentalStatus = 'COMPLETED';
    rental.paymentStatus = settlement.netDue == 0 ? 'PAID' : 'SETTLEMENT_REQUIRED';

    // Update Vehicle
    vehicle.odometerCurrent = odometerEnd;
    vehicle.status = settlement.needsMaintenance ? VehicleStatus.perawatan : VehicleStatus.tersedia;

    evaluateAllMaintenance();
    notifyListeners();

    // Persist locally first & queue the authoritative check-in RPC.
    unawaited(_enqueueAndAttemptSync(
      SyncOperation(
        id: const Uuid().v4(),
        type: SyncOperationType.checkIn,
        payload: {
          'rental_id': rentalId,
          'odometer_end': odometerEnd,
          'fuel_level_end': fuelLevelEnd,
          'actual_end_time': actualEndTime.toIso8601String(),
          'body_defects': defectsEnd.map((d) => d.toJson()).toList(),
          'damage_fee': damageFee,
          'fuel_cost_per_bar': fuelCostPerBar,
          'notes': notes,
          'vehicle_needs_maintenance': settlement.needsMaintenance,
        },
        createdAt: DateTime.now(),
      ),
    ));

    return {
      'success': true,
      'baseAmount': settlement.baseAmount,
      'overtimeHours': settlement.overtimeHours,
      'overtimeFee': settlement.overtimeFee,
      'fuelDiff': settlement.fuelShortfallBars,
      'fuelFee': settlement.fuelFee,
      'damageFee': settlement.damageFee,
      'totalAmount': settlement.totalAmount,
      'downPayment': settlement.downPayment,
      'depositAmount': settlement.depositAmount,
      'refundDeposit': settlement.refundDeposit,
      'netDue': settlement.netDue,
      'newStatus': vehicle.status.label,
    };
  }

  // Maintenance Health Map
  final Map<String, VehicleHealth> _healthCache = {};

  VehicleHealth getHealthForVehicle(String vehicleId) {
    if (_healthCache.containsKey(vehicleId)) {
      return _healthCache[vehicleId]!;
    }
    return VehicleHealth(
      vehicleId: vehicleId,
      overallHealth: HealthLevel.hijau,
      alerts: [],
    );
  }

  /// Creates a default schedule for every vehicle that currently has none.
  ///
  /// Only vehicles with zero rules are touched, so deleting an optional item
  /// (for example Timing Belt on a chain-driven engine) is never undone. Rule
  /// ids are deterministic, which makes repeated runs idempotent.
  void ensureMaintenanceSchedules({bool queueSync = true}) {
    final generated = <MaintenanceRule>[];
    for (final vehicle in _vehicles) {
      final hasRules = _maintenanceRules.any((rule) => rule.vehicleId == vehicle.id);
      if (hasRules) continue;
      generated.addAll(MaintenanceSchedule.buildRules(vehicle));
    }
    if (generated.isEmpty) return;

    _maintenanceRules.addAll(generated);
    if (queueSync) {
      _queueMaintenanceRules(generated);
    }
  }

  /// Adds a manually configured service item for one vehicle.
  ///
  /// Returns a user-facing error message when the input is invalid or the item
  /// already exists, so the editor can reject it before queueing a sync.
  String? addMaintenanceRule({
    required String vehicleId,
    required String serviceType,
    int? intervalKm,
    int? intervalDays,
    int? lastServiceKm,
    DateTime? lastServiceDate,
  }) {
    final vehicle = _vehicles.where((v) => v.id == vehicleId).firstOrNull;
    if (vehicle == null) return 'Kendaraan tidak ditemukan.';

    final name = serviceType.trim();
    if (name.isEmpty) return 'Nama item servis wajib diisi.';
    if ((intervalKm == null || intervalKm <= 0) && (intervalDays == null || intervalDays <= 0)) {
      return 'Isi minimal satu interval: kilometer atau hari.';
    }
    if (_maintenanceRules.any(
      (rule) => rule.vehicleId == vehicleId && rule.serviceType.toLowerCase() == name.toLowerCase(),
    )) {
      return 'Item servis "$name" sudah ada untuk unit ini.';
    }

    final rule = MaintenanceRule(
      id: const Uuid().v4(),
      vehicleId: vehicleId,
      serviceType: name,
      intervalKm: intervalKm != null && intervalKm > 0 ? intervalKm : null,
      intervalDays: intervalDays != null && intervalDays > 0 ? intervalDays : null,
      lastServiceKm: lastServiceKm ?? vehicle.odometerCurrent,
      lastServiceDate: lastServiceDate ?? DateTime.now(),
    );
    _maintenanceRules.add(rule);
    evaluateAllMaintenance();
    _queueMaintenanceRules([rule]);
    return null;
  }

  /// Replaces an existing service item (or inserts it if it was deleted).
  String? saveMaintenanceRule(MaintenanceRule rule) {
    final name = rule.serviceType.trim();
    if (name.isEmpty) return 'Nama item servis wajib diisi.';
    if ((rule.intervalKm == null || rule.intervalKm! <= 0) &&
        (rule.intervalDays == null || rule.intervalDays! <= 0)) {
      return 'Isi minimal satu interval: kilometer atau hari.';
    }
    final duplicate = _maintenanceRules.any(
      (existing) =>
          existing.id != rule.id &&
          existing.vehicleId == rule.vehicleId &&
          existing.serviceType.toLowerCase() == name.toLowerCase(),
    );
    if (duplicate) return 'Item servis "$name" sudah ada untuk unit ini.';

    final normalized = MaintenanceRule(
      id: rule.id,
      vehicleId: rule.vehicleId,
      serviceType: name,
      intervalKm: rule.intervalKm,
      intervalDays: rule.intervalDays,
      lastServiceKm: rule.lastServiceKm,
      lastServiceDate: rule.lastServiceDate,
    );
    final index = _maintenanceRules.indexWhere((existing) => existing.id == rule.id);
    if (index >= 0) {
      _maintenanceRules[index] = normalized;
    } else {
      _maintenanceRules.add(normalized);
    }
    evaluateAllMaintenance();
    _queueMaintenanceRules([normalized]);
    return null;
  }

  /// Removes one service item from a vehicle.
  void deleteMaintenanceRule(String ruleId) {
    final removed = _maintenanceRules.where((rule) => rule.id == ruleId).firstOrNull;
    if (removed == null) return;

    _maintenanceRules.removeWhere((rule) => rule.id == ruleId);
    evaluateAllMaintenance();

    unawaited(_enqueueAndAttemptSync(
      SyncOperation(
        id: const Uuid().v4(),
        type: SyncOperationType.deleteMaintenanceRule,
        payload: {
          'rule_ids': [ruleId],
        },
        createdAt: DateTime.now(),
      ),
    ));
  }

  void _queueMaintenanceRules(List<MaintenanceRule> rules) {
    if (rules.isEmpty) return;
    unawaited(_enqueueAndAttemptSync(
      SyncOperation(
        id: const Uuid().v4(),
        type: SyncOperationType.upsertMaintenanceRule,
        payload: {
          'rules': rules.map((rule) => rule.toJson()).toList(),
        },
        createdAt: DateTime.now(),
      ),
    ));
  }

  void evaluateAllMaintenance() {
    _healthCache.clear();
    final now = DateTime.now();

    for (final v in _vehicles) {
      final rules = _maintenanceRules.where((r) => r.vehicleId == v.id).toList();
      HealthLevel overall = HealthLevel.hijau;
      final List<MaintenanceAlert> alerts = [];

      for (final r in rules) {
        int? kmRemaining;
        int? daysRemaining;

        if (r.intervalKm != null) {
          final nextDue = r.lastServiceKm + r.intervalKm!;
          kmRemaining = nextDue - v.odometerCurrent;
        }

        if (r.intervalDays != null) {
          final nextDueDate = r.lastServiceDate.add(Duration(days: r.intervalDays!));
          daysRemaining = nextDueDate.difference(now).inDays;
        }

        final isKmRed = kmRemaining != null && kmRemaining <= 0;
        final isDaysRed = daysRemaining != null && daysRemaining <= 0;

        final isKmYellow = kmRemaining != null && kmRemaining <= 500;
        final isDaysYellow = daysRemaining != null && daysRemaining <= 7;

        if (isKmRed || isDaysRed) {
          overall = HealthLevel.merah;
          alerts.add(MaintenanceAlert(
            serviceType: r.serviceType,
            level: HealthLevel.merah,
            kmRemaining: kmRemaining,
            daysRemaining: daysRemaining,
          ));
        } else if (isKmYellow || isDaysYellow) {
          if (overall != HealthLevel.merah) {
            overall = HealthLevel.kuning;
          }
          alerts.add(MaintenanceAlert(
            serviceType: r.serviceType,
            level: HealthLevel.kuning,
            kmRemaining: kmRemaining,
            daysRemaining: daysRemaining,
          ));
        }
      }

      // Auto lock unit if RED and currently TERSEDIA
      if (overall == HealthLevel.merah && v.status == VehicleStatus.tersedia) {
        v.status = VehicleStatus.perawatan;
        // Persist the lock, otherwise the next Supabase sync would replace the
        // local status with the server's stale TERSEDIA row and unlock the car.
        // Demo/local accounts have no owner row to update.
        if (_isGoogleAuthenticated) {
          unawaited(_enqueueAndAttemptSync(
            SyncOperation(
              id: const Uuid().v4(),
              type: SyncOperationType.upsertVehicle,
              payload: {'vehicle': v.toJson()},
              createdAt: DateTime.now(),
            ),
          ));
        }
      }

      _healthCache[v.id] = VehicleHealth(
        vehicleId: v.id,
        overallHealth: overall,
        alerts: alerts,
      );
    }
    notifyListeners();
  }

  // Complete Maintenance and Auto-Restore to TERSEDIA
  void completeMaintenance({
    required String vehicleId,
    required List<String> serviceTypes,
    required int completedOdometer,
    required String workshopName,
    required double cost,
  }) {
    final vehicle = _vehicles.where((v) => v.id == vehicleId).firstOrNull;
    if (vehicle == null) return;

    // Legacy vehicles may not have a schedule yet; give them one before the
    // service is recorded so the countdown restarts instead of staying empty.
    // Only real accounts queue the generated rules; demo rules stay local.
    ensureMaintenanceSchedules(queueSync: _isGoogleAuthenticated);

    var selected = serviceTypes
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet();
    if (selected.isEmpty) {
      selected = _maintenanceRules
          .where((rule) => rule.vehicleId == vehicleId)
          .map((rule) => rule.serviceType)
          .toSet();
    }
    if (selected.isEmpty) return;

    vehicle.odometerCurrent = completedOdometer;
    vehicle.status = VehicleStatus.tersedia;

    final completedDate = DateTime.now();
    final updatedRules = <MaintenanceRule>[];
    for (var index = 0; index < _maintenanceRules.length; index++) {
      final rule = _maintenanceRules[index];
      if (rule.vehicleId != vehicleId || !selected.contains(rule.serviceType)) continue;
      final updated = MaintenanceRule(
        id: rule.id,
        vehicleId: vehicleId,
        serviceType: rule.serviceType,
        intervalKm: rule.intervalKm,
        intervalDays: rule.intervalDays,
        lastServiceKm: completedOdometer,
        lastServiceDate: completedDate,
      );
      _maintenanceRules[index] = updated;
      updatedRules.add(updated);
    }

    evaluateAllMaintenance();
    notifyListeners();

    // Persist locally first & queue for sync (offline-first mechanic workshop update)
    unawaited(_enqueueAndAttemptSync(
      SyncOperation(
        id: const Uuid().v4(),
        type: SyncOperationType.completeMaintenance,
        payload: {
          'log_id': const Uuid().v4(),
          'vehicle_id': vehicleId,
          'rule_id': updatedRules.isNotEmpty ? updatedRules.first.id : null,
          'service_types': selected.toList(),
          // Kept for older queued operations / log display compatibility.
          'service_type': selected.join(', '),
          if (updatedRules.isNotEmpty) 'rules': updatedRules.map((rule) => rule.toJson()).toList(),
          'workshop_name': workshopName,
          'odometer': completedOdometer,
          'cost': cost,
          'completed_date': completedDate.toIso8601String(),
        },
        createdAt: completedDate,
      ),
    ));
  }

  /// Adds a fleet unit locally and queues it for sync.
  ///
  /// Returns a user-facing error message when the unit cannot be added (empty
  /// identity fields or a duplicate plate/VIN inside the local fleet), so the
  /// form can reject it before a doomed operation reaches the queue.
  String? addVehicle(Vehicle v) {
    final plate = v.plateNumber.trim().toUpperCase();
    final vin = v.vin.trim().toUpperCase();

    if (plate.isEmpty) return 'Nomor polisi wajib diisi.';
    if (vin.isEmpty) return 'VIN / nomor rangka wajib diisi.';
    if (_vehicles.any((existing) => existing.plateNumber.trim().toUpperCase() == plate)) {
      return 'Nomor polisi $plate sudah terdaftar di armada.';
    }
    if (_vehicles.any((existing) => existing.vin.trim().toUpperCase() == vin)) {
      return 'VIN $vin sudah dipakai unit lain di armada.';
    }

    _vehicles.add(v);

    // Give every new unit a real service schedule immediately. The vehicle and
    // its default schedule are queued as separate operations so a rejected
    // schedule cannot dead-letter the unit itself.
    final defaultRules = MaintenanceSchedule.buildRules(v);
    _maintenanceRules.addAll(defaultRules);

    evaluateAllMaintenance();
    notifyListeners();

    unawaited(_enqueueAndAttemptSync(
      SyncOperation(
        id: const Uuid().v4(),
        type: SyncOperationType.upsertVehicle,
        payload: {'vehicle': v.toJson()},
        createdAt: DateTime.now(),
      ),
    ));
    _queueMaintenanceRules(defaultRules);
    return null;
  }

  // Add new customer (with default 365-day PDP retention expiry)
  void addCustomer(Customer c) {
    final protectedCustomer = Customer(
      id: c.id,
      nik: c.nik,
      fullName: c.fullName,
      simNumber: c.simNumber,
      phoneNumber: c.phoneNumber,
      email: c.email,
      address: c.address,
      ktpPhotoUrl: c.ktpPhotoUrl,
      isBlacklisted: c.isBlacklisted,
      blacklistReason: c.blacklistReason,
      piiConsentAt: c.piiConsentAt ?? DateTime.now(),
      retentionExpiresAt: c.retentionExpiresAt ?? PrivacySecurityService.computeRetentionExpiry(),
      isPiiAnonymized: c.isPiiAnonymized,
    );
    _customers.add(protectedCustomer);
    notifyListeners();

    unawaited(_enqueueAndAttemptSync(
      SyncOperation(
        id: const Uuid().v4(),
        type: SyncOperationType.upsertCustomer,
        payload: {'customer': protectedCustomer.toJson()},
        createdAt: DateTime.now(),
      ),
    ));
  }

  // Anonymize a customer's sensitive PII (NIK, SIM, Phone, Address, KTP URL)
  String? anonymizeCustomerPii(String customerId) {
    if (!canManageRetention) {
      return 'AKSES DITOLAK: Hanya Manajer/Owner yang berwenang menganonimkan PII pelanggan.';
    }
    final hasActiveRental = _rentals.any(
      (r) => r.customerId == customerId && (r.rentalStatus == 'BOOKED' || r.rentalStatus == 'ACTIVE'),
    );
    if (hasActiveRental) {
      return 'Pelanggan masih memiliki transaksi sewa aktif/booking.';
    }

    final idx = _customers.indexWhere((c) => c.id == customerId);
    if (idx == -1) return 'Pelanggan tidak ditemukan.';
    if (_customers[idx].isPiiAnonymized) return null;

    final anonymized = PrivacySecurityService.anonymizeCustomer(_customers[idx]);
    _customers[idx] = anonymized;
    for (final r in _rentals) {
      if (r.customerId == customerId) {
        r.customer = anonymized;
      }
    }
    notifyListeners();

    unawaited(_enqueueAndAttemptSync(
      SyncOperation(
        id: const Uuid().v4(),
        type: SyncOperationType.anonymizeCustomerPii,
        payload: {'customer_id': customerId},
        createdAt: DateTime.now(),
      ),
    ));
    return null;
  }

  // Purge all customers whose 365-day PII retention period has expired
  int purgeExpiredCustomerPii() {
    if (!canManageRetention) return 0;
    int purged = 0;
    for (final customer in List<Customer>.from(_customers)) {
      if (PrivacySecurityService.isRetentionExpired(customer)) {
        final err = anonymizeCustomerPii(customer.id);
        if (err == null) purged++;
      }
    }
    return purged;
  }
}
