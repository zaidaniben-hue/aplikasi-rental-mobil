import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/models.dart';
import 'google_oauth_helper.dart';

class SupabaseService {
  static final SupabaseService _instance = SupabaseService._internal();
  factory SupabaseService() => _instance;
  SupabaseService._internal();
  @visibleForTesting
  SupabaseService.forTesting();

  SupabaseClient? _client;
  bool _isInitialized = false;
  bool get isConnected => _isInitialized && _client != null;

  // Configured at build time:
  //   flutter run --dart-define=SUPABASE_URL=... --dart-define=SUPABASE_ANON_KEY=...
  // Keeping these empty by default prevents accidentally shipping a shared
  // backend/anon key in release builds. The app falls back to offline/demo mode.
  static const String defaultUrl = String.fromEnvironment('SUPABASE_URL');
  static const String defaultAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');

  static String sanitizeUrl(String rawUrl) {
    var url = rawUrl.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    if (url.endsWith('/rest/v1')) {
      url = url.substring(0, url.length - '/rest/v1'.length);
    }
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    return url;
  }

  // Supabase Configuration
  String? _supabaseUrl = defaultUrl;
  String? _supabaseAnonKey = defaultAnonKey;

  String? get supabaseUrl => _supabaseUrl;
  String? get supabaseAnonKey => _supabaseAnonKey;

  Future<void> initialize({String? url, String? anonKey}) async {
    final rawUrl = (url ?? _supabaseUrl ?? defaultUrl).trim();
    final targetKey = (anonKey ?? _supabaseAnonKey ?? defaultAnonKey).trim();

    if (rawUrl.isEmpty || targetKey.isEmpty) {
      _client = null;
      _isInitialized = false;
      _supabaseUrl = null;
      _supabaseAnonKey = null;
      debugPrint(
        'Supabase credentials not configured; running in offline/demo mode. '
        'Pass --dart-define=SUPABASE_URL and --dart-define=SUPABASE_ANON_KEY to enable sync.',
      );
      return;
    }

    final targetUrl = sanitizeUrl(rawUrl);

    try {
      await Supabase.initialize(
        url: targetUrl,
        // ignore: deprecated_member_use
        anonKey: targetKey,
        authOptions: const FlutterAuthClientOptions(
          authFlowType: AuthFlowType.pkce,
        ),
        debug: kDebugMode,
      );
      _client = Supabase.instance.client;
      _supabaseUrl = targetUrl;
      _supabaseAnonKey = targetKey;
      _isInitialized = true;
    } catch (e) {
      _isInitialized = false;
      rethrow;
    }
  }

  SupabaseClient get client {
    if (_client == null) {
      throw Exception('Supabase belum diinisialisasi. Hubungkan dengan kredensial Supabase Anda di menu Pengaturan.');
    }
    return _client!;
  }

  // ==========================================
  // GOOGLE OAUTH / SUPABASE AUTHENTICATION
  // ==========================================

  static const String mobileRedirectUri = 'io.supabase.rentdesk://login-callback';

  Session? get currentAuthSession => _client?.auth.currentSession;
  User? get currentAuthUser => _client?.auth.currentUser;
  Stream<AuthState>? get authStateChanges => _client?.auth.onAuthStateChange;

  /// Initiates Google OAuth login via Supabase Auth across Web, Android, and Desktop.
  Future<bool> signInWithGoogle() async {
    if (!isConnected) {
      throw Exception('Supabase belum terhubung.');
    }

    if (isDesktopLoopbackSupported) {
      return signInWithGoogleDesktopLoopback(client);
    }

    return client.auth.signInWithOAuth(
      OAuthProvider.google,
      redirectTo: kIsWeb ? Uri.base.origin : mobileRedirectUri,
      authScreenLaunchMode: kIsWeb ? LaunchMode.platformDefault : LaunchMode.externalApplication,
      queryParams: const {'prompt': 'select_account'},
    );
  }

