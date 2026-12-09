import 'package:flutter/material.dart';

import '../services/manager_access.dart';
import '../theme/app_theme.dart';

/// Prompts for the Manajer view PIN.
///
/// Returns the entered PIN on success, or null when the dialog is cancelled.
/// The PIN is verified here as well as in `AppState`, so a caller that ignores
/// the dialog still cannot enter the Manajer view.
Future<String?> showManagerPinDialog(BuildContext context) {
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const _ManagerPinDialog(),
  );
}

class _ManagerPinDialog extends StatefulWidget {
  const _ManagerPinDialog();

  @override
  State<_ManagerPinDialog> createState() => _ManagerPinDialogState();
}

class _ManagerPinDialogState extends State<_ManagerPinDialog> {
  final _controller = TextEditingController();
  String? _error;
  bool _revealed = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (ManagerAccess.verify(_controller.text)) {
      Navigator.of(context).pop(_controller.text.trim());
      return;
    }
    setState(() => _error = 'PIN Manajer tidak valid.');
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surfaceCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppTheme.border),
      ),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppTheme.primary.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.lock_outline_rounded, color: AppTheme.primaryLight, size: 20),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'Masuk Mode Manajer',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: AppTheme.textPrimary),
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Tab Manajer (laporan, retensi PII, pengaturan armada) dilindungi PIN. '
            'Masukkan PIN Manajer untuk melanjutkan.',
            style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            autofocus: true,
            obscureText: !_revealed,
            onSubmitted: (_) => _submit(),
            style: const TextStyle(
              fontSize: 14,
              letterSpacing: 3,
              fontWeight: FontWeight.bold,
              color: AppTheme.textPrimary,
            ),
            decoration: InputDecoration(
              isDense: true,
              hintText: 'PIN Manajer',
              hintStyle: const TextStyle(fontSize: 13, letterSpacing: 0, color: AppTheme.textMuted),
              filled: true,
              fillColor: AppTheme.surfaceInput,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: AppTheme.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: AppTheme.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: AppTheme.primary),
              ),
              suffixIcon: IconButton(
                tooltip: _revealed ? 'Sembunyikan PIN' : 'Tampilkan PIN',
                icon: Icon(
                  _revealed ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                  size: 18,
                  color: AppTheme.textMuted,
                ),
                onPressed: () => setState(() => _revealed = !_revealed),
              ),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Icons.error_outline, size: 14, color: AppTheme.danger),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _error!,
                    style: const TextStyle(fontSize: 11, color: AppTheme.danger),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Batal', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.primary,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
          ),
          onPressed: _submit,
          child: const Text('Lanjutkan'),
        ),
      ],
    );
  }
}
