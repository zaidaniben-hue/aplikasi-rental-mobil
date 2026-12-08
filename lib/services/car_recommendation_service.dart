import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/car_recommendation.dart';
import '../models/models.dart';
import '../services/supabase_service.dart';

/// Errors thrown by the AI car recommendation service.
class CarRecommendationException implements Exception {
  final String message;
  const CarRecommendationException(this.message);

  @override
  String toString() => message;
}

/// Service untuk meminta rekomendasi kendaraan ideal berdasarkan kebutuhan
/// penyewa via Supabase Edge Function (`car-recommendation`).
///
/// Kontrak:
/// - `useCase`, `startTime`, `plannedEndTime`, `durationDays`, `budgetPerDay`,
///   `passengers`, `customerProfile`, `healthById` dan `candidates` diproses
///   server-side; respons AI diverifikasi sebelum dikembalikan ke UI.
/// - Tidak ada PII (NIK/SIM/nama/nomor telepon) yang dikirim ke AI.
class CarRecommendationService {
  CarRecommendationService({
    SupabaseService? supabaseService,
    this._functionOverride,
  }) : _supabaseService = supabaseService ?? SupabaseService();

  static const String functionName = 'car-recommendation';

  final SupabaseService _supabaseService;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic> body)? _functionOverride;

  bool get isOnline => _supabaseService.isConnected;

  /// True when the app holds a real Supabase Auth session. The Edge Function
  /// verifies the caller's JWT, so a purely local login cannot use AI.
  bool get hasSession => _supabaseService.currentAuthUser != null;

  /// Menerjemahkan error Edge Function menjadi pesan yang bisa ditindaklanjuti.
  /// Kode berasal dari respons JSON `car-recommendation` (`{error, code}`).
  static String messageForFunctionError(FunctionException error, {bool hasSession = true}) {
    final details = error.details;
    final code = details is Map ? details['code']?.toString() : null;

    switch (code) {
      case 'AI_NOT_CONFIGURED':
        return 'Layanan AI belum dikonfigurasi (AI_API_KEY belum diatur di Supabase).';
      case 'NO_CANDIDATES':
        return 'Tidak ada unit berstatus tersedia untuk direkomendasikan saat ini.';
      case 'INVALID_REQUEST':
        return 'Permintaan rekomendasi belum lengkap. Isi kebutuhan penyewa dan jadwal sewa.';
      case 'AI_INVALID_RESPONSE':
        return 'AI menyarankan unit yang tidak ada di armada. Silakan coba lagi.';
      case 'AI_ERROR':
      case 'AI_EMPTY_RESPONSE':
        return 'Penyedia AI sedang bermasalah (periksa AI_API_KEY/AI_MODEL). Silakan coba lagi.';
      case 'VEHICLES_QUERY_FAILED':
        return 'Gagal membaca daftar armada. Silakan coba lagi.';
      case 'AI_FUNCTION_ERROR':
        return 'Fungsi AI gagal dijalankan di server. Periksa log Edge Function.';
      case 'SERVER_KEY_MISSING':
        return 'Kunci publik Supabase di server belum tersedia. Atur secret Edge Function lalu coba lagi.';
      case 'AUTH_REQUIRED':
        if (!hasSession) {
          return 'Rekomendasi AI memerlukan login Google. Masuk dengan Google lalu coba lagi.';
        }
        final detail = (details is Map ? details['detail']?.toString() : '') ?? '';
        final lowered = detail.toLowerCase();
        if (lowered.contains('api key') || lowered.contains('legacy')) {
          return 'Kunci publik Supabase di server tidak valid. Periksa secret Edge Function lalu coba lagi.';
        }
        if (lowered.contains('jwt') || lowered.contains('expired') || lowered.contains('signature')) {
          return 'Sesi login tidak valid. Silakan login ulang dengan Google lalu coba lagi.';
        }
        return 'Sesi login tidak dikenali server. Silakan login ulang dengan Google, lalu coba lagi.';
    }

    if (error.status == 401 || error.status == 403) {
      return hasSession
          ? 'Sesi login kedaluwarsa. Silakan login ulang lalu coba lagi.'
          : 'Rekomendasi AI memerlukan login Google. Masuk dengan Google lalu coba lagi.';
    }
    if (error.status == 0) {
      return 'Tidak dapat menghubungi layanan AI. Periksa koneksi internet Anda.';
    }
    return 'Layanan rekomendasi AI sedang tidak tersedia. Silakan coba lagi sebentar lagi.';
  }

  Map<String, dynamic> _parseResponse(FunctionResponse response) {
    final data = response.data;
    if (data is Map) {
      return Map<String, dynamic>.from(data);
    }
    throw const CarRecommendationException('Respons rekomendasi AI tidak valid.');
  }

  /// Refreshes the Supabase session once. Returns true when a valid session is
  /// available afterwards, so a stale access token can self-heal.
  Future<bool> _tryRefreshSession() async {
    try {
      final response = await _supabaseService.client.auth.refreshSession();
      return response.session != null;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> _invoke(Map<String, dynamic> body) async {
    final override = _functionOverride;
    if (override != null) {
      return override(body);
    }

    if (!_supabaseService.isConnected) {
      throw const CarRecommendationException('Rekomendasi AI memerlukan koneksi internet untuk memproses permintaan.');
    }

    if (!hasSession) {
      throw const CarRecommendationException(
        'Rekomendasi AI memerlukan login Google. Masuk dengan Google lalu coba lagi.',
      );
    }

    try {
      final response = await _supabaseService.client.functions.invoke(
        functionName,
        body: body,
      );
      return _parseResponse(response);
    } on FunctionException catch (error) {
      debugPrint('car-recommendation failed (${error.status}): ${error.details}');
      final isAuthError = error.status == 401 || error.status == 403;
      if (isAuthError) {
        // The access token may have expired without the UI noticing. Refresh
        // once and retry before telling the user to log in again.
        final refreshed = await _tryRefreshSession();
        if (refreshed) {
          try {
            final retry = await _supabaseService.client.functions.invoke(
              functionName,
              body: body,
            );
            return _parseResponse(retry);
          } on FunctionException catch (retryError) {
            throw CarRecommendationException(
              messageForFunctionError(retryError, hasSession: hasSession),
            );
          }
        }
      }
      throw CarRecommendationException(messageForFunctionError(error, hasSession: hasSession));
    }
  }

  /// Meminta rekomendasi kendaraan ideal.
  ///
  /// [candidates] adalah daftar kendaraan tersedia yang dipertimbangkan (untuk
  /// validasi bahwa AI tidak menyarankan kendaraan yang tidak ada di fleet).
  Future<CarRecommendation> recommendCar({
    required String useCase,
    required DateTime startTime,
    required DateTime plannedEndTime,
    required List<Vehicle> candidates,
    double? budgetPerDay,
    int passengers = 5,
    Map<String, dynamic> customerProfile = const {},
  }) async {
    final start = startTime.toUtc();
    final end = plannedEndTime.toUtc();
    final durationDays = ((end.difference(start).inHours) / 24).ceil().clamp(1, 999).toInt();

    final payload = <String, dynamic>{
      'useCase': useCase.trim(),
      'startTime': start.toIso8601String(),
      'plannedEndTime': end.toIso8601String(),
      'durationDays': durationDays,
      'budgetPerDay': budgetPerDay,
      'passengers': passengers,
      'customerProfile': customerProfile,
      'healthById': <String, String>{
        for (final c in candidates) c.id: _healthCodeFor(c),
      },
      'candidates': [
        for (final c in candidates) CarRecommendationCandidate.fromVehicle(c).toJson(),
      ],
    };

    final response = await _invoke(payload);

    final source = response['source']?.toString() ?? '';
    final model = response['model']?.toString() ?? '';
    final recommendedId = response['recommendedVehicleId']?.toString() ?? '';
    final summary = response['summary']?.toString() ?? '';
    final reasons = (response['reasons'] as List? ?? const [])
        .map((e) => e.toString())
        .where((e) => e.isNotEmpty)
        .toList();
    final cautions = (response['cautions'] as List? ?? const [])
        .map((e) => e.toString())
        .where((e) => e.isNotEmpty)
        .toList();
    final matchScore = (response['matchScore'] as num?)?.toDouble() ?? 0.8;
    final alternativeIds = (response['alternativeVehicleIds'] as List? ?? const [])
        .map((e) => e.toString())
        .where((e) => e.isNotEmpty)
        .toList();

    if (source != 'ai') {
      throw const CarRecommendationException('Rekomendasi AI saat ini tidak tersedia. Silakan coba lagi sebentar lagi.');
    }

    if (recommendedId.isEmpty) {
      throw const CarRecommendationException('Respons AI tidak menyertakan rekomendasi kendaraan.');
    }

    final recommendedCandidate = candidates.where((c) => c.id == recommendedId).firstOrNull;
    if (recommendedCandidate == null) {
      throw CarRecommendationException('AI menyarankan kendaraan yang tidak tersedia. Coba lagi atau pilih unit secara manual.');
    }

    final recommended = CarRecommendationVehicle(
      vehicleId: recommendedCandidate.id,
      brand: recommendedCandidate.brand,
      model: recommendedCandidate.model,
      plateNumber: recommendedCandidate.plateNumber,
      category: recommendedCandidate.category,
      transmission: recommendedCandidate.transmission,
      fuelType: recommendedCandidate.fuelType,
      dailyRate: recommendedCandidate.dailyRate,
      matchScore: matchScore,
      summary: summary,
      reasons: reasons,
      cautions: cautions,
    );

    final alternativeCandidates = alternativeIds
        .map((id) => candidates.where((c) => c.id == id).firstOrNull)
        .whereType<Vehicle>()
        .where((c) => c.id != recommendedId)
        .take(2)
        .toList();

    final alternatives = alternativeCandidates.map((c) => CarRecommendationVehicle(
      vehicleId: c.id,
      brand: c.brand,
      model: c.model,
      plateNumber: c.plateNumber,
      category: c.category,
      transmission: c.transmission,
      fuelType: c.fuelType,
      dailyRate: c.dailyRate,
      matchScore: matchScore * 0.9,
      summary: '',
      reasons: const [],
      cautions: const [],
      why: 'Alternatif yang disarankan AI berdasarkan kebutuhan tersebut.',
    )).toList();

    return CarRecommendation(
      source: source,
      model: model,
      recommended: recommended,
      alternatives: alternatives,
    );
  }
}

String _healthCodeFor(Vehicle vehicle) {
  switch (vehicle.status.code) {
    case 'PERAWATAN':
      return HealthLevel.merah.code;
    case 'BOOKING':
    case 'DISEWA':
      return HealthLevel.kuning.code;
    case 'TIDAK_AKTIF':
      return HealthLevel.merah.code;
    case 'TERSEDIA':
    default:
      return HealthLevel.hijau.code;
  }
}
