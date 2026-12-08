import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/models.dart';
import '../providers/app_state.dart';
import '../theme/app_theme.dart';

/// Live operational overview of the 4 on-device machine-learning models
/// (fleet service budget, late-rental risk, customer screening, safety scoring).
class AiIntelligencePulse extends StatelessWidget {
  const AiIntelligencePulse({
    super.key,
    required this.state,
    required this.isMobile,
    required this.currency,
  });

  final AppState state;
  final bool isMobile;
  final NumberFormat currency;

  @override
  Widget build(BuildContext context) {
    // 1. Linear Regression: Total Service Budget
    double totalServiceBudget = 0.0;
    for (var v in state.vehicles) {
      totalServiceBudget += state.getPredictedMaintenanceCost(v);
    }
    final lin = state.mlService.linearRegression;

    // 2. Logistic Regression: High Late Risk Rentals
    int highLateRiskCount = 0;
    final activeRentals = state.rentals.where((r) => r.rentalStatus == 'ACTIVE');
    for (var r in activeRentals) {
      if (state.getPredictedRentalLateProbability(r) > 0.5) highLateRiskCount++;
    }
    final log = state.mlService.logisticRegression;

    // 3. Naive Bayes: Customer Screening Ratio
    int eligibleCount = 0;
    for (var c in state.customers) {
      if (state.getCustomerEligibility(c).bestClass == 'LAYAK SEWA (Aman)') eligibleCount++;
    }
    final eligiblePercent = state.customers.isNotEmpty
        ? ((eligibleCount / state.customers.length) * 100).toStringAsFixed(0)
        : '100';

    // 4. SVM: Fleet Prima vs Kritis
    int primaCount = 0;
    int kritisCount = 0;
    for (var v in state.vehicles) {
      final svm = state.getVehicleSafetyEvaluation(v);
      if (svm.isPositive) {
        primaCount++;
      } else {
        kritisCount++;
      }
    }
    final svm = state.mlService.svmClassifier;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: AppTheme.primary.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(Icons.psychology_rounded, size: 16, color: AppTheme.primaryLight),
                  ),
                  const SizedBox(width: 8),
                  const Flexible(
                    child: Text(
                      'Pusat Intelijen Operasional (4 Model ML)',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: AppTheme.textPrimary),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppTheme.success.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: AppTheme.success.withValues(alpha: 0.3)),
                ),
                child: const Text(
                  'Pure-Dart On-Device ML',
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.success),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // 4 Grid Pulse Cards
          LayoutBuilder(
            builder: (context, constraints) {
              final crossAxisCount = constraints.maxWidth < 650 ? 1 : (constraints.maxWidth < 1100 ? 2 : 4);
              final aspectRatio = crossAxisCount == 1 ? 2.4 : (crossAxisCount == 2 ? 1.7 : 1.8);
              return GridView.count(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisCount: crossAxisCount,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: aspectRatio,
                children: [
                  // Card 1: Linear Regression
                  _aiPulseCard(
                    title: '1. Linear Regression',
                    subtitle: 'Estimasi Servis Armada',
                    value: currency.format(totalServiceBudget),
                    meta: 'Model Fit R²: ${(lin.r2Score * 100).toStringAsFixed(0)}%',
                    color: AppTheme.primary,
                    icon: Icons.show_chart_rounded,
                    actionHint: 'Buka Jadwal Servis →',
                    onTap: () {
                      state.navigateToTab(AppTabType.maintenance);
                    },
                  ),

                  // Card 2: Logistic Regression
                  _aiPulseCard(
                    title: '2. Logistic Regression',
                    subtitle: 'Risiko Telat (Overtime)',
                    value: highLateRiskCount > 0 ? '$highLateRiskCount Sewa Berisiko' : '0 Risiko Tinggi',
                    meta: 'Akurasi Sigmoid: ${(log.accuracy * 100).toStringAsFixed(0)}%',
                    color: highLateRiskCount > 0 ? AppTheme.danger : const Color(0xFFF59E0B),
                    icon: Icons.alt_route_rounded,
                    actionHint: 'Lihat Transaksi Sewa →',
                    onTap: () {
                      state.navigateToTab(AppTabType.rental);
                    },
                  ),

                  // Card 3: Naive Bayes
                  _aiPulseCard(
                    title: '3. Naive Bayes',
                    subtitle: 'Screening Pelanggan',
                    value: '$eligiblePercent% Layak Sewa',
                    meta: '$eligibleCount dari ${state.customers.length} penyewa aman',
                    color: const Color(0xFF10B981),
                    icon: Icons.hub_rounded,
                    actionHint: 'Cek Screening Kasir →',
                    onTap: () {
                      state.navigateToTab(AppTabType.rental);
                    },
                  ),

                  // Card 4: SVM
                  _aiPulseCard(
                    title: '4. Support Vector Machine',
                    subtitle: 'Kelaikan Jalan Armada',
                    value: '$primaCount Prima • $kritisCount Kritis',
                    meta: '${svm.supportVectorCount} Titik Support Vectors',
                    color: kritisCount > 0 ? AppTheme.warning : AppTheme.accentPurple,
                    icon: Icons.shield_outlined,
                    actionHint: 'Buka Kondisi Armada →',
                    onTap: () {
                      state.navigateToTab(AppTabType.fleet);
                    },
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _aiPulseCard({
    required String title,
    required String subtitle,
    required String value,
    required String meta,
    required Color color,
    required IconData icon,
    required String actionHint,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppTheme.surfaceInput,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.25)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Icon(icon, size: 14, color: color),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          title,
                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: color),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    actionHint,
                    style: const TextStyle(fontSize: 10, color: AppTheme.textMuted, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppTheme.textPrimary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(subtitle, style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary)),
              ],
            ),
            Text(meta, style: const TextStyle(fontSize: 10, color: AppTheme.textDim, fontFamily: 'monospace')),
          ],
        ),
      ),
    );
  }
}
