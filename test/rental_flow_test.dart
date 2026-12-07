import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentdesk/models/models.dart';
import 'package:rentdesk/providers/app_state.dart';
import 'package:rentdesk/services/connectivity_service.dart';
import 'package:rentdesk/services/local_cache_service.dart';
import 'package:rentdesk/services/supabase_service.dart';
import 'support/test_cache.dart';

class _OfflineSupabase extends SupabaseService {
  _OfflineSupabase() : super.forTesting();

  @override
  bool get isConnected => false;
}

class _OnlineRpcSupabase extends SupabaseService {
  _OnlineRpcSupabase() : super.forTesting();

  String? lastClientRequestId;

  @override
  bool get isConnected => true;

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
    lastClientRequestId = clientRequestId;
    return {
      'success': true,
      'idempotent': false,
      'rental': {
        'id': rentalId ?? clientRequestId,
        'transaction_code': 'RNT-SERVER-XYZ',
        'vehicle_id': vehicleId,
        'customer_id': customerId,
        'start_time': startTime.toUtc().toIso8601String(),
        'planned_end_time': plannedEndTime.toUtc().toIso8601String(),
        'daily_rate': 400000,
        'duration_days': 3,
        'base_amount': 1200000,
        'total_amount': 1200000,
        'deposit_amount': depositAmount,
        'down_payment': downPayment,
        'payment_method': 'TRANSFER',
        'payment_status': 'PENDING',
        'rental_status': 'BOOKED',
      },
    };
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<AppState> buildState() async {
    final state = AppState(
      localCacheService: createTestLocalCacheService(),
      connectivityService: ConnectivityService(customProbe: () async => false),
      supabaseService: _OfflineSupabase(),
      enableAutoMonitor: false,
    );
    await state.loadInitialData();
    return state;
  }

  Vehicle makeVehicle({String id = 'veh-flow-1'}) {
    return Vehicle(
      id: id,
      plateNumber: 'B 1234 FLW',
      vin: 'VIN-FLOW-1234',
      engineNumber: 'ENG-FLOW',
      brand: 'Toyota',
      model: 'Avanza',
      yearMade: 2024,
      transmission: 'OTOMATIS',
      fuelType: 'BENSIN',
      category: 'MPV',
      odometerCurrent: 1000,
      status: VehicleStatus.tersedia,
      dailyRate: 400000,
    );
  }

  test('Booking rejects blacklisted customers and schedules queued RPC payloads', () async {
    final state = await buildState();
    final blacklisted = state.customers.firstWhere((c) => c.isBlacklisted);
    final vehicle = state.vehicles.firstWhere((v) => v.status == VehicleStatus.tersedia);
    final before = state.rentals.length;

    final error = state.createBooking(
      customerId: blacklisted.id,
      vehicleId: vehicle.id,
      startTime: DateTime.now().add(const Duration(days: 2)),
      plannedEndTime: DateTime.now().add(const Duration(days: 4)),
      dailyRate: vehicle.dailyRate,
    );

    expect(error, contains('Daftar Hitam'));
    expect(state.rentals.length, before);
    expect(state.pendingSyncCount, 0);

    final cleanCustomer = state.customers.firstWhere((c) => !c.isBlacklisted);
    final newVehicle = makeVehicle();
    state.addVehicle(newVehicle);
    final start = DateTime.now().add(const Duration(days: 2));
    final end = start.add(const Duration(days: 2));

    final success = state.createBooking(
      customerId: cleanCustomer.id,
      vehicleId: newVehicle.id,
      startTime: start,
      plannedEndTime: end,
      dailyRate: newVehicle.dailyRate,
    );

    expect(success, isNull);
    final bookingOp = state.pendingSyncQueue.firstWhere(
      (op) => op.type == SyncOperationType.createBooking,
    );
    expect(bookingOp.payload.containsKey('rental'), isFalse);
    expect(bookingOp.payload['client_request_id'], isNotEmpty);
    expect(bookingOp.payload['rental_id'], bookingOp.payload['client_request_id']);
    expect(bookingOp.payload['customer_id'], cleanCustomer.id);
    expect(bookingOp.payload['vehicle_id'], newVehicle.id);
  });

