import 'package:uuid/uuid.dart';

import '../models/models.dart';

/// One line item in a default service schedule.
///
/// [slug] is stable and used to derive a deterministic rule id, so replaying a
/// backfill (or syncing from two devices) cannot create duplicate rows for the
/// same car and service.
class MaintenanceScheduleItem {
  final String slug;
  final String serviceType;
  final int? intervalKm;
  final int? intervalDays;
  final bool isOptional;

  const MaintenanceScheduleItem({
    required this.slug,
    required this.serviceType,
    this.intervalKm,
    this.intervalDays,
    this.isOptional = false,
  });
}

/// Default service schedules per fuel type, based on the severe-use intervals
/// dealers recommend for Indonesian rental fleets (stop-and-go, many drivers).
class MaintenanceSchedule {
  static const Uuid _uuid = Uuid();

  /// Petrol engines: oil every 5.000 km, periodic inspection every 10.000 km,
  /// plus the wear items that are normally bundled into periodic service.
  static const List<MaintenanceScheduleItem> petrolTemplate = [
    MaintenanceScheduleItem(
      slug: 'engine-oil',
      serviceType: 'Ganti Oli & Filter Mesin',
      intervalKm: 5000,
      intervalDays: 180,
    ),
    MaintenanceScheduleItem(
      slug: 'periodic-service',
      serviceType: 'Servis Berkala (Inspeksi 20 Titik)',
      intervalKm: 10000,
      intervalDays: 365,
    ),
    MaintenanceScheduleItem(
      slug: 'tyre-rotation',
      serviceType: 'Rotasi Ban & Balancing',
      intervalKm: 10000,
      intervalDays: 180,
    ),
    MaintenanceScheduleItem(
      slug: 'air-cabin-filter',
      serviceType: 'Filter Udara & Kabin',
      intervalKm: 20000,
      intervalDays: 365,
    ),
    MaintenanceScheduleItem(
      slug: 'brake-fluid',
      serviceType: 'Minyak Rem',
      intervalKm: 40000,
      intervalDays: 730,
    ),
    MaintenanceScheduleItem(
      slug: 'spark-plugs',
      serviceType: 'Busi',
      intervalKm: 40000,
      intervalDays: 1095,
    ),
    MaintenanceScheduleItem(
      slug: 'timing-belt',
      serviceType: 'Timing Belt',
      intervalKm: 80000,
      intervalDays: 1825,
      isOptional: true,
    ),
    MaintenanceScheduleItem(
      slug: 'battery',
      serviceType: 'Aki',
      intervalDays: 730,
    ),
    MaintenanceScheduleItem(
      slug: 'stnk',
      serviceType: 'Perpanjangan STNK',
      intervalDays: 365,
    ),
  ];

  /// Diesel engines share the petrol wear items but need a fuel filter and use
  /// glow plugs instead of spark plugs.
  static const List<MaintenanceScheduleItem> dieselTemplate = [
    MaintenanceScheduleItem(
      slug: 'engine-oil',
      serviceType: 'Ganti Oli & Filter Mesin',
      intervalKm: 5000,
      intervalDays: 180,
    ),
    MaintenanceScheduleItem(
      slug: 'periodic-service',
      serviceType: 'Servis Berkala (Inspeksi 20 Titik)',
      intervalKm: 10000,
      intervalDays: 365,
    ),
    MaintenanceScheduleItem(
      slug: 'tyre-rotation',
      serviceType: 'Rotasi Ban & Balancing',
      intervalKm: 10000,
      intervalDays: 180,
    ),
    MaintenanceScheduleItem(
      slug: 'air-cabin-filter',
      serviceType: 'Filter Udara & Kabin',
      intervalKm: 20000,
      intervalDays: 365,
    ),
    MaintenanceScheduleItem(
      slug: 'fuel-filter',
      serviceType: 'Filter Solar',
      intervalKm: 20000,
      intervalDays: 365,
    ),
    MaintenanceScheduleItem(
      slug: 'brake-fluid',
      serviceType: 'Minyak Rem',
      intervalKm: 40000,
      intervalDays: 730,
    ),
    MaintenanceScheduleItem(
      slug: 'glow-plugs',
      serviceType: 'Busi Pijar (Glow Plug)',
      intervalKm: 60000,
      intervalDays: 1095,
    ),
    MaintenanceScheduleItem(
      slug: 'timing-belt',
      serviceType: 'Timing Belt',
      intervalKm: 80000,
      intervalDays: 1825,
      isOptional: true,
    ),
    MaintenanceScheduleItem(
      slug: 'battery',
      serviceType: 'Aki',
      intervalDays: 730,
    ),
    MaintenanceScheduleItem(
      slug: 'stnk',
      serviceType: 'Perpanjangan STNK',
      intervalDays: 365,
    ),
  ];

  /// Electric vehicles have no oil, spark plugs or timing belt.
  static const List<MaintenanceScheduleItem> electricTemplate = [
    MaintenanceScheduleItem(
      slug: 'periodic-service',
      serviceType: 'Inspeksi Berkala EV',
      intervalKm: 10000,
      intervalDays: 365,
    ),
    MaintenanceScheduleItem(
      slug: 'tyre-rotation',
      serviceType: 'Rotasi Ban & Balancing',
      intervalKm: 10000,
      intervalDays: 180,
    ),
    MaintenanceScheduleItem(
      slug: 'cabin-filter',
      serviceType: 'Filter Kabin',
      intervalKm: 20000,
      intervalDays: 365,
    ),
    MaintenanceScheduleItem(
      slug: 'brake-fluid',
      serviceType: 'Minyak Rem',
      intervalKm: 40000,
      intervalDays: 730,
    ),
    MaintenanceScheduleItem(
      slug: 'battery-cooling',
      serviceType: 'Pemeriksaan Baterai & Cooling',
      intervalKm: 20000,
      intervalDays: 365,
    ),
    MaintenanceScheduleItem(
      slug: 'stnk',
      serviceType: 'Perpanjangan STNK',
      intervalDays: 365,
    ),
  ];

  static List<MaintenanceScheduleItem> templateFor(String fuelType) {
    switch (fuelType.trim().toUpperCase()) {
      case 'DIESEL':
        return dieselTemplate;
      case 'LISTRIK':
      case 'EV':
        return electricTemplate;
      case 'HYBRID':
      case 'BENSIN':
      default:
        return petrolTemplate;
    }
  }

  /// Deterministic id for the rule generated from [item] for [vehicleId].
  static String ruleId({required String vehicleId, required String slug}) {
    return _uuid.v5(Namespace.url.value, 'rentdesk:maintenance:$vehicleId:$slug');
  }

  /// Builds the default rules for [vehicle], starting the countdown at the
  /// vehicle's current odometer and today's date.
  static List<MaintenanceRule> buildRules(Vehicle vehicle, {DateTime? now}) {
    final baselineDate = now ?? DateTime.now();
    return templateFor(vehicle.fuelType)
        .map(
          (item) => MaintenanceRule(
            id: ruleId(vehicleId: vehicle.id, slug: item.slug),
            vehicleId: vehicle.id,
            serviceType: item.serviceType,
            intervalKm: item.intervalKm,
            intervalDays: item.intervalDays,
            lastServiceKm: vehicle.odometerCurrent,
            lastServiceDate: baselineDate,
          ),
        )
        .toList();
  }
}
