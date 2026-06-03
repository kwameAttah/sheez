import 'package:flutter/material.dart';

import '../../../models/enums.dart';

/// A primary navigation destination shown in the rail / bottom bar / drawer.
class NavDestination {
  const NavDestination({
    required this.label,
    required this.path,
    required this.icon,
    required this.selectedIcon,
    this.permission,
    this.roles,
  });

  final String label;
  final String path;
  final IconData icon;
  final IconData selectedIcon;

  /// Atomic privilege key required to see this destination (e.g.
  /// `products.view`). The RBAC registry defines these per feature. ADMIN
  /// always passes; everyone else must hold the key. Null = no gate.
  final String? permission;

  /// Optional extra role restriction (used where access is role-based rather
  /// than a feature permission, e.g. the Roles editor is admins-only).
  final List<UserRole>? roles;

  /// Visible if the user is an ADMIN (full access), or holds the required
  /// [permission] (when set) and passes any [roles] restriction.
  bool visibleFor(UserRole role, Set<String> permissions) {
    if (role == UserRole.admin) return true; // admin sees everything
    if (roles != null && !roles!.contains(role)) return false;
    if (permission != null && !permissions.contains(permission!)) return false;
    return true;
  }
}

/// Core destinations — shown in the mobile bottom bar and at the top of the rail.
const primaryDestinations = <NavDestination>[
  NavDestination(
    label: 'Dashboard',
    path: '/dashboard',
    icon: Icons.dashboard_outlined,
    selectedIcon: Icons.dashboard_rounded,
    permission: 'dashboard.view',
  ),
  NavDestination(
    label: 'POS',
    path: '/pos',
    icon: Icons.point_of_sale_outlined,
    selectedIcon: Icons.point_of_sale_rounded,
    permission: 'pos.access',
  ),
  NavDestination(
    label: 'Sales',
    path: '/sales',
    icon: Icons.receipt_long_outlined,
    selectedIcon: Icons.receipt_long_rounded,
    permission: 'sales.view',
  ),
  NavDestination(
    label: 'Products',
    path: '/products',
    icon: Icons.inventory_2_outlined,
    selectedIcon: Icons.inventory_2_rounded,
    permission: 'products.view',
  ),
];

/// Secondary destinations — shown in the rail and the "More" drawer on phones.
const secondaryDestinations = <NavDestination>[
  NavDestination(
    label: 'Kitchen Display',
    path: '/kds',
    icon: Icons.monitor_outlined,
    selectedIcon: Icons.monitor_rounded,
    permission: 'kds.access',
  ),
  NavDestination(
    label: 'Tables',
    path: '/tables',
    icon: Icons.table_restaurant_outlined,
    selectedIcon: Icons.table_restaurant_rounded,
    permission: 'pos.access',
  ),
  NavDestination(
    label: 'Delivery',
    path: '/delivery',
    icon: Icons.delivery_dining_outlined,
    selectedIcon: Icons.delivery_dining_rounded,
    permission: 'delivery.view',
  ),
  NavDestination(
    label: 'Customers',
    path: '/customers',
    icon: Icons.people_outline_rounded,
    selectedIcon: Icons.people_rounded,
    permission: 'customers.view',
  ),
  NavDestination(
    label: 'Categories',
    path: '/categories',
    icon: Icons.category_outlined,
    selectedIcon: Icons.category_rounded,
    permission: 'products.view',
  ),
  NavDestination(
    label: 'Inventory',
    path: '/inventory',
    icon: Icons.warehouse_outlined,
    selectedIcon: Icons.warehouse_rounded,
    permission: 'inventory.view',
  ),
  NavDestination(
    label: 'Media',
    path: '/media',
    icon: Icons.photo_library_outlined,
    selectedIcon: Icons.photo_library_rounded,
    permission: 'media.view',
  ),
  NavDestination(
    label: 'Kitchen',
    path: '/kitchen',
    icon: Icons.soup_kitchen_outlined,
    selectedIcon: Icons.soup_kitchen_rounded,
    permission: 'inventory.view',
  ),
  NavDestination(
    label: 'Finance',
    path: '/finance',
    icon: Icons.account_balance_outlined,
    selectedIcon: Icons.account_balance_rounded,
    permission: 'reports.view',
  ),
  NavDestination(
    label: 'Reports',
    path: '/reports',
    icon: Icons.bar_chart_outlined,
    selectedIcon: Icons.bar_chart_rounded,
    permission: 'reports.view',
  ),
  NavDestination(
    label: 'Coupons',
    path: '/coupons',
    icon: Icons.local_offer_outlined,
    selectedIcon: Icons.local_offer_rounded,
    permission: 'coupons.view',
  ),
  NavDestination(
    label: 'SMS',
    path: '/sms',
    icon: Icons.sms_outlined,
    selectedIcon: Icons.sms_rounded,
    permission: 'messaging.manage',
  ),
  NavDestination(
    label: 'Gift packages',
    path: '/gifts',
    icon: Icons.card_giftcard_outlined,
    selectedIcon: Icons.card_giftcard_rounded,
    permission: 'gifts.view',
  ),
  NavDestination(
    label: 'Feedback',
    path: '/feedback',
    icon: Icons.rate_review_outlined,
    selectedIcon: Icons.rate_review_rounded,
    permission: 'feedback.manage',
  ),
  NavDestination(
    label: 'Online store',
    path: '/public-links',
    icon: Icons.public_outlined,
    selectedIcon: Icons.public_rounded,
    permission: 'public_links.view',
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
    permission: 'billing.view',
  ),
  NavDestination(
    label: 'Users',
    path: '/users',
    icon: Icons.group_outlined,
    selectedIcon: Icons.group_rounded,
    permission: 'users.view',
  ),
  NavDestination(
    label: 'Settings',
    path: '/settings',
    icon: Icons.settings_outlined,
    selectedIcon: Icons.settings_rounded,
    permission: 'settings.edit',
  ),
];

List<NavDestination> allDestinationsFor(
  UserRole role,
  Set<String> permissions,
) =>
    [
      ...primaryDestinations.where((d) => d.visibleFor(role, permissions)),
      ...secondaryDestinations.where((d) => d.visibleFor(role, permissions)),
    ];
