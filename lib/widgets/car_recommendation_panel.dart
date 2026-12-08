import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/car_recommendation.dart';
import '../models/models.dart';
import '../models/vehicle_category.dart';
import '../providers/app_state.dart';
import '../services/car_recommendation_service.dart';
import '../services/supabase_service.dart';
import '../theme/app_theme.dart';

/// Panel AI untuk merekomendasikan unit armada ideal berdasarkan kebutuhan
/// penyewa di dalam dialog booking. Mengharuskan koneksi online; jika offline
/// tombol pencarian dinonaktifkan.
class CarRecommendationPanel extends StatefulWidget {
  final AppState state;
  final String customerId;
  final DateTime startTime;
  final DateTime plannedEndTime;
  final ValueChanged<Vehicle> onVehicleApplied;

  const CarRecommendationPanel({
    super.key,
    required this.state,
    required this.customerId,
    required this.startTime,
    required this.plannedEndTime,
    required this.onVehicleApplied,
  });

  @override
  State<CarRecommendationPanel> createState() => _CarRecommendationPanelState();
}

class _CarRecommendationPanelState extends State<CarRecommendationPanel> {
  final _useCaseController = TextEditingController();
  final _budgetController = TextEditingController(text: '500000');
  int _passengers = 5;
  bool _isLoading = false;
  CarRecommendation? _recommendation;
  String? _error;

  static final NumberFormat _currencyFormat = NumberFormat.currency(locale: 'id_ID', symbol: 'Rp ', decimalDigits: 0);

  static const List<String> _useCaseChips = [
    'Keluarga',
    'Dinas',
    'Luar kota',
    'Barang banyak',
    'Irit BBM',
    'Premium',
  ];

  List<Vehicle> get _candidates {
    return widget.state.vehicles
        .where((v) => v.status.code == 'TERSEDIA' && v.isActive)
        .toList();
  }

  Map<String, dynamic> _customerProfile(String customerId) {
    final rentals = widget.state.rentals
        .where((r) => r.customerId == customerId && r.rentalStatus != 'DRAFT')
        .toList();
    final pastRentals = rentals.take(20).toList();
    final relevant = pastRentals.where((r) => r.rentalStatus != 'CANCELLED').toList();
    final onTime = relevant.where((r) => r.actualEndTime != null).toList();
    final onTimeRatio = onTime.isEmpty ? 1.0 : onTime.where((r) => !r.isOverdue).length / onTime.length;
    final preferredCategory = relevant.isNotEmpty ? (relevant.first.vehicle?.category ?? '') : '';

    return {
      'past_rentals': pastRentals.length,
      'on_time_ratio': onTimeRatio,
      'preferred_category': preferredCategory,
      'is_returning': relevant.isNotEmpty,
    };
  }

