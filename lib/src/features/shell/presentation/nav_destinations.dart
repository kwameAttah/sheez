import 'package:flutter/material.dart';

import '../../../models/enums.dart';

/// A primary navigation destination shown in the rail / bottom bar / drawer.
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

/// Core destinations — shown in the mobile bottom bar and at the top of the rail.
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
  ),
];

/// Secondary destinations — shown in the rail and the "More" drawer on phones.
/// Later phases append here (kitchen, delivery, finance, reports, users…).
const secondaryDestinations = <NavDestination>[
  NavDestination(
    label: 'Kitchen Display',
    path: '/kds',
    icon: Icons.monitor_outlined,
    selectedIcon: Icons.monitor_rounded,
  ),
  NavDestination(
    label: 'Tables',
    path: '/tables',
    icon: Icons.table_restaurant_outlined,
    selectedIcon: Icons.table_restaurant_rounded,
  ),
  NavDestination(
    label: 'Delivery',
    path: '/delivery',
    icon: Icons.delivery_dining_outlined,
    selectedIcon: Icons.delivery_dining_rounded,
  ),
  NavDestination(
    label: 'Customers',
    path: '/customers',
    icon: Icons.people_outline_rounded,
    selectedIcon: Icons.people_rounded,
  ),
  NavDestination(
    label: 'Categories',
    path: '/categories',
    icon: Icons.category_outlined,
    selectedIcon: Icons.category_rounded,
    roles: [UserRole.admin, UserRole.manager],
  ),
  NavDestination(
    label: 'Inventory',
    path: '/inventory',
    icon: Icons.warehouse_outlined,
    selectedIcon: Icons.warehouse_rounded,
    roles: [UserRole.admin, UserRole.manager],
  ),
  NavDestination(
    label: 'Media',
    path: '/media',
    icon: Icons.photo_library_outlined,
    selectedIcon: Icons.photo_library_rounded,
    roles: [UserRole.admin, UserRole.manager],
  ),
  NavDestination(
    label: 'Kitchen',
    path: '/kitchen',
    icon: Icons.soup_kitchen_outlined,
    selectedIcon: Icons.soup_kitchen_rounded,
    roles: [UserRole.admin, UserRole.manager],
  ),
  NavDestination(
    label: 'Finance',
    path: '/finance',
    icon: Icons.account_balance_outlined,
    selectedIcon: Icons.account_balance_rounded,
    roles: [UserRole.admin, UserRole.manager],
  ),
  NavDestination(
    label: 'Reports',
    path: '/reports',
    icon: Icons.bar_chart_outlined,
    selectedIcon: Icons.bar_chart_rounded,
    roles: [UserRole.admin, UserRole.manager],
  ),
  NavDestination(
    label: 'Coupons',
    path: '/coupons',
    icon: Icons.local_offer_outlined,
    selectedIcon: Icons.local_offer_rounded,
    roles: [UserRole.admin, UserRole.manager],
  ),
  NavDestination(
    label: 'SMS',
    path: '/sms',
    icon: Icons.sms_outlined,
    selectedIcon: Icons.sms_rounded,
    roles: [UserRole.admin, UserRole.manager],
  ),
  NavDestination(
    label: 'Gift packages',
    path: '/gifts',
    icon: Icons.card_giftcard_outlined,
    selectedIcon: Icons.card_giftcard_rounded,
    roles: [UserRole.admin, UserRole.manager],
  ),
  NavDestination(
    label: 'Feedback',
    path: '/feedback',
    icon: Icons.rate_review_outlined,
    selectedIcon: Icons.rate_review_rounded,
    roles: [UserRole.admin, UserRole.manager],
  ),
  NavDestination(
    label: 'Online store',
    path: '/public-links',
    icon: Icons.public_outlined,
    selectedIcon: Icons.public_rounded,
    roles: [UserRole.admin, UserRole.manager],
  ),
  NavDestination(
    label: 'Roles',
    path: '/roles',
    icon: Icons.admin_panel_settings_outlined,
    selectedIcon: Icons.admin_panel_settings_rounded,
    roles: [UserRole.admin],
  ),
  NavDestination(
    label: 'Credits',
    path: '/credits',
    icon: Icons.toll_outlined,
    selectedIcon: Icons.toll_rounded,
    roles: [UserRole.admin, UserRole.manager],
  ),
  NavDestination(
    label: 'Users',
    path: '/users',
    icon: Icons.group_outlined,
    selectedIcon: Icons.group_rounded,
    roles: [UserRole.admin],
  ),
  NavDestination(
    label: 'Settings',
    path: '/settings',
    icon: Icons.settings_outlined,
    selectedIcon: Icons.settings_rounded,
    roles: [UserRole.admin, UserRole.manager],
  ),
];

List<NavDestination> allDestinationsFor(UserRole role) => [
      ...primaryDestinations.where((d) => d.visibleFor(role)),
      ...secondaryDestinations.where((d) => d.visibleFor(role)),
    ];