  test('Booking rejects overlapping dates for the same unit', () async {
    final state = await buildState();
    final cleanCustomer = state.customers.firstWhere((c) => !c.isBlacklisted);
    final vehicle = makeVehicle();
    state.addVehicle(vehicle);

    final start = DateTime.now().add(const Duration(days: 2));
    final end = start.add(const Duration(days: 2));

    expect(
      state.createBooking(
        customerId: cleanCustomer.id,
        vehicleId: vehicle.id,
        startTime: start,
        plannedEndTime: end,
        dailyRate: vehicle.dailyRate,
      ),
      isNull,
    );

    final conflict = state.createBooking(
      customerId: cleanCustomer.id,
      vehicleId: vehicle.id,
      startTime: start.add(const Duration(hours: 6)),
      plannedEndTime: end.add(const Duration(hours: 6)),
      dailyRate: vehicle.dailyRate,
    );

    expect(conflict, contains('KONFLIK JADWAL'));
  });

  test('Check-out and check-in validate odometers and compute the settlement', () async {
    final state = await buildState();
    final cleanCustomer = state.customers.firstWhere((c) => !c.isBlacklisted);
    final vehicle = makeVehicle(id: 'veh-flow-2');
    state.addVehicle(vehicle);

    final start = DateTime.now().add(const Duration(days: 2));
    final end = start.add(const Duration(days: 2));
    expect(
      state.createBooking(
        customerId: cleanCustomer.id,
        vehicleId: vehicle.id,
        startTime: start,
        plannedEndTime: end,
        dailyRate: vehicle.dailyRate,
      ),
      isNull,
    );

    final rental = state.rentals.firstWhere((r) => r.vehicleId == vehicle.id);

    final invalidCheckout = state.processCheckOut(
      rentalId: rental.id,
      odometerStart: vehicle.odometerCurrent - 1,
      fuelLevel: 8,
      defects: const [],
    );
    expect(invalidCheckout, contains('Odometer awal'));

    final checkout = state.processCheckOut(
      rentalId: rental.id,
      odometerStart: vehicle.odometerCurrent + 10,
      fuelLevel: 8,
      defects: const [],
    );
    expect(checkout, isNull);
    expect(state.rentals.firstWhere((r) => r.id == rental.id).rentalStatus, 'ACTIVE');

    final invalidCheckin = state.processCheckIn(
      rentalId: rental.id,
      odometerEnd: vehicle.odometerCurrent - 5,
      fuelLevelEnd: 8,
      actualEndTime: end,
      defectsEnd: const [],
    );
    expect(invalidCheckin?['error'], contains('Odometer akhir'));

    final endOdometer = vehicle.odometerCurrent + 200;
    final settlement = state.processCheckIn(
      rentalId: rental.id,
      odometerEnd: endOdometer,
      fuelLevelEnd: 6,
      actualEndTime: end.add(const Duration(hours: 2)),
      defectsEnd: const [],
      damageFee: 50000,
    );

    expect(settlement?['success'], isTrue);
    expect(settlement?['overtimeHours'], 1);
    expect(settlement?['overtimeFee'], 40000);
    expect(settlement?['fuelDiff'], 2);
    expect(settlement?['fuelFee'], 70000);
    expect(settlement?['totalAmount'], 960000);
    expect(settlement?['netDue'], 960000);
    expect(settlement?['newStatus'], 'Tersedia');

    final checkinOp = state.pendingSyncQueue.firstWhere(
      (op) => op.type == SyncOperationType.checkIn,
    );
    expect(checkinOp.payload.containsKey('inspection'), isFalse);
    expect(checkinOp.payload['rental_id'], rental.id);
    expect(checkinOp.payload['odometer_end'], endOdometer);
  });

  test('A successful sync replaces local estimates with the server booking', () async {
    var online = false;
    final rpc = _OnlineRpcSupabase();
    final state = AppState(
      localCacheService: createTestLocalCacheService(),
      connectivityService: ConnectivityService(customProbe: () async => online),
      supabaseService: rpc,
      enableAutoMonitor: false,
    );
    await state.loadInitialData();

    final customer = state.customers.firstWhere((c) => !c.isBlacklisted);
    final vehicle = state.vehicles
        .firstWhere((v) => v.status == VehicleStatus.tersedia);
    final start = DateTime.now().add(const Duration(days: 3));
    final end = start.add(const Duration(days: 2));

    // Created while offline: only a local estimate is stored.
    final error = state.createBooking(
      customerId: customer.id,
      vehicleId: vehicle.id,
      startTime: start,
      plannedEndTime: end,
      dailyRate: vehicle.dailyRate,
    );
    expect(error, isNull);
    expect(state.pendingSyncCount, 1);

    online = true;
    await state.flushPendingSyncQueue();

    final rental = state.rentals
        .firstWhere((r) => r.id == rpc.lastClientRequestId);
    expect(rental.transactionCode, 'RNT-SERVER-XYZ');
    expect(rental.durationDays, 3);
    expect(rental.baseAmount, 1200000);
    expect(rental.totalAmount, 1200000);
    expect(state.pendingSyncCount, 0);
  });
}
