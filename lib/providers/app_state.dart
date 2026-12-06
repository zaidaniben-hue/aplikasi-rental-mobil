import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import '../models/models.dart';
import '../services/connectivity_service.dart';
import '../services/local_cache_service.dart';
import '../services/mock_data.dart';
import '../services/privacy_security_service.dart';
import '../services/supabase_service.dart';
import '../services/machine_learning/ml_service.dart';

class AppState extends ChangeNotifier {
  final LocalCacheService _localCache;
  final ConnectivityService _connectivity;
  final SupabaseService _supabase;
  final bool _enableAutoMonitor;

  AppState({
    LocalCacheService? localCacheService,
    ConnectivityService? connectivityService,
    SupabaseService? supabaseService,
    bool enableAutoMonitor = true,
  })  : _localCache = localCacheService ?? LocalCacheService(),
        _connectivity = connectivityService ?? ConnectivityService(),
        _supabase = supabaseService ?? SupabaseService(),
        _enableAutoMonitor = enableAutoMonitor;

  @override
  void dispose() {
    _connectivity.stopMonitoring();
    super.dispose();
  }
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
  String _currentUsername = 'Kasir Utama';

  bool get isAuthenticated => _isAuthenticated;
  String get currentUsername => _currentUser?.fullName ?? _currentUsername;