  /// Signs in with an email/password session.
  ///
  /// This is how the local/demo login form goes online: the same Supabase
  /// Auth session a Google login gets, so sync, AI and RLS all work.
  /// Throws when Supabase rejects the credentials (unknown user, wrong
  /// password, disabled Email provider) so the caller can fall back to the
  /// local-only login.
  Future<Session?> signInWithPassword({
    required String email,
    required String password,
  }) async {
    if (!isConnected) {
      throw Exception('Supabase belum terhubung.');
    }
    final response = await client.auth.signInWithPassword(
      email: email,
      password: password,
    );
    return response.session;
  }

  /// Fetches or provisions the authenticated user's profile row.
  ///
  /// Step 2 makes every authenticated account the owner of its workspace.
  /// `profiles.role` is server-assigned (`MANAGER`) and immutable; the three
  /// personas are a local UI view mode only. `preferredRole` is kept in the
  /// signature for callers but never written to the server.
  Future<Map<String, dynamic>?> fetchOrCreateCurrentProfile({
    UserRole preferredRole = UserRole.frontDesk,
  }) async {
    if (!isConnected || currentAuthUser == null) return null;
    final user = currentAuthUser!;
    try {
      final existing = await client
          .from('profiles')
          .select()
          .eq('id', user.id)
          .maybeSingle();

      if (existing != null) {
        return Map<String, dynamic>.from(existing);
      }

      final meta = user.userMetadata ?? const <String, dynamic>{};
      final fullName = (meta['full_name'] ?? meta['name'] ?? user.email?.split('@').first ?? 'Petugas RentDesk')
          .toString();
      final avatarUrl = meta['avatar_url']?.toString() ?? meta['picture']?.toString();

      final profileData = {
        'id': user.id,
        'full_name': fullName,
        'email': user.email,
        'avatar_url': avatarUrl,
        'role': UserRole.manager.code,
      };

      final inserted = await client
          .from('profiles')
          .upsert(profileData)
          .select()
          .maybeSingle();

      return inserted != null ? Map<String, dynamic>.from(inserted) : profileData;
    } catch (e) {
      debugPrint('Supabase fetchOrCreateCurrentProfile error: $e');
      return null;
    }
  }

  Future<void> signOut() async {
    if (!isConnected) return;
    try {
      await client.auth.signOut();
    } catch (e) {
      debugPrint('Supabase signOut error: $e');
    }
  }

  // ==========================================
  // SUPABASE DATABASE FETCH OPERATIONS
  // ==========================================

  static const int _pageSize = 500;

  /// Reads every row of a query in fixed-size pages.
  ///
  /// Supabase caps a single response, so unpaginated `select()` silently
  /// truncates once a table grows past the server limit. Callers must pass a
  /// deterministic order (including a unique tiebreaker) for stable paging.
  Future<List<Map<String, dynamic>>> _fetchPaged(
    Future<dynamic> Function(int from, int to) fetchPage,
  ) async {
    final rows = <Map<String, dynamic>>[];
    var offset = 0;
    while (true) {
      final page = await fetchPage(offset, offset + _pageSize - 1) as List;
      rows.addAll(page.map((row) => Map<String, dynamic>.from(row as Map)));
      if (page.length < _pageSize) break;
      offset += _pageSize;
    }
    return rows;
  }

  // The fetch methods below return `null` when the read FAILED (network, RLS,
  // auth) and an empty list only when the table really is empty. Callers must
  // never treat a failure as "the account has no data".

  /// Fetch all fleet vehicles from Supabase, or `null` on failure.
  Future<List<Vehicle>?> fetchVehicles() async {
    if (!isConnected) return null;
    try {
      final rows = await _fetchPaged((from, to) => client
          .from('vehicles')
          .select()
          .order('brand', ascending: true)
          .order('id', ascending: true)
          .range(from, to));
      return rows.map(Vehicle.fromJson).toList();
    } catch (e) {
      debugPrint('Supabase fetchVehicles error: $e');
      return null;
    }
  }

  /// Fetch all customers from Supabase, or `null` on failure.
  Future<List<Customer>?> fetchCustomers() async {
    if (!isConnected) return null;
    try {
      final rows = await _fetchPaged((from, to) => client
          .from('customers')
          .select()
          .order('full_name', ascending: true)
          .order('id', ascending: true)
          .range(from, to));
      return rows.map(Customer.fromJson).toList();
    } catch (e) {
      debugPrint('Supabase fetchCustomers error: $e');
      return null;
    }
  }

