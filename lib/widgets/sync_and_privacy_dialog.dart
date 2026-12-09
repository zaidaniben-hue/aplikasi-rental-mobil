import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../models/models.dart';
import '../providers/app_state.dart';
import '../services/manager_access.dart';
import '../services/privacy_security_service.dart';
import '../theme/app_theme.dart';

void showSyncAndPrivacyDialog(BuildContext context, AppState state, {int initialTab = 0}) {
  showDialog(
    context: context,
    builder: (ctx) => ChangeNotifierProvider<AppState>.value(
      value: state,
      child: _SyncAndPrivacyDialog(initialTab: initialTab),
    ),
  );
}

class _SyncAndPrivacyDialog extends StatefulWidget {
  final int initialTab;
  const _SyncAndPrivacyDialog({required this.initialTab});

  @override
  State<_SyncAndPrivacyDialog> createState() => _SyncAndPrivacyDialogState();
}

class _SyncAndPrivacyDialogState extends State<_SyncAndPrivacyDialog> {
  final Set<String> _revealedCustomerIds = {};

  // Manajer PIN tab (only rendered while the Manajer persona is active).
  final _currentPinController = TextEditingController();
  final _newPinController = TextEditingController();
  final _confirmPinController = TextEditingController();
  String? _pinError;
  bool _savingPin = false;

