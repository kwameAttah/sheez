import 'package:flutter/material.dart';

import '../../../models/enums.dart';

/// A primary navigation destination shown in the rail / bottom bar.
class NavDestination {
  const NavDestination({
    required this.label,
    required this.path,
    required this.icon,
    required this.selectedIcon,
    this.roles,
  });

  final String label;
  final String path;
  final IconData icon;
  final IconData selectedIcon;

  /// If set, only these roles see the destination. Null = everyone.
  final List<UserRole>? roles;

  bool visibleFor(UserRole role) => roles == null || roles!.contains(role);
}

/// Phase 1 destinations. Later phases append to this list (inventory, kitchen,
/// delivery, finance, reports, settings, …) — see the roadmap in README.
const primaryDestinations = <NavDestination>[
  NavDestination(
    label: 'Dashboard',
    path: '/dashboard',
    icon: Icons.dashboard_outlined,
    selectedIcon: Icons.dashboard_rounded,
  ),
  NavDestination(
    label: 'POS',
    path: '/pos',
    icon: Icons.point_of_sale_outlined,
    selectedIcon: Icons.point_of_sale_rounded,
  ),
  NavDestination(
    label: 'Sales',
    path: '/sales',
    icon: Icons.receipt_long_outlined,
    selectedIcon: Icons.receipt_long_rounded,
  ),
  NavDestination(
    label: 'Products',
    path: '/products',
    icon: Icons.inventory_2_outlined,
    selectedIcon: Icons.inventory_2_rounded,
    roles: [UserRole.admin, UserRole.manager, UserRole.cashier],
  ),
];