  /// Fetch all rentals from Supabase, or `null` on failure.
  Future<List<Rental>?> fetchRentals() async {
    if (!isConnected) return null;
    try {
      final rows = await _fetchPaged((from, to) => client
          .from('rentals')
          .select('*, vehicle:vehicles(*), customer:customers(*)')
          .order('start_time', ascending: false)
          .order('id', ascending: true)
          .range(from, to));
      return rows.map(Rental.fromJson).toList();
    } catch (e) {
      debugPrint('Supabase fetchRentals error: $e');
      return null;
    }
  }

  /// Fetch all maintenance rules from Supabase, or `null` on failure.
  Future<List<MaintenanceRule>?> fetchMaintenanceRules() async {
    if (!isConnected) return null;
    try {
      final rows = await _fetchPaged((from, to) => client
          .from('maintenance_rules')
          .select()
          .order('service_type', ascending: true)
          .order('id', ascending: true)
          .range(from, to));
      return rows.map(MaintenanceRule.fromJson).toList();
    } catch (e) {
      debugPrint('Supabase fetchMaintenanceRules error: $e');
      return null;
    }
  }

  /// Fetch all inspections from Supabase, or `null` on failure.
  Future<List<Inspection>?> fetchInspections() async {
    if (!isConnected) return null;
    try {
      final rows = await _fetchPaged((from, to) => client
          .from('inspections')
          .select()
          .order('created_at', ascending: true)
          .order('id', ascending: true)
          .range(from, to));
      return rows.map(Inspection.fromJson).toList();
    } catch (e) {
      debugPrint('Supabase fetchInspections error: $e');
      return null;
    }
  }

  // ==========================================
  // SUPABASE SEEDING & SYNC
  // ==========================================

  /// Auto-seed Supabase database if tables are empty
  Future<bool> seedDatabaseIfEmpty({
    required List<Vehicle> vehicles,
    required List<Customer> customers,
    required List<MaintenanceRule> rules,
    required List<Rental> rentals,
    required List<Inspection> inspections,
  }) async {
    if (!isConnected) return false;
    try {
      final existing = await client.from('vehicles').select('id').limit(1);
      if ((existing as List).isNotEmpty) {
        debugPrint('Supabase database already has vehicles; skipping seed.');
        return false;
      }

      debugPrint('Seeding Supabase database with initial fleet, customers, and rules...');

      // 1. Vehicles
      if (vehicles.isNotEmpty) {
        await client.from('vehicles').upsert(vehicles.map((v) => v.toJson()).toList());
      }
      // 2. Customers (owner-scoped; skipped silently if RLS rejects the write)
      if (customers.isNotEmpty) {
        try {
          await client.from('customers').upsert(customers.map((c) => c.toJson()).toList());
        } catch (e) {
          debugPrint('Supabase seed customers skipped for current role: $e');
        }
      }
      // 3. Maintenance Rules
      if (rules.isNotEmpty) {
        await client.from('maintenance_rules').upsert(rules.map((r) => r.toJson()).toList());
      }
      // 4. Rentals & inspections are intentionally NOT seeded: direct writes are
      // revoked in Step 2. Real rentals must be created through `create_booking`
      // (and checkout/check-in through their RPCs) so pricing stays authoritative.

      debugPrint('Supabase database seeded successfully!');
      return true;
    } catch (e) {
      debugPrint('Supabase seedDatabaseIfEmpty error: $e');
      return false;
    }
  }

  // ==========================================
  // SUPABASE MUTATION OPERATIONS (CRUD)
  // ==========================================

  /// Upsert Vehicle.
  ///
  /// Throws on failure (including a [PostgrestException]) so the sync queue can
  /// surface the server's real reason instead of a generic connection error.
  Future<void> upsertVehicle(Vehicle vehicle) async {
    if (!isConnected) {
      throw Exception('Supabase belum terhubung.');
    }
    await client.from('vehicles').upsert(vehicle.toJson());
  }

