import 'package:flutter/material.dart';

import '../models/models.dart';

/// Helper item for role and user-driven navigation.
class NavItemConfig {
  final AppTabType tabType;
  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final Widget view;
  final int? badgeCount;

  const NavItemConfig({
    required this.tabType,
    required this.label,
    required this.icon,
    required this.selectedIcon,
    required this.view,
    this.badgeCount,
  });
}
