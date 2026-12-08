import '../models/models.dart';

/// Kendaraan kandidat yang dipertimbangkan AI (dari daftar unit tersedia).
class CarRecommendationCandidate {
  final String vehicleId;
  final String brand;
  final String model;
  final String plateNumber;
  final String category;
  final int yearMade;
  final String transmission;
  final String fuelType;
  final double dailyRate;
  final int odometerCurrent;
  final String health; // 'HIJAU' | 'KUNING' | 'MERAH'

  const CarRecommendationCandidate({
    required this.vehicleId,
    required this.brand,
    required this.model,
    required this.plateNumber,
    required this.category,
    required this.yearMade,
    required this.transmission,
    required this.fuelType,
    required this.dailyRate,
    required this.odometerCurrent,
    required this.health,
  });

  factory CarRecommendationCandidate.fromVehicle(Vehicle vehicle, {String health = 'HIJAU'}) {
    return CarRecommendationCandidate(
      vehicleId: vehicle.id,
      brand: vehicle.brand,
      model: vehicle.model,
      plateNumber: vehicle.plateNumber,
      category: vehicle.category,
      yearMade: vehicle.yearMade,
      transmission: vehicle.transmission,
      fuelType: vehicle.fuelType,
      dailyRate: vehicle.dailyRate,
      odometerCurrent: vehicle.odometerCurrent,
      health: health,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': vehicleId,
        'brand': brand,
        'model': model,
        'plate_number': plateNumber,
        'category': category,
        'year_made': yearMade,
        'transmission': transmission,
        'fuel_type': fuelType,
        'daily_rate': dailyRate,
        'odometer_current': odometerCurrent,
        'health': health,
      };
}

/// Rekomendasi kendaraan hasil AI (atau hasil penilaian dari AI).
class CarRecommendationVehicle {
  final String vehicleId;
  final String brand;
  final String model;
  final String plateNumber;
  final String category;
  final String transmission;
  final String fuelType;
  final double dailyRate;
  final double matchScore;
  final String summary;
  final List<String> reasons;
  final List<String> cautions;
  final String? why;

  const CarRecommendationVehicle({
    required this.vehicleId,
    required this.brand,
    required this.model,
    required this.plateNumber,
    required this.category,
    required this.transmission,
    required this.fuelType,
    required this.dailyRate,
    required this.matchScore,
    required this.summary,
    required this.reasons,
    required this.cautions,
    this.why,
  });

  String get displayName => '$brand $model ($plateNumber)';

  Map<String, dynamic> toJson() => {
        'vehicleId': vehicleId,
        'brand': brand,
        'model': model,
        'plateNumber': plateNumber,
        'category': category,
        'transmission': transmission,
        'fuelType': fuelType,
        'dailyRate': dailyRate,
        'matchScore': matchScore,
        'summary': summary,
        'reasons': reasons,
        'cautions': cautions,
        'why': why,
      };
}

/// Hasil rekomendasi mobil dari layanan AI.
class CarRecommendation {
  final String source; // 'ai'
  final String model;
  final CarRecommendationVehicle? recommended;
  final List<CarRecommendationVehicle> alternatives;

  const CarRecommendation({
    required this.source,
    required this.model,
    required this.recommended,
    required this.alternatives,
  });
}