  /// Update Vehicle Status & Odometer
  Future<bool> updateVehicleStatus(String vehicleId, VehicleStatus status, {int? odometer}) async {
    if (!isConnected) return false;
    try {
      final Map<String, dynamic> data = {'status': status.code};
      if (odometer != null) {
        data['odometer_current'] = odometer;
      }
      await client.from('vehicles').update(data).eq('id', vehicleId);
      return true;
    } catch (e) {
      debugPrint('Supabase updateVehicleStatus error: $e');
      return false;
    }
  }

  /// Upsert Customer.
  ///
  /// Throws on failure (including a [PostgrestException]) so the sync queue can
  /// surface the server's real reason instead of a generic connection error.
  Future<void> upsertCustomer(Customer customer) async {
    if (!isConnected) {
      throw Exception('Supabase belum terhubung.');
    }
    await client.from('customers').upsert(customer.toJson());
  }

  /// Anonymize Customer PII on Supabase (UU PDP Data Retention / Right-to-Erasure)
  Future<bool> anonymizeCustomerPii(String customerId) async {
    if (!isConnected) return false;
    try {
      await client.rpc('anonymize_customer_pii', params: {'p_customer_id': customerId});
      return true;
    } catch (e) {
      debugPrint('Supabase anonymizeCustomerPii error: $e');
      return false;
    }
  }

  /// Purge all expired customer PII records on Supabase
  Future<int> purgeExpiredCustomerPii() async {
    if (!isConnected) return 0;
    try {
      final result = await client.rpc('purge_expired_customer_pii');
      return (result as num?)?.toInt() ?? 0;
    } catch (e) {
      debugPrint('Supabase purgeExpiredCustomerPii error: $e');
      return 0;
    }
  }

