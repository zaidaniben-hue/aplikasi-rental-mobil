import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/models.dart';
import '../providers/app_state.dart';
import '../theme/app_theme.dart';

/// Workshop / maintenance queue panel: active fleet alerts queue plus the
/// workshop status summary, stacked responsively or side-by-side.
class MaintenanceQueuePanel extends StatelessWidget {
  const MaintenanceQueuePanel({
    super.key,
    required this.state,
    required this.redAlerts,
    required this.yellowAlerts,
    required this.isMobile,
  });

  final AppState state;
  final List<Map<String, dynamic>> redAlerts;
  final List<Map<String, dynamic>> yellowAlerts;
  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    final allAlerts = [...redAlerts, ...yellowAlerts];

    final queueWidget = Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Expanded(
                child: Row(
                  children: [
                    Icon(Icons.handyman_rounded, size: 18, color: AppTheme.warning),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Prioritas Servis & Bengkel Armada',
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: AppTheme.textPrimary),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              TextButton(
                onPressed: () => state.setTabIndex(0),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  visualDensity: VisualDensity.compact,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(isMobile ? 'Jadwal Servis' : 'Buka Jadwal Servis Lengkap', style: const TextStyle(fontSize: 12)),
                    const SizedBox(width: 4),
                    const Icon(Icons.arrow_forward_rounded, size: 14),
                  ],
                ),
              ),
            ],
          ),
          const Divider(height: 16),
          if (allAlerts.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 36),
              child: Center(
                child: Column(
                  children: [
                    Icon(Icons.check_circle_outline_rounded, size: 42, color: AppTheme.success.withValues(alpha: 0.6)),
                    const SizedBox(height: 10),
                    const Text('Semua mesin armada saat ini dalam kondisi prima & aman jalan!', style: TextStyle(color: AppTheme.textMuted, fontSize: 13)),
                  ],
                ),
              ),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: allAlerts.length,
              separatorBuilder: (_, _) => const Divider(height: 14),
              itemBuilder: (context, idx) {
                final item = allAlerts[idx];
                final Vehicle v = item['vehicle'];
                final MaintenanceAlert a = item['alert'];
                final isRed = a.level == HealthLevel.merah;
                final color = isRed ? AppTheme.danger : AppTheme.warning;

                return Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceInput,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: color.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(isRed ? Icons.cancel_rounded : Icons.warning_rounded, color: color, size: 20),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  v.plateNumber,
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontFamily: 'monospace', fontSize: 13, color: AppTheme.textPrimary),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    v.displayName,
                                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12, color: AppTheme.textSecondary),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Pekerjaan: ${a.serviceType} • Odometer: ${NumberFormat('#,###').format(v.odometerCurrent)} km',
                              style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              isRed
                                  ? 'STATUS: JATUH TEMPO (${a.kmRemaining != null ? 'Terlewati ${a.kmRemaining!.abs()} km' : ''}) • Kunci Unit'
                                  : 'STATUS: SIAGA SERVIS (${a.kmRemaining != null ? 'Sisa ${a.kmRemaining} km' : ''})',
                              style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: color),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: color,
                          foregroundColor: Colors.white,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                        ),
                        onPressed: () => state.setTabIndex(0),
                        child: const Text('Kerjakan', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );

    final mechanicTipsWidget = Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.build_rounded, size: 18, color: AppTheme.warning),
              SizedBox(width: 8),
              Text(
                'Status Bengkel & Armada',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: AppTheme.textPrimary),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _statRow('Unit Harus Servis', '${redAlerts.length} Mobil', Icons.dangerous_rounded),
          _statRow('Mendekati Batas', '${yellowAlerts.length} Mobil', Icons.warning_amber_rounded),
          _statRow('Sedang Dikerjakan', '${state.vehicles.where((v) => v.status == VehicleStatus.perawatan).length} Mobil', Icons.construction_rounded),
          _statRow('Kondisi Prima Siap Jalan', '${(state.vehicles.length - redAlerts.length - yellowAlerts.length).clamp(0, 999)} Mobil', Icons.thumb_up_alt_rounded),
          const Divider(height: 20),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppTheme.surfaceInput,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppTheme.border),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.info_outline_rounded, size: 14, color: AppTheme.primary),
                    SizedBox(width: 6),
                    Text('Pedoman Mekanik', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.primary)),
                  ],
                ),
                SizedBox(height: 4),
                Text(
                  'Unit berstatus Merah otomatis dikunci dari sistem sewa sampai mekanik menyelesaikan servis dan memulihkannya ke Tersedia.',
                  style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    if (isMobile) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          queueWidget,
          const SizedBox(height: 14),
          mechanicTipsWidget,
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 6, child: queueWidget),
        const SizedBox(width: 14),
        Expanded(flex: 3, child: mechanicTipsWidget),
      ],
    );
  }

  Widget _statRow(String label, String value, IconData icon, {bool isAmount = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Icon(icon, size: 16, color: AppTheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: isAmount ? AppTheme.success : AppTheme.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