  @override
  void dispose() {
    _currentPinController.dispose();
    _newPinController.dispose();
    _confirmPinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final df = DateFormat('dd MMM yyyy, HH:mm:ss');
    final isManager = state.currentRole == UserRole.manager;
    final tabCount = isManager ? 3 : 2;

    return AlertDialog(
      backgroundColor: AppTheme.surfaceCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppTheme.border),
      ),
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 16, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppTheme.primary.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.security_rounded, color: AppTheme.primaryLight, size: 20),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Offline-First Sync & Privasi Data',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                ),
                Text(
                  'Cache Lokal Garasi • Enkripsi PII • Kontrol Akses & Retensi UU PDP',
                  style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded, color: AppTheme.textMuted),
          ),
        ],
      ),
      content: SizedBox(
        width: 560,
        height: 440,
        child: DefaultTabController(
          initialIndex: widget.initialTab,
          length: tabCount,
          child: Column(
            children: [
              Container(
                decoration: BoxDecoration(
                  color: AppTheme.surfaceInput,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppTheme.border),
                ),
                child: TabBar(
                  indicatorColor: AppTheme.primary,
                  labelColor: AppTheme.primaryLight,
                  unselectedLabelColor: AppTheme.textMuted,
                  labelStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                  tabs: [
                    const Tab(icon: Icon(Icons.cloud_sync_rounded, size: 16), text: 'Offline-First & Sync'),
                    const Tab(icon: Icon(Icons.verified_user_outlined, size: 16), text: 'Keamanan NIK/KTP/SIM'),
                    if (isManager)
                      const Tab(icon: Icon(Icons.pin_outlined, size: 16), text: 'PIN Manajer'),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: TabBarView(
                  children: [
                    _buildOfflineSyncTab(context, state, df),
                    _buildPrivacyRetentionTab(context, state, df),
                    if (isManager) _buildManagerPinTab(context, state),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildOfflineSyncTab(BuildContext context, AppState state, DateFormat df) {
    final isOnline = state.isOnline;

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: (isOnline ? AppTheme.success : AppTheme.warning).withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: (isOnline ? AppTheme.success : AppTheme.warning).withValues(alpha: 0.35)),
            ),
            child: Row(
              children: [
                Icon(
                  isOnline ? Icons.cloud_done_rounded : Icons.cloud_off_rounded,
                  color: isOnline ? AppTheme.success : AppTheme.warning,
                  size: 22,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isOnline ? 'Koneksi Daring Aktif' : 'Mode Offline-First Aktif (Cache Lokal)',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: isOnline ? AppTheme.success : AppTheme.warning,
                        ),
                      ),
                      Text(
                        isOnline
                            ? 'Perubahan langsung tersimpan ke cache lokal & disinkronkan ke Supabase.'
                            : 'Serah-terima & cek mekanik tetap berjalan di area minim sinyal. Antrean akan terkirim otomatis saat daring.',
                        style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: AppTheme.surfaceInput,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.border),
            ),
            child: Material(
              color: AppTheme.surfaceInput,
              child: SwitchListTile(
                dense: true,
                activeThumbColor: AppTheme.warning,
                title: const Text(
                  'Mode Garasi / Parkir Tertutup (Paksa Offline)',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                ),
                subtitle: const Text(
                  'Simpan transaksi ke cache lokal terlebih dahulu; nonaktifkan untuk memicu sinkronisasi otomatis.',
                  style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                ),
                value: state.isOfflineModeForced,
                onChanged: (val) => state.setOfflineModeForced(val),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _statBox(
                  'Terakhir Di-cache',
                  state.lastCachedAt != null ? df.format(state.lastCachedAt!) : 'Belum ada',
                  Icons.sd_storage_outlined,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _statBox(
                  'Terakhir Sinkron',
                  state.lastSyncTime != null ? df.format(state.lastSyncTime!) : 'Belum sinkron',
                  Icons.sync_rounded,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Antrean Sinkronisasi Tertunda (${state.pendingSyncCount})',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                ),
                onPressed: state.isSyncing ? null : () => state.checkConnectivityAndSync(),
                icon: state.isSyncing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.sync_rounded, size: 15),
                label: Text(state.isSyncing ? 'Menyinkronkan...' : 'Sinkronkan Sekarang', style: const TextStyle(fontSize: 11)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (state.failedSyncCount > 0)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.danger.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppTheme.danger.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.error_outline_rounded, size: 16, color: AppTheme.danger),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${state.failedSyncCount} item gagal permanen dan tidak dicoba ulang otomatis.',
                      style: const TextStyle(fontSize: 11, color: AppTheme.textPrimary),
                    ),
                  ),
                  TextButton(
                    onPressed: () => state.clearFailedSyncOperations(),
                    child: const Text('Hapus', style: TextStyle(fontSize: 11, color: AppTheme.danger)),
                  ),
                ],
              ),
            ),
          if (state.pendingSyncQueue.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppTheme.surfaceInput,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.border),
              ),
              child: const Text(
                'Semua transaksi, inspeksi fisik, dan log perawatan sudah tersinkronisasi.',
                style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
              ),
            )
          else
            ...state.pendingSyncQueue.map(
              (op) => Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceInput,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: (op.isDeadLetter ? AppTheme.danger : AppTheme.warning)
                        .withValues(alpha: 0.35),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      op.isDeadLetter ? Icons.error_outline_rounded : Icons.schedule_send_rounded,
                      size: 16,
                      color: op.isDeadLetter ? AppTheme.danger : AppTheme.warning,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(op.type.label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                          Text(
                            'Antre: ${df.format(op.createdAt)}${op.retryCount > 0 ? ' • Percobaan: ${op.retryCount}' : ''}',
                            style: const TextStyle(fontSize: 10, color: AppTheme.textMuted),
                          ),
                          if (op.lastError != null)
                            Text(
                              op.lastError!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10,
                                color: op.isDeadLetter ? AppTheme.danger : AppTheme.textMuted,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (op.isDeadLetter)
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton(
                            onPressed: () => state.retryFailedSyncOperation(op),
                            child: const Text(
                              'Coba Lagi',
                              style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.warning),
                            ),
                          ),
                          TextButton(
                            onPressed: () => state.discardSyncOperation(op),
                            child: const Text(
                              'Buang',
                              style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.danger),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPrivacyRetentionTab(BuildContext context, AppState state, DateFormat df) {
    final canView = state.canViewCustomerPii;
    final canManage = state.canManageRetention;

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.primary.withValues(alpha: 0.35)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Kontrol Perlindungan Data Pribadi (NIK / KTP / SIM)',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.primaryLight),
                ),
                const SizedBox(height: 6),
                _policyLine(
                  Icons.enhanced_encryption_rounded,
                  'Enkripsi Penyimpanan: AES-256 (pgcrypto Supabase) & AES-256-GCM pada cache lokal.',
                ),
                _policyLine(
                  Icons.admin_panel_settings_outlined,
                  'Mode Tampilan (${state.currentRole.label}): ${canView ? "NIK/SIM ditampilkan tersamarkan secara default" : "NIK/SIM disamarkan di UI; akun ini tetap pemilik data"}',
                ),
                _policyLine(
                  Icons.auto_delete_outlined,
                  'Kebijakan Retensi: ${PrivacySecurityService.defaultRetentionDays} hari pasca-sewa (${state.expiredRetentionCount} kedaluwarsa, ${state.anonymizedCustomerCount} teranonim).',
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Daftar Data Identitas Penyewa',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
              ),
              if (canManage)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.warning,
                    side: const BorderSide(color: AppTheme.warning),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  ),
                  icon: const Icon(Icons.cleaning_services_rounded, size: 14),
                  label: const Text('Jalankan Retensi Kedaluwarsa', style: TextStyle(fontSize: 11)),
                  onPressed: () {
                    final count = state.purgeExpiredCustomerPii();
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          count > 0
                              ? '$count profil penyewa kedaluwarsa telah dianonimkan sesuai kebijakan retensi.'
                              : 'Tidak ada data PII kedaluwarsa yang siap dianonimkan saat ini.',
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          ...state.customers.map((customer) {
            final revealed = _revealedCustomerIds.contains(customer.id);
            final nikDisplay = PrivacySecurityService.formatNikForRole(customer, state.currentRole, revealed: revealed);
            final simDisplay = PrivacySecurityService.formatSimForRole(customer, state.currentRole, revealed: revealed);
            final isExpired = PrivacySecurityService.isRetentionExpired(customer);

            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.surfaceInput,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: customer.isPiiAnonymized
                      ? AppTheme.border
                      : (isExpired ? AppTheme.warning.withValues(alpha: 0.5) : AppTheme.border),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                customer.fullName,
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (customer.isPiiAnonymized)
                              _chip('TERANONIM', AppTheme.textMuted)
                            else if (isExpired)
                              _chip('RETENSI HABIS', AppTheme.warning),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'NIK: $nikDisplay • SIM: $simDisplay',
                          style: const TextStyle(fontSize: 11, fontFamily: 'monospace', color: AppTheme.textSecondary),
                        ),
                        if (customer.retentionExpiresAt != null && !customer.isPiiAnonymized)
                          Text(
                            'Batas retensi: ${df.format(customer.retentionExpiresAt!)}',
                            style: const TextStyle(fontSize: 10, color: AppTheme.textMuted),
                          ),
                      ],
                    ),
                  ),
                  if (canView && !customer.isPiiAnonymized)
                    IconButton(
                      tooltip: revealed ? 'Sembunyikan NIK/SIM' : 'Tampilkan NIK/SIM Penuh',
                      icon: Icon(
                        revealed ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                        size: 18,
                        color: AppTheme.primaryLight,
                      ),
                      onPressed: () {
                        setState(() {
                          if (revealed) {
                            _revealedCustomerIds.remove(customer.id);
                          } else {
                            _revealedCustomerIds.add(customer.id);
                          }
                        });
                      },
                    ),
                  if (canManage && !customer.isPiiAnonymized)
                    IconButton(
                      tooltip: 'Anonimkan PII (UU PDP)',
                      icon: const Icon(Icons.person_off_outlined, size: 18, color: AppTheme.danger),
                      onPressed: () {
                        final err = state.anonymizeCustomerPii(customer.id);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            backgroundColor: err != null ? AppTheme.danger : AppTheme.success,
                            content: Text(err ?? 'Identitas NIK/SIM ${customer.fullName} berhasil dianonimkan.'),
                          ),
                        );
                      },
                    ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Manajer PIN tab (visible only while the Manajer persona is active)
  // ---------------------------------------------------------------------------

  Widget _pinField(TextEditingController controller, String label) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
        const SizedBox(height: 4),
        TextField(
          controller: controller,
          obscureText: true,
          style: const TextStyle(fontSize: 13, letterSpacing: 2, color: AppTheme.textPrimary),
          decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor: AppTheme.surfaceInput,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: AppTheme.border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: AppTheme.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: AppTheme.primary),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _saveManagerPin(AppState state) async {
    setState(() {
      _savingPin = true;
      _pinError = null;
    });

    final error = await state.changeManagerPin(
      currentPin: _currentPinController.text,
      newPin: _newPinController.text,
      confirmPin: _confirmPinController.text,
    );

    if (!mounted) return;
    setState(() => _savingPin = false);

    if (error != null) {
      setState(() => _pinError = error);
      return;
    }

    _currentPinController.clear();
    _newPinController.clear();
    _confirmPinController.clear();

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        backgroundColor: AppTheme.success,
        content: Text('PIN Manajer berhasil diperbarui dan langsung berlaku.'),
      ),
    );
  }

  Widget _buildManagerPinTab(BuildContext context, AppState state) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.primary.withValues(alpha: 0.35)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'PIN untuk Mode Tampilan Manajer',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.primaryLight),
                ),
                const SizedBox(height: 6),
                _policyLine(
                  Icons.shield_outlined,
                  'PIN diminta setiap kali masuk ke tab Manajer (laporan, retensi PII, pengaturan armada).',
                ),
                _policyLine(
                  Icons.password_outlined,
                  ManagerAccess.hasCustomPin
                      ? 'Status: PIN kustom aktif. Hanya hash-nya yang disimpan (Supabase + perangkat ini).'
                      : 'Status: masih memakai PIN bawaan build. Ganti sekarang agar PIN default tidak dipakai.',
                ),
                _policyLine(
                  Icons.devices_outlined,
                  'Berlaku di semua perangkat yang masuk dengan akun ini. Saat offline, perubahan tetap aktif '
                  'di perangkat ini dan dikirim ke server pada sinkronisasi berikutnya.',
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _pinField(_currentPinController, 'PIN Saat Ini'),
          const SizedBox(height: 8),
          _pinField(_newPinController, 'PIN Baru (min. ${ManagerAccess.minLength} karakter)'),
          const SizedBox(height: 8),
          _pinField(_confirmPinController, 'Ulangi PIN Baru'),
          if (_pinError != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Icons.error_outline, size: 14, color: AppTheme.danger),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(_pinError!, style: const TextStyle(fontSize: 11, color: AppTheme.danger)),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: AppTheme.primaryLight,
              side: const BorderSide(color: AppTheme.primary),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            ),
            icon: _savingPin
                ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.5))
                : const Icon(Icons.save_outlined, size: 14),
            label: Text(_savingPin ? 'Menyimpan...' : 'Simpan PIN', style: const TextStyle(fontSize: 11)),
            onPressed: _savingPin ? null : () => _saveManagerPin(state),
          ),
        ],
      ),
    );
  }

  Widget _statBox(String title, String value, IconData icon) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.surfaceInput,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.border),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: AppTheme.primaryLight),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 10, color: AppTheme.textMuted)),
                Text(value, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.textPrimary), overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _policyLine(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 14, color: AppTheme.primaryLight),
          const SizedBox(width: 6),
          Expanded(
            child: Text(text, style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary)),
          ),
        ],
      ),
    );
  }

  Widget _chip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(label, style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: color)),
    );
  }
}