  /// Server-authoritative booking. The vehicle's daily rate, duration, totals,
  /// blacklist and availability checks are all resolved inside PostgreSQL.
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
    if (!isConnected) {
      throw Exception('Supabase belum terhubung.');
    }
    final response = await client.rpc('create_booking', params: {
      'p_customer_id': customerId,
      'p_vehicle_id': vehicleId,
      'p_start_time': startTime.toUtc().toIso8601String(),
      'p_planned_end_time': plannedEndTime.toUtc().toIso8601String(),
      'p_down_payment': downPayment,
      'p_deposit_amount': depositAmount,
      'p_notes': notes,
      'p_client_request_id': clientRequestId,
      'p_rental_id': rentalId,
    });
    return _asJsonMap(response);
  }

  /// Server-authoritative check-out. Creates the CHECK_OUT inspection and moves
  /// the rental/vehicle state atomically.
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
    if (!isConnected) {
      throw Exception('Supabase belum terhubung.');
    }
    final response = await client.rpc('checkout_rental', params: {
      'p_rental_id': rentalId,
      'p_odometer_start': odometerStart,
      'p_fuel_level': fuelLevel,
      'p_defects': defects.map((d) => d.toJson()).toList(),
      'p_notes': notes,
      'p_photo_urls': photoUrls,
      'p_deposit_received': depositReceived,
      'p_payment_method': paymentMethod,
    });
    return _asJsonMap(response);
  }

  /// Server-authoritative check-in and settlement. Overtime, fuel, damage,
  /// deposit refund and net-due are calculated only in PostgreSQL.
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
    if (!isConnected) {
      throw Exception('Supabase belum terhubung.');
    }
    final response = await client.rpc('checkin_rental', params: {
      'p_rental_id': rentalId,
      'p_odometer_end': odometerEnd,
      'p_fuel_level_end': fuelLevelEnd,
      'p_actual_end_time': (actualEndTime ?? DateTime.now()).toUtc().toIso8601String(),
      'p_defects': defects.map((d) => d.toJson()).toList(),
      'p_damage_fee': damageFee,
      'p_fuel_cost_per_bar': fuelCostPerBar,
      'p_notes': notes,
      'p_photo_urls': photoUrls,
      'p_vehicle_needs_maintenance': vehicleNeedsMaintenance,
    });
    return _asJsonMap(response);
  }

  Map<String, dynamic> _asJsonMap(dynamic response) {
    if (response is Map) {
      return Map<String, dynamic>.from(response);
    }
    return <String, dynamic>{'success': true, 'data': response};
  }

  /// Insert or update maintenance schedules.
  ///
  /// Throws on failure (including a [PostgrestException]) so the sync queue can
  /// surface the server's real reason instead of a generic connection error.
  Future<void> upsertMaintenanceRules(List<MaintenanceRule> rules) async {
    if (!isConnected) {
      throw Exception('Supabase belum terhubung.');
    }
    if (rules.isEmpty) return;
    await client.from('maintenance_rules').upsert(rules.map((r) => r.toJson()).toList());
  }

  /// Delete maintenance schedules by id.
  Future<void> deleteMaintenanceRules(List<String> ruleIds) async {
    if (!isConnected) {
      throw Exception('Supabase belum terhubung.');
    }
    if (ruleIds.isEmpty) return;
    await client.from('maintenance_rules').delete().inFilter('id', ruleIds);
  }

  /// Update Maintenance Rule after service.
  ///
  /// Throws on failure so a rejected update is not reported as a successful
  /// service completion.
  Future<void> updateMaintenanceRule({
    required String vehicleId,
    required String serviceType,
    required int lastServiceKm,
    required DateTime lastServiceDate,
  }) async {
    if (!isConnected) {
      throw Exception('Supabase belum terhubung.');
    }
    await client.from('maintenance_rules').update({
      'last_service_km': lastServiceKm,
      'last_service_date': lastServiceDate.toIso8601String().substring(0, 10),
    }).eq('vehicle_id', vehicleId).eq('service_type', serviceType);
  }

  /// Reads the stored Manajer-view PIN hash for the signed-in owner.
  ///
  /// Returns `null` when there is no row, when Supabase is not configured, or
  /// when the `manager_settings` table has not been created yet - the caller
  /// then falls back to the local cache / build-time PIN, so a missing
  /// migration can never lock anyone out of the app.
  Future<String?> fetchManagerPinHash() async {
    if (!isConnected || currentAuthUser == null) return null;
    try {
      final rows = await client
          .from('manager_settings')
          .select('manager_pin_hash')
          .limit(1);
      if (rows.isEmpty) return null;
      final hash = rows.first['manager_pin_hash']?.toString().trim() ?? '';
      return hash.isEmpty ? null : hash;
    } catch (e) {
      debugPrint('Supabase fetchManagerPinHash error: $e');
      return null;
    }
  }

  /// Stores the Manajer-view PIN hash for the signed-in owner.
  ///
  /// Throws on failure so an offline/rejected change can be queued for sync
  /// instead of being reported as saved.
  Future<void> upsertManagerPinHash(String hash) async {
    if (!isConnected) {
      throw Exception('Supabase belum terhubung.');
    }
    final uid = currentAuthUser?.id;
    if (uid == null || uid.isEmpty) {
      throw Exception('Sesi Supabase tidak ditemukan.');
    }
    final trimmed = hash.trim();
    if (trimmed.isEmpty) {
      throw Exception('Hash PIN Manajer kosong.');
    }
    await client.from('manager_settings').upsert(
      {
        'owner_id': uid,
        'manager_pin_hash': trimmed,
        'updated_at': DateTime.now().toIso8601String(),
      },
      onConflict: 'owner_id',
    );
  }

  /// Log Physical Maintenance to maintenance_logs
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
    if (!isConnected) return false;
    try {
      await client.from('maintenance_logs').insert({
        'id': id,
        'vehicle_id': vehicleId,
        'rule_id': ruleId,
        'service_type': serviceType,
        'workshop_name': workshopName,
        'entry_date': DateTime.now().toIso8601String().substring(0, 10),
        'completed_date': DateTime.now().toIso8601String().substring(0, 10),
        'odometer_at_service': odometerAtService,
        'total_cost': totalCost,
        'description': description ?? 'Perawatan berkala armada',
        'status': 'COMPLETED',
      });
      return true;
    } catch (e) {
      debugPrint('Supabase logMaintenance error: $e');
      return false;
    }
  }

  // ==========================================
  // EDGE FUNCTIONS
  // ==========================================

  // Edge Function: maintenance-monitor
  Future<Map<String, dynamic>> invokeMaintenanceMonitor() async {
    final response = await client.functions.invoke('maintenance-monitor');
    if (response.status != 200) {
      throw Exception('Gagal mengevaluasi pemeliharaan armada');
    }
    return Map<String, dynamic>.from(response.data);
  }
}
