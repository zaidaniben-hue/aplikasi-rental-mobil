import 'package:flutter/material.dart';

import '../models/models.dart';
import '../providers/app_state.dart';
import '../theme/app_theme.dart';

/// The three-persona selector. It is a UI view mode only: every account owns
/// its data, so switching never changes server permissions.
class RoleSwitcher extends StatelessWidget {
  final AppState state;

  const RoleSwitcher({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    Widget roleChip(UserRole role, String label, IconData icon) {
      final isSelected = state.currentRole == role;
      return Expanded(
        child: InkWell(
          onTap: () => state.switchActiveRole(role),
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
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                    color: isSelected ? Colors.white : AppTheme.textMuted,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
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
