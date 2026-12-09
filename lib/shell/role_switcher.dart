import 'package:flutter/material.dart';

import '../models/models.dart';
import '../providers/app_state.dart';
import '../theme/app_theme.dart';
import 'manager_pin_dialog.dart';

/// The three-persona selector. It is a UI view mode only: every account owns
/// its data, so switching never changes server permissions.
///
/// The Manajer persona is additionally protected by a PIN (see
/// [ManagerAccess]) so a Kasir/Mekanik session cannot open the manager tabs.
class RoleSwitcher extends StatelessWidget {
  final AppState state;

  const RoleSwitcher({super.key, required this.state});

  Future<void> _selectRole(BuildContext context, UserRole role) async {
    String? pin;
    if (role == UserRole.manager) {
      pin = await showManagerPinDialog(context);
      if (pin == null) return;
    }

    final ok = await state.switchActiveRole(role, managerPin: pin);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('PIN Manajer tidak valid.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget roleChip(UserRole role, String label, IconData icon) {
      final isSelected = state.currentRole == role;
      final isLocked = role == UserRole.manager && !isSelected;
      return Expanded(
        child: InkWell(
          onTap: () => _selectRole(context, role),
          borderRadius: BorderRadius.circular(8),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
            decoration: BoxDecoration(
              color: isSelected ? AppTheme.primary : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 14,
                  color: isSelected ? Colors.white : AppTheme.textMuted,
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isLocked) ...[
                      Icon(
                        Icons.lock_outline,
                        size: 9,
                        color: isSelected ? Colors.white : AppTheme.textMuted,
                      ),
                      const SizedBox(width: 2),
                    ],
                    Flexible(
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                          color: isSelected ? Colors.white : AppTheme.textMuted,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(left: 4, bottom: 4),
            child: Text(
              'MODE TAMPILAN:',
              style: TextStyle(
                color: AppTheme.textMuted,
                fontSize: 9,
                fontWeight: FontWeight.bold,
                letterSpacing: 0.5,
              ),
            ),
          ),
          Row(
            children: [
              roleChip(UserRole.frontDesk, 'Kasir', Icons.badge_outlined),
              const SizedBox(width: 4),
              roleChip(UserRole.mechanic, 'Mekanik', Icons.handyman_rounded),
              const SizedBox(width: 4),
              roleChip(UserRole.manager, 'Manajer', Icons.shield_outlined),
            ],
          ),
        ],
      ),
    );
  }
}
