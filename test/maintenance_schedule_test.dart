import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rentdesk/models/models.dart';
import 'package:rentdesk/models/vehicle_category.dart';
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

Vehicle _vehicle({
  required String id,
  String plate = 'B 1234 TST',
  String vin = 'VIN-TEST-0001',
  String fuelType = 'BENSIN',
  String category = 'MPV',
  int odometer = 0,
}) {
  return Vehicle(
    id: id,
    plateNumber: plate,
    vin: vin,
    engineNumber: 'ENG-$id',
    brand: 'Toyota',
    model: 'Test Unit',
    yearMade: 2024,
    transmission: 'OTOMATIS',
    fuelType: fuelType,
    category: category,
    odometerCurrent: odometer,
    status: VehicleStatus.tersedia,
    dailyRate: 350000,
  );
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
      enableMlTraining: false,
    );
    await state.loadInitialData();
    return state;
  }

  group('Jadwal servis default', () {
    test('unit bensin dan diesel mendapat template yang sesuai fuel type', () async {
      final state = await buildState();
      addTearDown(state.dispose);

      final petrol = _vehicle(id: 'petrol-1', plate: 'B 1001 PST', vin: 'VIN-PETROL-1', odometer: 1200);
      final diesel = _vehicle(
        id: 'diesel-1',
        plate: 'B 1002 DSL',
        vin: 'VIN-DIESEL-1',
        fuelType: 'DIESEL',
        odometer: 5000,
      );

      expect(state.addVehicle(petrol), isNull);
      expect(state.addVehicle(diesel), isNull);

      final petrolRules =
          state.maintenanceRules.where((rule) => rule.vehicleId == petrol.id).toList();
      final dieselRules =
          state.maintenanceRules.where((rule) => rule.vehicleId == diesel.id).toList();

      expect(petrolRules, isNotEmpty);
      expect(dieselRules, isNotEmpty);
      expect(petrolRules.map((rule) => rule.serviceType), contains('Ganti Oli & Filter Mesin'));
      expect(petrolRules.map((rule) => rule.serviceType), contains('Busi'));
      expect(petrolRules.map((rule) => rule.serviceType), isNot(contains('Filter Solar')));

      expect(dieselRules.map((rule) => rule.serviceType), contains('Filter Solar'));
      expect(dieselRules.map((rule) => rule.serviceType), contains('Busi Pijar (Glow Plug)'));
      expect(dieselRules.map((rule) => rule.serviceType), isNot(contains('Busi')));

      // The countdown starts at the odometer the unit was added with.
      for (final rule in [...petrolRules, ...dieselRules]) {
        final baseline = rule.vehicleId == petrol.id ? petrol.odometerCurrent : diesel.odometerCurrent;
        expect(rule.lastServiceKm, baseline);
      }

      // One schedule operation per new unit, plus one vehicle operation each.
      expect(
        state.pendingSyncQueue.where((op) => op.type == SyncOperationType.upsertMaintenanceRule).length,
        2,
      );

      await Future<void>.delayed(const Duration(milliseconds: 20));
    });

    test('mencapai interval km mengunci unit ke PERAWATAN dan tidak mengulang antrean', () async {
      final state = await buildState();
      addTearDown(state.dispose);

      final vehicle = _vehicle(id: 'threshold-1', plate: 'B 1003 THR', vin: 'VIN-THRESH-1');
      expect(state.addVehicle(vehicle), isNull);

      final oilRule = state.maintenanceRules.firstWhere(
        (rule) => rule.vehicleId == vehicle.id && rule.serviceType == 'Ganti Oli & Filter Mesin',
      );
      vehicle.odometerCurrent = oilRule.lastServiceKm + oilRule.intervalKm!;

      state.evaluateAllMaintenance();
      expect(state.getHealthForVehicle(vehicle.id).overallHealth, HealthLevel.merah);
      expect(vehicle.status, VehicleStatus.perawatan);

      final queued = state.pendingSyncCount;
      state.evaluateAllMaintenance();
      expect(state.pendingSyncCount, queued);

      await Future<void>.delayed(const Duration(milliseconds: 20));
    });

    test('menyelesaikan satu item hanya mereset item yang dipilih', () async {
      final state = await buildState();
      addTearDown(state.dispose);

      final vehicle = _vehicle(id: 'reset-1', plate: 'B 1004 RST', vin: 'VIN-RESET-1');
      expect(state.addVehicle(vehicle), isNull);

      final oilRule = state.maintenanceRules.firstWhere(
        (rule) => rule.vehicleId == vehicle.id && rule.serviceType == 'Ganti Oli & Filter Mesin',
      );
      final periodicRule = state.maintenanceRules.firstWhere(
        (rule) => rule.vehicleId == vehicle.id && rule.serviceType == 'Servis Berkala (Inspeksi 20 Titik)',
      );
      final periodicBefore = periodicRule.lastServiceKm;

      state.completeMaintenance(
        vehicleId: vehicle.id,
        serviceTypes: const ['Ganti Oli & Filter Mesin'],
        completedOdometer: 5000,
        workshopName: 'Bengkel Uji',
        cost: 500000,
      );

      final updatedOil = state.maintenanceRules.firstWhere((rule) => rule.id == oilRule.id);
      final untouchedPeriodic = state.maintenanceRules.firstWhere((rule) => rule.id == periodicRule.id);
      expect(updatedOil.lastServiceKm, 5000);
      expect(untouchedPeriodic.lastServiceKm, periodicBefore);
      expect(vehicle.status, VehicleStatus.tersedia);

      await Future<void>.delayed(const Duration(milliseconds: 20));
    });

    test('backfill idempoten dan tidak menduplikasi item yang sudah ada', () async {
      final state = await buildState();
      addTearDown(state.dispose);

      state.ensureMaintenanceSchedules(queueSync: false);
      final afterFirst = state.maintenanceRules.length;
      state.ensureMaintenanceSchedules(queueSync: false);

      expect(state.maintenanceRules.length, afterFirst);
      for (final vehicle in state.vehicles) {
        final types = state.maintenanceRules
            .where((rule) => rule.vehicleId == vehicle.id)
            .map((rule) => rule.serviceType.toLowerCase())
            .toList();
        expect(types.length, types.toSet().length, reason: 'duplikat item untuk ${vehicle.id}');
      }
    });

    test('editor menolak nama kosong, interval kosong, dan item duplikat', () async {
      final state = await buildState();
      addTearDown(state.dispose);

      final vehicle = _vehicle(id: 'editor-1', plate: 'B 1005 EDT', vin: 'VIN-EDIT-1');
      state.addVehicle(vehicle);

      expect(
        state.addMaintenanceRule(vehicleId: vehicle.id, serviceType: '  ', intervalKm: 5000),
        contains('wajib'),
      );
      expect(
        state.addMaintenanceRule(vehicleId: vehicle.id, serviceType: 'Uji KIR'),
        contains('minimal satu interval'),
      );
      expect(
        state.addMaintenanceRule(
          vehicleId: vehicle.id,
          serviceType: 'Ganti Oli & Filter Mesin',
          intervalKm: 5000,
          intervalDays: 180,
        ),
        contains('sudah ada'),
      );

      expect(
        state.addMaintenanceRule(
          vehicleId: vehicle.id,
          serviceType: 'Uji KIR',
          intervalDays: 180,
        ),
        isNull,
      );
      expect(
        state.maintenanceRules.any(
          (rule) => rule.vehicleId == vehicle.id && rule.serviceType == 'Uji KIR',
        ),
        isTrue,
      );

      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
  });

  group('Kategori kendaraan', () {
    test('Sedan dan Sport tersedia dengan label ramah dan round-trip JSON', () {
      expect(vehicleCategories.map((category) => category.code), containsAll(['SEDAN', 'SPORT']));
      expect(vehicleCategoryLabel('SEDAN'), 'Sedan');
      expect(vehicleCategoryLabel('SPORT'), 'Sport');
      expect(vehicleCategoryLabel('CITY_CAR'), 'City Car');
      expect(vehicleCategoryLabel('TIDAK_DIKENAL'), 'TIDAK_DIKENAL');

      final vehicle = _vehicle(id: 'sedan-1', category: 'SEDAN');
      final restored = Vehicle.fromJson(vehicle.toJson());
      expect(restored.category, 'SEDAN');
    });
  });
}
