import 'package:flutter/material.dart';

import '../providers/app_state.dart';
import '../theme/app_theme.dart';
import '../widgets/sync_and_privacy_dialog.dart';

/// Thin banner shown while offline or while local changes are waiting to sync.
class OfflineBanner extends StatelessWidget {
  final AppState state;

  const OfflineBanner({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final isOffline = !state.isOnline;
    final pending = state.pendingSyncCount;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: BoxDecoration(
        color: AppTheme.warning.withValues(alpha: 0.14),
        border: Border(
          bottom: BorderSide(color: AppTheme.warning.withValues(alpha: 0.35)),
        ),
      ),
      child: Row(
        children: [
          Icon(
            isOffline ? Icons.cloud_off_rounded : Icons.cloud_upload_rounded,
            size: 15,
            color: AppTheme.warning,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              isOffline
                  ? 'Mode Offline-First (Cache Lokal): Perubahan di garasi/parkir tersimpan aman${pending > 0 ? ' ($pending antrean sync)' : ''}.'
                  : '$pending perubahan lokal menunggu sinkronisasi otomatis ke Supabase.',
              style: const TextStyle(
                fontSize: 11,
                color: AppTheme.textPrimary,
                fontWeight: FontWeight.w600,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: AppTheme.warning,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => showSyncAndPrivacyDialog(context, state),
            child: const Text(
              'Kelola',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }
}