  Future<void> _runRecommendation() async {
    final useCase = _useCaseController.text.trim();
    if (useCase.isEmpty) {
      setState(() => _error = 'Sebutkan kebutuhan perjalanan atau pilih kategori singkat terlebih dahulu.');
      return;
    }

    final budget = double.tryParse(_budgetController.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;

    setState(() {
      _isLoading = true;
      _error = null;
      _recommendation = null;
    });

    try {
      final recommendation = await widget.state.recommendCar(
        useCase: useCase,
        startTime: widget.startTime,
        plannedEndTime: widget.plannedEndTime,
        candidates: _candidates,
        budgetPerDay: budget > 0 ? budget : null,
        passengers: _passengers,
        customerProfile: _customerProfile(widget.customerId),
      );

      if (!mounted) return;
      setState(() => _recommendation = recommendation);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is CarRecommendationException ? e.message : 'Gagal meminta rekomendasi AI. Silakan coba lagi sebentar lagi.';
      });
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _applyVehicle(Vehicle vehicle) {
    widget.onVehicleApplied(vehicle);
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.state.carRecommendationService;
    final isConnected = service.isOnline && SupabaseService().isConnected;
    final hasSession = service.hasSession;
    final canUseAi = isConnected && hasSession;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surfaceInput,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.auto_awesome_rounded, color: AppTheme.primary, size: 16),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Rekomendasi AI',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                    ),
                    const Text(
                      'Cari unit armada ideal untuk kebutuhan penyewa',
                      style: TextStyle(fontSize: 10, color: AppTheme.textMuted),
                    ),
                  ],
                ),
              ),
              if (canUseAi)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppTheme.success.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppTheme.success.withValues(alpha: 0.35)),
                  ),
                  child: const Text('AI', style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: AppTheme.success)),
                ),
            ],
          ),
          const SizedBox(height: 10),

          TextField(
            controller: _useCaseController,
            textCapitalization: TextCapitalization.sentences,
            maxLength: 500,
            style: const TextStyle(fontSize: 12, color: AppTheme.textPrimary),
            decoration: const InputDecoration(
              labelText: 'Kebutuhan penyewa (mis: perjalanan keluarga 5 orang ke Bali, banyak koper)',
              labelStyle: TextStyle(fontSize: 11, color: AppTheme.textMuted),
              hintText: 'Contoh: disewa untuk kegiatan dinas 2 hari dengan muatan barang',
              hintStyle: TextStyle(fontSize: 10, color: AppTheme.textMuted),
              border: OutlineInputBorder(),
              isDense: true,
              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            ),
          ),
          const SizedBox(height: 8),

          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _useCaseChips.map((chip) {
              return TextButton(
                onPressed: () {
                  _useCaseController.text = chip;
                },
                style: TextButton.styleFrom(
                  foregroundColor: AppTheme.primaryLight,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                ),
                child: Text(chip, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
              );
            }).toList(),
          ),
          const SizedBox(height: 10),

          Row(
            children: [
              const Text('Penumpang:', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.textSecondary)),
              IconButton(
                onPressed: () {
                  if (_passengers > 1) {
                    setState(() => _passengers--);
                  }
                },
                icon: const Icon(Icons.remove_rounded, size: 14, color: AppTheme.textMuted),
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                padding: EdgeInsets.zero,
                splashRadius: 12,
              ),
              Text('$_passengers', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppTheme.textPrimary)),
              IconButton(
                onPressed: () {
                  if (_passengers < 9) {
                    setState(() => _passengers++);
                  }
                },
                icon: const Icon(Icons.add_rounded, size: 14, color: AppTheme.textMuted),
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                padding: EdgeInsets.zero,
                splashRadius: 12,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _budgetController,
                  keyboardType: TextInputType.number,
                  style: const TextStyle(fontSize: 12, color: AppTheme.textPrimary),
                  decoration: const InputDecoration(
                    labelText: 'Budget per hari (Rp)',
                    labelStyle: TextStyle(fontSize: 10, color: AppTheme.textMuted),
                    border: OutlineInputBorder(),
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: (canUseAi && !_isLoading) ? _runRecommendation : null,
              icon: _isLoading
                  ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.auto_awesome_rounded, size: 16),
              label: Text(_isLoading ? 'Mengetik keputusan AI...' : 'Rekomendasi Mobil AI'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
          if (!isConnected) ...[
            const SizedBox(height: 8),
            const Text(
              'Rekomendasi AI memerlukan koneksi internet untuk diproses.',
              style: TextStyle(fontSize: 10, color: AppTheme.textMuted),
            ),
          ] else if (!hasSession) ...[
            const SizedBox(height: 8),
            const Text(
              'Rekomendasi AI memerlukan login Google agar server dapat memverifikasi akun Anda.',
              style: TextStyle(fontSize: 10, color: AppTheme.textMuted),
            ),
          ],

          if (_error != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.danger.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppTheme.danger.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.error_outline_rounded, color: AppTheme.danger, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _error!,
                      style: const TextStyle(fontSize: 11, color: Color(0xFFFCA5A5), fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
          ],

          if (_recommendation != null && _recommendation!.recommended != null) ...[
            const SizedBox(height: 12),
            Builder(builder: (context) {
              final recommendation = _recommendation!;
              final recommended = recommendation.recommended!;
              final recommendedVehicle = widget.state.vehicles.where((v) => v.id == recommended.vehicleId).firstOrNull;

              return Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppTheme.primary.withValues(alpha: 0.3)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.stars_rounded, color: AppTheme.primary, size: 16),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Rekomendasi Terbaik',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppTheme.success.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: AppTheme.success.withValues(alpha: 0.35)),
                          ),
                          child: Text(
                            '${(recommended.matchScore * 100).toStringAsFixed(0)}% Cocok',
                            style: const TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: AppTheme.success),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(recommended.displayName, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppTheme.textPrimary)),
                    const SizedBox(height: 2),
                    Text(
                      '${vehicleCategoryLabel(recommended.category)} • ${recommended.transmission} • ${recommended.fuelType}',
                      style: const TextStyle(fontSize: 10, color: AppTheme.textSecondary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Tarif: ${_currencyFormat.format(recommended.dailyRate)}/hari',
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.primary),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      recommended.summary,
                      style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                    ),
                    if (recommended.reasons.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      ...recommended.reasons.map(
                        (reason) => Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(Icons.check_rounded, size: 12, color: AppTheme.success),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(reason, style: const TextStyle(fontSize: 10, color: AppTheme.textSecondary)),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (recommended.cautions.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      ...recommended.cautions.map(
                        (caution) => Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(Icons.warning_rounded, size: 12, color: AppTheme.warning),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(caution, style: const TextStyle(fontSize: 10, color: AppTheme.warning)),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    if (recommendedVehicle != null)
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: () => _applyVehicle(recommendedVehicle),
                          icon: const Icon(Icons.check_rounded, size: 14),
                          label: const Text('Pakai Unit Ini', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.primary,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            }),
          ],

          if (_recommendation != null && _recommendation!.alternatives.isNotEmpty) ...[
            const SizedBox(height: 10),
            ..._recommendation!.alternatives.map(
              (alt) => Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceCard,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppTheme.border),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${alt.brand} ${alt.model} (${alt.plateNumber})', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                          const SizedBox(height: 2),
                          Text(alt.why ?? 'Alternatif yang disarankan AI.', style: const TextStyle(fontSize: 10, color: AppTheme.textMuted)),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        final vehicle = widget.state.vehicles.where((v) => v.id == alt.vehicleId).firstOrNull;
                        if (vehicle != null) _applyVehicle(vehicle);
                      },
                      child: const Text('Pakai', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.primaryLight)),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
