import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:rentdesk/models/models.dart';
import 'package:rentdesk/providers/app_state.dart';
import 'package:rentdesk/services/car_recommendation_service.dart';
import 'package:rentdesk/services/supabase_service.dart';

class _ConnectedSupabaseService extends SupabaseService {
  _ConnectedSupabaseService() : super.forTesting();

  @override
  bool get isConnected => true;
}

Vehicle _testVehicle(String id, {String statusCode = 'TERSEIDA'}) {
  return Vehicle(
    id: id,
    plateNumber: 'B 1234 XX',
    vin: 'VIN-$id',
    engineNumber: 'ENG-$id',
    brand: 'Toyota',
    model: 'Avanza',
    yearMade: 2022,
    transmission: 'OTOMATIS',
    fuelType: 'BENSIN',
    category: 'MPV',
    odometerCurrent: 60000,
    status: VehicleStatus.fromString(statusCode),
    dailyRate: 450000,
  );
}

void main() {
  group('CarRecommendationService', () {
    test('membangun payload tanpa PII lalu mem-parse respons AI', () async {
      Map<String, dynamic>? captured;
      final service = CarRecommendationService(
        functionOverride: (body) async {
          captured = Map<String, dynamic>.from(body);
          return {
            'source': 'ai',
            'model': 'gemini-2.0-flash',
            'recommendedVehicleId': 'veh-1',
            'summary': 'MPV cocok untuk kebutuhan keluarga.',
            'reasons': ['Kapasitas kursi cukup', 'Tarif di bawah budget'],
            'cautions': [],
            'matchScore': 0.8,
            'alternativeVehicleIds': ['veh-2'],
          };
        },
      );

      final recommendation = await service.recommendCar(
        useCase: 'Keluarga 5 orang ke Bali 4 hari',
        startTime: DateTime(2026, 12, 20),
        plannedEndTime: DateTime(2026, 12, 24),
        candidates: [_testVehicle('veh-1'), _testVehicle('veh-2', statusCode: 'PERAWATAN')],
        budgetPerDay: 500000,
        passengers: 5,
      );

      expect(captured, isNotNull);
      expect(captured!['useCase'], 'Keluarga 5 orang ke Bali 4 hari');
      expect(captured!.containsKey('nik'), isFalse);
      expect(captured!.containsKey('full_name'), isFalse);
      expect(captured!.containsKey('phone_number'), isFalse);
      expect(captured!.containsKey('sim_number'), isFalse);
      expect(captured!.containsKey('email'), isFalse);
      expect(captured!.containsKey('address'), isFalse);
      expect(captured!['durationDays'], 4);
      expect(captured!['budgetPerDay'], 500000);

      expect(recommendation.source, 'ai');
      expect(recommendation.recommended, isNotNull);
      expect(recommendation.recommended!.vehicleId, 'veh-1');
      expect(recommendation.recommended!.displayName, contains('Avanza'));
      expect(recommendation.alternatives.length, 1);
      expect(recommendation.alternatives.first.vehicleId, 'veh-2');
    });

    test('menolak respons AI yang merekomendasikan kendaraan tidak di daftar', () async {
      final service = CarRecommendationService(
        functionOverride: (body) async => {
          'source': 'ai',
          'model': 'gemini-2.0-flash',
          'recommendedVehicleId': 'unknown-vehicle',
          'summary': 'x',
          'reasons': [],
          'cautions': [],
          'matchScore': 0.5,
          'alternativeVehicleIds': [],
        },
      );

      await expectLater(
        service.recommendCar(
          useCase: 'Dinas 2 hari',
          startTime: DateTime(2026, 12, 21),
          plannedEndTime: DateTime(2026, 12, 22),
          candidates: [_testVehicle('veh-1')],
          budgetPerDay: null,
          passengers: 2,
        ),
        throwsA(isA<CarRecommendationException>()),
      );
    });

    test('memblokir saran AI saat belum online', () async {
      final service = CarRecommendationService();

      expect(service.isOnline, isFalse);
      await expectLater(
        service.recommendCar(
          useCase: 'Keluarga',
          startTime: DateTime(2026, 12, 20),
          plannedEndTime: DateTime(2026, 12, 24),
          candidates: [_testVehicle('veh-1')],
          budgetPerDay: null,
          passengers: 5,
        ),
        throwsA(isA<CarRecommendationException>()),
      );
    });

    test('memblokir saran AI saat tidak ada sesi Supabase', () async {
      final service = CarRecommendationService(
        supabaseService: _ConnectedSupabaseService(),
      );

      expect(service.isOnline, isTrue);
      expect(service.hasSession, isFalse);

      await expectLater(
        service.recommendCar(
          useCase: 'Keluarga',
          startTime: DateTime(2026, 12, 20),
          plannedEndTime: DateTime(2026, 12, 24),
          candidates: [_testVehicle('veh-1')],
          budgetPerDay: null,
          passengers: 5,
        ),
        throwsA(
          isA<CarRecommendationException>().having(
            (e) => e.message,
            'message',
            contains('login Google'),
          ),
        ),
      );
    });
  });

  group('Integrasi AppState & pesan error', () {
    test('AppState menyuntikkan SupabaseService ke layanan rekomendasi AI', () {
      final state = AppState(
        supabaseService: _ConnectedSupabaseService(),
        enableAutoMonitor: false,
        enableMlTraining: false,
      );
      addTearDown(state.dispose);

      expect(state.carRecommendationService.isOnline, isTrue);
    });

    test('memetakan kode error Edge Function ke pesan yang bisa ditindaklanjuti', () {
      expect(
        CarRecommendationService.messageForFunctionError(
          const FunctionException(status: 500, details: {'code': 'AI_NOT_CONFIGURED'}),
        ),
        contains('AI_API_KEY'),
      );
      expect(
        CarRecommendationService.messageForFunctionError(
          const FunctionException(status: 400, details: {'code': 'NO_CANDIDATES'}),
        ),
        contains('tersedia'),
      );
      expect(
        CarRecommendationService.messageForFunctionError(
          const FunctionException(status: 401, details: {'error': 'unauthorized'}),
        ),
        contains('login ulang'),
      );
      expect(
        CarRecommendationService.messageForFunctionError(
          const FunctionException(
            status: 401,
            details: {'code': 'AUTH_REQUIRED', 'detail': 'Legacy API keys are disabled'},
          ),
          hasSession: false,
        ),
        contains('login Google'),
      );
      expect(
        CarRecommendationService.messageForFunctionError(
          const FunctionException(
            status: 401,
            details: {'code': 'AUTH_REQUIRED', 'detail': 'Invalid JWT'},
          ),
          hasSession: true,
        ),
        contains('login ulang'),
      );
      expect(
        CarRecommendationService.messageForFunctionError(
          const FunctionException(
            status: 401,
            details: {'code': 'AUTH_REQUIRED', 'detail': 'Legacy API keys are disabled'},
          ),
          hasSession: true,
        ),
        contains('Kunci publik'),
      );
      expect(
        CarRecommendationService.messageForFunctionError(
          const FunctionException(status: 500, details: {'code': 'SERVER_KEY_MISSING'}),
        ),
        contains('Kunci publik'),
      );
    });
  });
}
