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

Vehicle _vehicle({
  required String id,
  required String plate,
  required String vin,
}) {
  return Vehicle(
    id: id,
    plateNumber: plate,
    vin: vin,
    engineNumber: 'ENG-$id',
    brand: 'Toyota',
    model: 'Avanza',
    yearMade: 2024,
    transmission: 'OTOMATIS',
    fuelType: 'BENSIN',
    category: 'MPV',
    odometerCurrent: 1000,
    status: VehicleStatus.tersedia,
    dailyRate: 450000,
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<AppState> buildOfflineState() async {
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

  test('addVehicle menolak plat/VIN duplikat tanpa mengantre sinkronisasi', () async {
    final state = await buildOfflineState();
    addTearDown(state.dispose);

    final existingPlate = state.vehicles.first.plateNumber;
    final existingVin = state.vehicles.first.vin;
    final before = state.pendingSyncCount;

    expect(
      state.addVehicle(_vehicle(id: 'dup-plate', plate: existingPlate, vin: 'VIN-NEW-0001')),
      contains('Nomor polisi'),
    );
    expect(
      state.addVehicle(_vehicle(id: 'dup-vin', plate: 'B 0001 NEW', vin: existingVin)),
      contains('VIN'),
    );
    expect(state.vehicles.any((v) => v.id == 'dup-plate'), isFalse);
    expect(state.vehicles.any((v) => v.id == 'dup-vin'), isFalse);
    expect(state.pendingSyncCount, before);

    expect(
      state.addVehicle(_vehicle(id: 'ok-1', plate: 'B 0002 NEW', vin: 'VIN-NEW-0002')),
      isNull,
    );
    expect(state.vehicles.any((v) => v.id == 'ok-1'), isTrue);
    // One operation for the unit, one for its default service schedule.
    expect(state.pendingSyncCount, before + 2);
    expect(
      state.pendingSyncQueue.where((op) => op.type == SyncOperationType.upsertVehicle).length,
      before + 1,
    );
    expect(
      state.pendingSyncQueue.where((op) => op.type == SyncOperationType.upsertMaintenanceRule).length,
      1,
    );

    // Let the fire-and-forget persist/flush from addVehicle settle before the
    // state is disposed by the teardown.
    await Future<void>.delayed(const Duration(milliseconds: 20));
  });

  test('discardSyncOperation membatalkan antrean dan unit lokal yang gagal', () async {
    final state = await buildOfflineState();
    addTearDown(state.dispose);

    final before = state.pendingSyncCount;
    expect(
      state.addVehicle(_vehicle(id: 'phantom-1', plate: 'B 0003 NEW', vin: 'VIN-NEW-0003')),
      isNull,
    );

    final operation = state.pendingSyncQueue
        .firstWhere((op) => op.type == SyncOperationType.upsertVehicle);

    await state.discardSyncOperation(operation);

    expect(state.vehicles.any((v) => v.id == 'phantom-1'), isFalse);
    expect(state.pendingSyncQueue.any((op) => op.id == operation.id), isFalse);
    expect(state.pendingSyncCount, before);

    await Future<void>.delayed(const Duration(milliseconds: 20));
  });
}