  bool login({
    required String usernameOrEmail,
    required String password,
    required UserRole role,
  }) {
    final query = usernameOrEmail.trim().toLowerCase();
    if (query.isEmpty || password.trim().isEmpty) {
      return false;
    }

    // Cari user yang cocok berdasarkan email atau username
    final matchIndex = _users.indexWhere(
      (u) => u.email.toLowerCase() == query || u.username.toLowerCase() == query,
    );

    if (matchIndex != -1) {
      _currentUser = _users[matchIndex];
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
        id: const Uuid().v4(),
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
    notifyListeners();
    return true;
  }

  void logout() {
    _isAuthenticated = false;
    _currentTabIndex = 0;
    notifyListeners();
  }

  // Active User Role
  UserRole _currentRole = UserRole.frontDesk;
  UserRole get currentRole => _currentUser?.role ?? _currentRole;

  void switchUser(AppUser user) {
    _currentUser = user;
    _currentRole = user.role;
    _currentUsername = user.fullName;
    _currentTabIndex = 0;
    notifyListeners();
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

  final List<SyncOperation> _pendingSyncQueue = [];
  List<SyncOperation> get pendingSyncQueue => List.unmodifiable(_pendingSyncQueue);
  int get pendingSyncCount => _pendingSyncQueue.length;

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

  void reTrainMlModels() {
    _mlService.initAndTrainAllModels(vehicles: _vehicles, rentals: _rentals);
    notifyListeners();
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
    return _mlService.predictRentalLateProbability(
      durationDays: rental.durationDays.toDouble(),
      hasPastLate: hasPastLate,
      kmPerDay: 75.0,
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

  // Initialize Data (Offline-First: Immediate baseline -> Local Cache -> Auto-Sync)
  Future<void> loadInitialData() async {
    // 1. Instant local baseline render so UI never blocks
    _vehicles = SeedData.getVehicles();
    _customers = SeedData.getCustomers();
    _maintenanceRules = SeedData.getMaintenanceRules();
    _rentals = SeedData.getRentals(_vehicles, _customers);

    if (_rentals.isNotEmpty) {
      final activeRental = _rentals.first;
      _inspections.add(
        Inspection(
          id: 'e0000000-0000-4000-a000-000000000001',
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
    reTrainMlModels();
    notifyListeners();

    // 2. Restore persisted offline-first snapshot & pending sync queue if present
    await _restoreFromLocalCache();

    // 3. Start connectivity monitor for automatic sync when returning online
    if (_enableAutoMonitor) {
      _connectivity.startMonitoring(
        onStatusChanged: (online) {
          _isOnline = online;
          notifyListeners();
          if (online && !_isOfflineModeForced) {
            syncWithSupabase();
          }
        },
      );
    }

    // 4. Probe connectivity & sync with Supabase in background
    await checkConnectivityAndSync();
  }

  Future<void> _restoreFromLocalCache() async {
    final snapshot = await _localCache.loadSnapshot();
    final queue = await _localCache.loadQueue();

    _pendingSyncQueue
      ..clear()
      ..addAll(queue);

    if (snapshot != null && snapshot.vehicles.isNotEmpty) {
      _vehicles = snapshot.vehicles;
      if (snapshot.customers.isNotEmpty) _customers = snapshot.customers;
      if (snapshot.maintenanceRules.isNotEmpty) _maintenanceRules = snapshot.maintenanceRules;
      _rentals = snapshot.rentals;
      _inspections
        ..clear()
        ..addAll(snapshot.inspections);
      _lastCachedAt = snapshot.cachedAt;
      _lastSyncTime = snapshot.lastSyncedAt;
      _isLoadedFromCache = true;

      _selectedVehicle = _vehicles.firstWhere(
        (v) => v.id == _selectedVehicle?.id,
        orElse: () => _vehicles.first,
      );

      evaluateAllMaintenance();
      reTrainMlModels();
      notifyListeners();
    } else {
      await _persistSnapshotToCache();
    }
  }

  Future<void> _persistSnapshotToCache() async {
    _lastCachedAt = DateTime.now();
    await _localCache.saveSnapshot(
      vehicles: _vehicles,
      customers: _customers,
      maintenanceRules: _maintenanceRules,
      rentals: _rentals,
      inspections: _inspections,
      lastSyncedAt: _lastSyncTime,
    );
  }

  Future<void> _enqueueAndAttemptSync(SyncOperation operation) async {
    _pendingSyncQueue.add(operation);
    await _persistSnapshotToCache();
    await _localCache.saveQueue(_pendingSyncQueue);
    notifyListeners();

    if (isOnline && _supabase.isConnected) {
      await flushPendingSyncQueue();
    }
  }

  /// Flushes queued offline operations to Supabase in FIFO order.
  Future<int> flushPendingSyncQueue() async {
    if (_isOfflineModeForced || !_supabase.isConnected || _pendingSyncQueue.isEmpty) {
      return 0;
    }

    final reachable = await _connectivity.checkOnline();
    _isOnline = reachable;
    if (!reachable) {
      notifyListeners();
      return 0;
    }

    int flushed = 0;
    final remaining = <SyncOperation>[];
    bool stopOnFailure = false;

    for (final op in _pendingSyncQueue) {
      if (stopOnFailure) {
        remaining.add(op);
        continue;
      }

      final ok = await _executeSyncOperation(op);
      if (ok) {
        flushed++;
      } else {
        remaining.add(
          op.copyWith(
            retryCount: op.retryCount + 1,
            lastError: 'Koneksi tidak stabil saat mengirim ${op.type.label}',
          ),
        );
        stopOnFailure = true;
      }
    }

    _pendingSyncQueue
      ..clear()
      ..addAll(remaining);
    await _localCache.saveQueue(_pendingSyncQueue);
    if (flushed > 0 && _pendingSyncQueue.isEmpty) {
      _lastSyncTime = DateTime.now();
      await _persistSnapshotToCache();
    }
    notifyListeners();
    return flushed;
  }

  Future<bool> _executeSyncOperation(SyncOperation op) async {
    switch (op.type) {
      case SyncOperationType.createBooking:
        final rental = Rental.fromJson(Map<String, dynamic>.from(op.payload['rental']));
        final okRental = await _supabase.insertRental(rental);
        if (!okRental) return false;
        final vehicleStatusCode = op.payload['vehicle_status']?.toString();
        if (vehicleStatusCode != null) {
          final status = VehicleStatus.fromString(vehicleStatusCode);
          return _supabase.updateVehicleStatus(rental.vehicleId, status);
        }
        return true;

      case SyncOperationType.checkOut:
        final inspection = Inspection.fromJson(Map<String, dynamic>.from(op.payload['inspection']));
        final rental = Rental.fromJson(Map<String, dynamic>.from(op.payload['rental']));
        final odo = (op.payload['odometer'] as num?)?.toInt();
        final okInsp = await _supabase.insertInspection(inspection);
        if (!okInsp) return false;
        final okRental = await _supabase.updateRental(rental);
        if (!okRental) return false;
        return _supabase.updateVehicleStatus(rental.vehicleId, VehicleStatus.disewa, odometer: odo);

      case SyncOperationType.checkIn:
        final inspection = Inspection.fromJson(Map<String, dynamic>.from(op.payload['inspection']));
        final rental = Rental.fromJson(Map<String, dynamic>.from(op.payload['rental']));
        final status = VehicleStatus.fromString(op.payload['vehicle_status']?.toString() ?? 'TERSEDIA');
        final odo = (op.payload['odometer'] as num?)?.toInt();
        final okInsp = await _supabase.insertInspection(inspection);
        if (!okInsp) return false;
        final okRental = await _supabase.updateRental(rental);
        if (!okRental) return false;
        return _supabase.updateVehicleStatus(rental.vehicleId, status, odometer: odo);

      case SyncOperationType.completeMaintenance:
        final vehicleId = op.payload['vehicle_id'].toString();
        final serviceType = op.payload['service_type'].toString();
        final odometer = (op.payload['odometer'] as num).toInt();
        final workshopName = op.payload['workshop_name'].toString();
        final cost = (op.payload['cost'] as num).toDouble();
        final ruleId = op.payload['rule_id']?.toString();
        final logId = op.payload['log_id'].toString();
        final completedDate = DateTime.tryParse(op.payload['completed_date']?.toString() ?? '') ?? DateTime.now();

        final okVehicle = await _supabase.updateVehicleStatus(vehicleId, VehicleStatus.tersedia, odometer: odometer);
        if (!okVehicle) return false;
        await _supabase.updateMaintenanceRule(
          vehicleId: vehicleId,
          serviceType: serviceType,
          lastServiceKm: odometer,
          lastServiceDate: completedDate,
        );
        return _supabase.logMaintenance(
          id: logId,
          vehicleId: vehicleId,
          ruleId: ruleId,
          serviceType: serviceType,
          workshopName: workshopName,
          odometerAtService: odometer,
          totalCost: cost,
        );

      case SyncOperationType.upsertVehicle:
        final vehicle = Vehicle.fromJson(Map<String, dynamic>.from(op.payload['vehicle']));
        return _supabase.upsertVehicle(vehicle);

      case SyncOperationType.upsertCustomer:
        final customer = Customer.fromJson(Map<String, dynamic>.from(op.payload['customer']));
        return _supabase.upsertCustomer(customer);

      case SyncOperationType.anonymizeCustomerPii:
        final customerId = op.payload['customer_id'].toString();
        return _supabase.anonymizeCustomerPii(customerId);
    }
  }

  // Live Two-Way Sync with Supabase Database (Push pending queue -> Pull remote -> Cache)
  Future<void> syncWithSupabase() async {
    if (_isOfflineModeForced || !_supabase.isConnected) {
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
      if (_pendingSyncQueue.isNotEmpty) {
        await flushPendingSyncQueue();
      }

      if (_pendingSyncQueue.isNotEmpty || !isOnline) {
        _syncError = 'Sebagian data masih tertunda di antrean lokal (${_pendingSyncQueue.length} item).';
        return;
      }

      // 2. Auto-seed Supabase database if tables are currently empty
      await _supabase.seedDatabaseIfEmpty(
        vehicles: _vehicles,
        customers: _customers,
        rules: _maintenanceRules,
        rentals: _rentals,
        inspections: _inspections,
      );

      // 3. Fetch live data from Supabase tables
      final remoteVehicles = await _supabase.fetchVehicles();
      final remoteCustomers = await _supabase.fetchCustomers();
      final remoteRules = await _supabase.fetchMaintenanceRules();
      final remoteRentals = await _supabase.fetchRentals();
      final remoteInspections = await _supabase.fetchInspections();

      if (remoteVehicles.isNotEmpty) {
        _vehicles = remoteVehicles;
      }
      if (remoteCustomers.isNotEmpty) {
        _customers = remoteCustomers;
      }
      if (remoteRules.isNotEmpty) {
        _maintenanceRules = remoteRules;
      }
      if (remoteRentals.isNotEmpty) {
        _rentals = remoteRentals;
        for (final r in _rentals) {
          r.vehicle ??= _vehicles.where((v) => v.id == r.vehicleId).firstOrNull;
          r.customer ??= _customers.where((c) => c.id == r.customerId).firstOrNull;
        }
      }
      if (remoteInspections.isNotEmpty) {
        _inspections.clear();
        _inspections.addAll(remoteInspections);
      }

      if (_vehicles.isNotEmpty) {
        _selectedVehicle = _vehicles.firstWhere(
          (v) => v.id == _selectedVehicle?.id,
          orElse: () => _vehicles.first,
        );
      }

      evaluateAllMaintenance();
      reTrainMlModels();
      _lastSyncTime = DateTime.now();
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
    final vehicle = _vehicles.firstWhere((v) => v.id == vehicleId);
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
    // 1. Blacklist check
    final customer = _customers.firstWhere((c) => c.id == customerId);
    if (customer.isBlacklisted) {
      return 'DITOLAK: Pelanggan terdaftar dalam Daftar Hitam (Blacklist).\nAlasan: ${customer.blacklistReason}';
    }

    // 2. Double-booking check
    final available = isVehicleAvailable(
      vehicleId: vehicleId,
      start: startTime,
      end: plannedEndTime,
    );
    if (!available) {
      return 'KONFLIK JADWAL: Unit kendaraan sudah dibooking/disewa pada rentang tanggal tersebut.';
    }

    final vehicle = _vehicles.firstWhere((v) => v.id == vehicleId);
    final diffHours = plannedEndTime.difference(startTime).inHours;
    final durationDays = (diffHours / 24).ceil().clamp(1, 999);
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

    // Persist locally first & queue for sync (offline-first)
    unawaited(_enqueueAndAttemptSync(
      SyncOperation(
        id: const Uuid().v4(),
        type: SyncOperationType.createBooking,
        payload: {
          'rental': newRental.toJson(),
          if (vehicle.status == VehicleStatus.booking) 'vehicle_status': VehicleStatus.booking.code,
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
    final rental = _rentals.firstWhere((r) => r.id == rentalId);
    if (rental.rentalStatus == 'ACTIVE') {
      return 'Transaksi ini sudah dalam status AKTIF.';
    }

    final vehicle = _vehicles.firstWhere((v) => v.id == rental.vehicleId);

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

    notifyListeners();

    // Persist locally first & queue for sync (offline-first handover in garage/basement)
    unawaited(_enqueueAndAttemptSync(
      SyncOperation(
        id: const Uuid().v4(),
        type: SyncOperationType.checkOut,
        payload: {
          'inspection': inspection.toJson(),
          'rental': rental.toJson(),
          'odometer': odometerStart,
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
    final rental = _rentals.firstWhere((r) => r.id == rentalId);
    final vehicle = _vehicles.firstWhere((v) => v.id == rental.vehicleId);

    // Fetch checkout inspection
    final checkoutInsp = _inspections.lastWhere(
      (i) => i.rentalId == rentalId && i.type == 'CHECK_OUT',
      orElse: () => Inspection(
        id: '',
        rentalId: rentalId,
        vehicleId: vehicle.id,
        type: 'CHECK_OUT',
        odometer: vehicle.odometerCurrent,
        fuelLevel: 8,
        bodyDefects: [],
        createdAt: rental.startTime,
      ),
    );

    if (odometerEnd < checkoutInsp.odometer) {
      return {'error': 'Odometer akhir tidak boleh lebih kecil dari odometer awal (${checkoutInsp.odometer} km)'};
    }

    // Overtime Calculation
    // Grace period: 60 minutes. >5 hours: full 1 day
    double overtimeHours = 0;
    double overtimeFee = 0;
    final diffMinutes = actualEndTime.difference(rental.plannedEndTime).inMinutes;

    if (diffMinutes > 60) {
      overtimeHours = ((diffMinutes - 60) / 60).ceilToDouble();
      if (overtimeHours > 5) {
        overtimeFee = rental.dailyRate;
      } else {
        overtimeFee = overtimeHours * (rental.dailyRate * 0.10);
      }
    }

    // Fuel Fee
    final fuelDiff = checkoutInsp.fuelLevel - fuelLevelEnd;
    double fuelFee = 0;
    if (fuelDiff > 0) {
      fuelFee = fuelDiff * fuelCostPerBar;
    }

    // Settlement
    final totalAmount = rental.baseAmount + overtimeFee + fuelFee + damageFee;
    final totalPrepaid = rental.downPayment + rental.depositAmount;
    double netDue = totalAmount - totalPrepaid;
    double refundDeposit = 0;

    if (netDue < 0) {
      refundDeposit = netDue.abs();
      netDue = 0;
    }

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

    // Update Rental
    rental.actualEndTime = actualEndTime;
    rental.overtimeHours = overtimeHours;
    rental.overtimeFee = overtimeFee;
    rental.fuelFee = fuelFee;
    rental.damageFee = damageFee;
    rental.totalAmount = totalAmount;
    rental.refundDeposit = refundDeposit;
    rental.rentalStatus = 'COMPLETED';
    rental.paymentStatus = netDue == 0 ? 'PAID' : 'SETTLEMENT_REQUIRED';

    // Update Vehicle
    vehicle.odometerCurrent = odometerEnd;
    if (vehicleNeedsMaintenance || damageFee > 500000) {
      vehicle.status = VehicleStatus.perawatan;
    } else {
      vehicle.status = VehicleStatus.tersedia;
    }

    evaluateAllMaintenance();
    notifyListeners();

    // Persist locally first & queue for sync (offline-first check-in in garage/parking)
    unawaited(_enqueueAndAttemptSync(
      SyncOperation(
        id: const Uuid().v4(),
        type: SyncOperationType.checkIn,
        payload: {
          'inspection': inspection.toJson(),
          'rental': rental.toJson(),
          'vehicle_status': vehicle.status.code,
          'odometer': odometerEnd,
        },
        createdAt: DateTime.now(),
      ),
    ));

    return {
      'success': true,
      'baseAmount': rental.baseAmount,
      'overtimeHours': overtimeHours,
      'overtimeFee': overtimeFee,
      'fuelDiff': fuelDiff > 0 ? fuelDiff : 0,
      'fuelFee': fuelFee,
      'damageFee': damageFee,
      'totalAmount': totalAmount,
      'downPayment': rental.downPayment,
      'depositAmount': rental.depositAmount,
      'refundDeposit': refundDeposit,
      'netDue': netDue,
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
    required String serviceType,
    required int completedOdometer,
    required String workshopName,
    required double cost,
  }) {
    final vehicle = _vehicles.firstWhere((v) => v.id == vehicleId);
    vehicle.odometerCurrent = completedOdometer;
    vehicle.status = VehicleStatus.tersedia;

    // Update rule if matched
    final matchingRule = _maintenanceRules.where((r) => r.vehicleId == vehicleId && r.serviceType == serviceType).firstOrNull;
    if (matchingRule != null) {
      final idx = _maintenanceRules.indexOf(matchingRule);
      _maintenanceRules[idx] = MaintenanceRule(
        id: matchingRule.id,
        vehicleId: vehicleId,
        serviceType: serviceType,
        intervalKm: matchingRule.intervalKm,
        intervalDays: matchingRule.intervalDays,
        lastServiceKm: completedOdometer,
        lastServiceDate: DateTime.now(),
      );
    }

    evaluateAllMaintenance();
    notifyListeners();

    final completedDate = DateTime.now();
    // Persist locally first & queue for sync (offline-first mechanic workshop update)
    unawaited(_enqueueAndAttemptSync(
      SyncOperation(
        id: const Uuid().v4(),
        type: SyncOperationType.completeMaintenance,
        payload: {
          'log_id': const Uuid().v4(),
          'vehicle_id': vehicleId,
          'rule_id': matchingRule?.id,
          'service_type': serviceType,
          'workshop_name': workshopName,
          'odometer': completedOdometer,
          'cost': cost,
          'completed_date': completedDate.toIso8601String(),
        },
        createdAt: completedDate,
      ),
    ));
  }

  // Add new vehicle
  void addVehicle(Vehicle v) {
    _vehicles.add(v);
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
