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
    this.children = const [],
  });

  final String label;
  final String path;
  final IconData icon;
  final IconData selectedIcon;

  /// Sub-pages that belong to this destination. The sidebar renders them
  /// indented underneath, and only while this destination (or one of them) is
  /// the current page — a sub-page shouldn't take up room in the menu when
  /// you're nowhere near it.
  final List<NavDestination> children;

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
    // An explicit [roles] allowlist is absolute — it outranks the admin bypass
    // below so platform-staff-only items (e.g. the System console, allowlisted
    // to SYSTEM_ADMIN) stay hidden from tenant-side ADMIN/OWNER accounts.
    if (roles != null && !roles!.contains(role)) return false;
    // ADMIN and SYSTEM_ADMIN see every other nav item. OWNER falls through to
    // its permission keys (so billing-gated items stay hidden for the owner).
    if (role == UserRole.admin || role == UserRole.systemAdmin) return true;
    if (permission != null && !permissions.contains(permission!)) return false;
    return true;
  }
}

/// A labelled, collapsible section of the navigation menu (e.g. "Sales",
/// "Marketing").
class NavGroup {
  const NavGroup({required this.label, required this.destinations});

  final String label;
  final List<NavDestination> destinations;

  /// The destinations in this group the given user is allowed to see.
  List<NavDestination> visible(UserRole role, Set<String> permissions) =>
      destinations.where((d) => d.visibleFor(role, permissions)).toList();
}

// ---- destinations ---------------------------------------------------------
// Each destination is defined once as a const, then composed into
// [primaryDestinations] (the phone bottom bar) and [navGroups] (the full,
// sectioned menu) below — so there is a single source of truth per item.

const _dashboard = NavDestination(
  label: 'Dashboard',
  path: '/dashboard',
  icon: Icons.dashboard_outlined,
  selectedIcon: Icons.dashboard_rounded,
  permission: 'dashboard.view',
);
const _pos = NavDestination(
  label: 'POS',
  path: '/pos',
  icon: Icons.point_of_sale_outlined,
  selectedIcon: Icons.point_of_sale_rounded,
  permission: 'pos.access',
);
const _sales = NavDestination(
  label: 'Sales',
  path: '/sales',
  icon: Icons.receipt_long_outlined,
  selectedIcon: Icons.receipt_long_rounded,
  permission: 'sales.view',
);
const _abandonedCheckouts = NavDestination(
  label: 'Abandoned checkouts',
  path: '/abandoned-checkouts',
  icon: Icons.remove_shopping_cart_outlined,
  selectedIcon: Icons.remove_shopping_cart_rounded,
  permission: 'abandoned_checkouts.view',
);
const _tables = NavDestination(
  label: 'Tables',
  path: '/tables',
  icon: Icons.table_restaurant_outlined,
  selectedIcon: Icons.table_restaurant_rounded,
  permission: 'pos.access',
);
const _delivery = NavDestination(
  label: 'Delivery',
  path: '/delivery',
  icon: Icons.delivery_dining_outlined,
  selectedIcon: Icons.delivery_dining_rounded,
  permission: 'delivery.view',
);
const _kds = NavDestination(
  label: 'Kitchen Display',
  path: '/kds',
  icon: Icons.monitor_outlined,
  selectedIcon: Icons.monitor_rounded,
  permission: 'kds.access',
);
const _kitchen = NavDestination(
  label: 'Kitchen',
  path: '/kitchen',
  icon: Icons.soup_kitchen_outlined,
  selectedIcon: Icons.soup_kitchen_rounded,
  permission: 'inventory.view',
);
const _products = NavDestination(
  label: 'Products',
  path: '/products',
  icon: Icons.inventory_2_outlined,
  selectedIcon: Icons.inventory_2_rounded,
  permission: 'products.view',
);
const _categories = NavDestination(
  label: 'Categories',
  path: '/categories',
  icon: Icons.category_outlined,
  selectedIcon: Icons.category_rounded,
  permission: 'products.view',
);
const _inventory = NavDestination(
  label: 'Inventory',
  path: '/inventory',
  icon: Icons.warehouse_outlined,
  selectedIcon: Icons.warehouse_rounded,
  permission: 'inventory.view',
);
const _media = NavDestination(
  label: 'Media',
  path: '/media',
  icon: Icons.photo_library_outlined,
  selectedIcon: Icons.photo_library_rounded,
  permission: 'media.view',
);
const _customers = NavDestination(
  label: 'Customers',
  path: '/customers',
  icon: Icons.people_outline_rounded,
  selectedIcon: Icons.people_rounded,
  permission: 'customers.view',
);
const _coupons = NavDestination(
  label: 'Coupons',
  path: '/coupons',
  icon: Icons.local_offer_outlined,
  selectedIcon: Icons.local_offer_rounded,
  permission: 'coupons.view',
);
const _sms = NavDestination(
  label: 'SMS',
  path: '/sms',
  icon: Icons.sms_outlined,
  selectedIcon: Icons.sms_rounded,
  permission: 'messaging.manage',
);
// Chat: the store's WhatsApp inbox (`whatsapp_inbox` platform feature, OFF by
// default). Hidden by [kWhatsappInboxPaths] until the store has it, and by its
// permission after. Called "Chat" in the app; the Roles page still names its
// two keys "WhatsApp Inbox" (those names are copied into each store once).
const _whatsappInbox = NavDestination(
  label: 'Chat',
  path: '/whatsapp',
  icon: Icons.forum_outlined,
  selectedIcon: Icons.forum_rounded,
  permission: 'whatsapp_inbox.view',
);
// Meal programmes (`meal_programmes` platform feature, OFF by default). Hidden
// by [kMealProgrammesPaths] until the store has it, and by its permission after.
const _mealProgrammes = NavDestination(
  label: 'Meal programmes',
  path: '/meal-programmes',
  icon: Icons.school_outlined,
  selectedIcon: Icons.school_rounded,
  permission: 'meal_programmes.view',
);
// The serving line. Its own item and its own permission, so the person handing
// out meals sees the serving list and nothing else of Meal programmes.
const _mealServing = NavDestination(
  label: 'Serve meals',
  path: '/meal-serving',
  icon: Icons.restaurant_outlined,
  selectedIcon: Icons.restaurant_rounded,
  permission: 'meal_programmes.serve',
);
// Meal payments: slips to check, receipts, refunds and transfers. Its own
// permission, so the accountant sees this without the rest of the module.
const _mealPayments = NavDestination(
  label: 'Meal payments',
  path: '/meal-payments',
  icon: Icons.receipt_long_outlined,
  selectedIcon: Icons.receipt_long_rounded,
  permission: 'meal_programmes.finance',
);
// Every parent and the children linked to their number. Read-only, so anyone
// who can see the programmes can see it.
const _mealParents = NavDestination(
  label: 'Parents',
  path: '/meal-parents',
  icon: Icons.family_restroom_outlined,
  selectedIcon: Icons.family_restroom_rounded,
  permission: 'meal_programmes.view',
);
// Who ate and who did not: anyone who can see the programmes can read it.
const _mealReports = NavDestination(
  label: 'Meal reports',
  path: '/meal-reports',
  icon: Icons.fact_check_outlined,
  selectedIcon: Icons.fact_check_rounded,
  permission: 'meal_programmes.view',
);
const _mealDashboard = NavDestination(
  label: 'Meal dashboard',
  path: '/meal-dashboard',
  icon: Icons.insights_outlined,
  selectedIcon: Icons.insights_rounded,
  permission: 'meal_programmes.finance',
);
const _gifts = NavDestination(
  label: 'Gift packages',
  path: '/gifts',
  icon: Icons.card_giftcard_outlined,
  selectedIcon: Icons.card_giftcard_rounded,
  permission: 'gifts.view',
);
const _feedback = NavDestination(
  label: 'Feedback',
  path: '/feedback',
  icon: Icons.rate_review_outlined,
  selectedIcon: Icons.rate_review_rounded,
  permission: 'feedback.manage',
);
const _publicLinks = NavDestination(
  label: 'Online store',
  path: '/public-links',
  icon: Icons.public_outlined,
  selectedIcon: Icons.public_rounded,
  permission: 'public_links.view',
  children: [
    NavDestination(
      label: 'Custom menu',
      path: '/public-links/menu',
      icon: Icons.menu_book_outlined,
      selectedIcon: Icons.menu_book_rounded,
      permission: 'settings.edit',
    ),
  ],
);
// The Showcase design's banner + featured row — merchandising, so it sits with
// Marketing rather than on the product form.
const _storefrontShowcase = NavDestination(
  label: 'Storefront showcase',
  path: '/marketing/showcase',
  icon: Icons.view_carousel_outlined,
  selectedIcon: Icons.view_carousel_rounded,
  permission: 'settings.edit',
);
const _poOrders = NavDestination(
  label: 'Orders',
  path: '/pre-orders/orders',
  icon: Icons.event_note_outlined,
  selectedIcon: Icons.event_note_rounded,
  permission: 'private_orders.view',
);
const _poLinks = NavDestination(
  label: 'Links',
  path: '/pre-orders/links',
  icon: Icons.link_outlined,
  selectedIcon: Icons.link_rounded,
  permission: 'private_orders.manage',
);
const _poMenus = NavDestination(
  label: 'Daily Menus',
  path: '/pre-orders/menus',
  icon: Icons.restaurant_menu_outlined,
  selectedIcon: Icons.restaurant_menu_rounded,
  permission: 'private_orders.manage',
);
const _poDishes = NavDestination(
  label: 'Dishes',
  path: '/pre-orders/dishes',
  icon: Icons.ramen_dining_outlined,
  selectedIcon: Icons.ramen_dining_rounded,
  permission: 'private_orders.manage',
);
const _poSettings = NavDestination(
  label: 'Settings',
  path: '/pre-orders/settings',
  icon: Icons.tune_outlined,
  selectedIcon: Icons.tune_rounded,
  permission: 'private_orders.manage',
);
const _expenses = NavDestination(
  label: 'Expenses',
  path: '/expenses',
  icon: Icons.account_balance_wallet_outlined,
  selectedIcon: Icons.account_balance_wallet_rounded,
  permission: 'reports.view',
);
const _dailyCash = NavDestination(
  label: 'Daily Cash',
  path: '/daily-cash',
  icon: Icons.payments_outlined,
  selectedIcon: Icons.payments_rounded,
  permission: 'reports.view',
);
const _budgets = NavDestination(
  label: 'Budgets',
  path: '/budgets',
  icon: Icons.savings_outlined,
  selectedIcon: Icons.savings_rounded,
  permission: 'reports.view',
);
const _vendors = NavDestination(
  label: 'Vendors & Invoices',
  path: '/vendors',
  icon: Icons.storefront_outlined,
  selectedIcon: Icons.storefront_rounded,
  permission: 'reports.view',
);
// ── Reports (split per topic; each is its own page under the Reports group) ──
const _reportPerformance = NavDestination(
  label: 'Performance',
  path: '/reports/performance',
  icon: Icons.insights_outlined,
  selectedIcon: Icons.insights_rounded,
  permission: 'reports.view',
);
const _reportProducts = NavDestination(
  label: 'Product sales',
  path: '/reports/products',
  icon: Icons.bar_chart_outlined,
  selectedIcon: Icons.bar_chart_rounded,
  permission: 'reports.view',
);
const _reportPayments = NavDestination(
  label: 'Payments',
  path: '/reports/payments',
  icon: Icons.payments_outlined,
  selectedIcon: Icons.payments_rounded,
  permission: 'reports.view',
);
const _reportCustomers = NavDestination(
  label: 'Top customers',
  path: '/reports/customers',
  icon: Icons.emoji_events_outlined,
  selectedIcon: Icons.emoji_events_rounded,
  permission: 'reports.view',
);
const _reportStock = NavDestination(
  label: 'Stock levels',
  path: '/reports/stock',
  icon: Icons.inventory_2_outlined,
  selectedIcon: Icons.inventory_2_rounded,
  permission: 'reports.view',
);
const _reportShift = NavDestination(
  label: 'Shift report',
  path: '/reports/shift',
  icon: Icons.point_of_sale_outlined,
  selectedIcon: Icons.point_of_sale_rounded,
  permission: 'reports.view',
);
const _reportKitchen = NavDestination(
  label: 'Kitchen',
  path: '/reports/kitchen',
  icon: Icons.soup_kitchen_outlined,
  selectedIcon: Icons.soup_kitchen_rounded,
  permission: 'reports.view',
);
// ── Accounting (finance_accounting feature, OFF by default) ──
const _accountingOverview = NavDestination(
  label: 'Books overview',
  path: '/accounting',
  icon: Icons.menu_book_outlined,
  selectedIcon: Icons.menu_book_rounded,
  permission: 'accounting.view',
);
const _accountingJournals = NavDestination(
  label: 'Journals',
  path: '/accounting/journals',
  icon: Icons.receipt_long_outlined,
  selectedIcon: Icons.receipt_long_rounded,
  permission: 'accounting.view',
);
const _accountingApprovals = NavDestination(
  label: 'Approvals',
  path: '/accounting/approvals',
  icon: Icons.how_to_reg_outlined,
  selectedIcon: Icons.how_to_reg_rounded,
  permission: 'accounting.view',
);
const _accountingBills = NavDestination(
  label: 'Supplier bills',
  path: '/accounting/bills',
  icon: Icons.request_quote_outlined,
  selectedIcon: Icons.request_quote_rounded,
  permission: 'accounting.view',
);
const _accountingStock = NavDestination(
  label: 'Stock value',
  path: '/accounting/stock',
  icon: Icons.inventory_2_outlined,
  selectedIcon: Icons.inventory_2_rounded,
  permission: 'accounting.view',
);
const _accountingTrialBalance = NavDestination(
  label: 'Trial balance',
  path: '/accounting/trial-balance',
  icon: Icons.balance_outlined,
  selectedIcon: Icons.balance_rounded,
  permission: 'accounting.view',
);
const _accountingLedger = NavDestination(
  label: 'General ledger',
  path: '/accounting/ledger',
  icon: Icons.list_alt_outlined,
  selectedIcon: Icons.list_alt_rounded,
  permission: 'accounting.view',
);
const _accountingAccounts = NavDestination(
  label: 'Chart of accounts',
  path: '/accounting/accounts',
  icon: Icons.account_tree_outlined,
  selectedIcon: Icons.account_tree_rounded,
  permission: 'accounting.view',
);
const _accountingSettings = NavDestination(
  label: 'Periods & settings',
  path: '/accounting/settings',
  icon: Icons.tune_outlined,
  selectedIcon: Icons.tune_rounded,
  permission: 'accounting.view',
);
const _credits = NavDestination(
  label: 'Credits',
  path: '/credits',
  icon: Icons.toll_outlined,
  selectedIcon: Icons.toll_rounded,
  permission: 'billing.view',
);
const _users = NavDestination(
  label: 'Users',
  path: '/users',
  icon: Icons.group_outlined,
  selectedIcon: Icons.group_rounded,
  permission: 'users.view',
);
const _roles = NavDestination(
  label: 'Roles',
  path: '/roles',
  icon: Icons.admin_panel_settings_outlined,
  selectedIcon: Icons.admin_panel_settings_rounded,
  roles: [UserRole.systemAdmin, UserRole.owner, UserRole.admin],
);
const _settings = NavDestination(
  label: 'Settings',
  path: '/settings',
  icon: Icons.settings_outlined,
  selectedIcon: Icons.settings_rounded,
  permission: 'settings.edit',
);
// Platform-staff console (feature flags + API keys). The explicit allowlist is
// enforced BEFORE the admin bypass in [NavDestination.visibleFor], so tenant
// OWNER/ADMIN accounts never see it.
const _system = NavDestination(
  label: 'System',
  path: '/system',
  icon: Icons.shield_outlined,
  selectedIcon: Icons.shield_rounded,
  roles: [UserRole.systemAdmin],
);

/// Core destinations — shown in the phone bottom bar. The "More" button there
/// opens the full grouped menu ([navGroups]).
const primaryDestinations = <NavDestination>[
  _dashboard,
  _pos,
  _sales,
  _products,
];

// ---- System console sections (platform staff only) ------------------------
// Each console section is its own sidebar destination + page under
// /system/<slug>. Grouped by what is true about them: Console (cross-store
// views), Platform setup (one config for the whole platform), and Store
// management (needs a picked store — every page there gates on one).

const _sysStores = NavDestination(
  label: 'Stores',
  path: '/system/stores',
  icon: Icons.storefront_outlined,
  selectedIcon: Icons.storefront_rounded,
  roles: [UserRole.systemAdmin],
);
const _sysLeads = NavDestination(
  label: 'Leads',
  path: '/system/leads',
  icon: Icons.person_add_alt_outlined,
  selectedIcon: Icons.person_add_alt_1_rounded,
  roles: [UserRole.systemAdmin],
  // The form is what a lead fills in, so it lives under Leads rather than
  // competing with it for a top-level slot.
  children: [
    NavDestination(
      label: 'Application form',
      path: '/system/lead-form',
      icon: Icons.assignment_outlined,
      selectedIcon: Icons.assignment_rounded,
      roles: [UserRole.systemAdmin],
    ),
  ],
);
const _sysStaff = NavDestination(
  label: 'Staff',
  path: '/system/staff',
  icon: Icons.admin_panel_settings_outlined,
  selectedIcon: Icons.admin_panel_settings_rounded,
  roles: [UserRole.systemAdmin],
);
const _sysSupport = NavDestination(
  label: 'Support login',
  path: '/system/support',
  icon: Icons.support,
  selectedIcon: Icons.support,
  roles: [UserRole.systemAdmin],
);
const _sysAudit = NavDestination(
  label: 'Audit log',
  path: '/system/audit',
  icon: Icons.history_rounded,
  selectedIcon: Icons.history_rounded,
  roles: [UserRole.systemAdmin],
);
const _sysProviders = NavDestination(
  label: 'Providers',
  path: '/system/providers',
  icon: Icons.hub_outlined,
  selectedIcon: Icons.hub_rounded,
  roles: [UserRole.systemAdmin],
);
const _sysWhatsapp = NavDestination(
  label: 'WhatsApp',
  path: '/system/whatsapp',
  icon: Icons.chat_outlined,
  selectedIcon: Icons.chat_rounded,
  roles: [UserRole.systemAdmin],
);
const _sysReceipt = NavDestination(
  label: 'Receipt template',
  path: '/system/receipt',
  icon: Icons.receipt_long_outlined,
  selectedIcon: Icons.receipt_long_rounded,
  roles: [UserRole.systemAdmin],
);
const _sysMediaLibrary = NavDestination(
  label: 'Media library',
  path: '/system/media',
  icon: Icons.photo_library_outlined,
  selectedIcon: Icons.photo_library_rounded,
  roles: [UserRole.systemAdmin],
);
const _sysFlags = NavDestination(
  label: 'Feature flags',
  path: '/system/feature-flags',
  icon: Icons.toggle_on_outlined,
  selectedIcon: Icons.toggle_on_rounded,
  roles: [UserRole.systemAdmin],
);
const _sysSubscription = NavDestination(
  label: 'Subscription',
  path: '/system/subscription',
  icon: Icons.workspace_premium_outlined,
  selectedIcon: Icons.workspace_premium_rounded,
  roles: [UserRole.systemAdmin],
);
const _sysPayouts = NavDestination(
  label: 'Payouts',
  path: '/system/payouts',
  icon: Icons.account_balance_outlined,
  selectedIcon: Icons.account_balance_rounded,
  roles: [UserRole.systemAdmin],
);
const _sysBranches = NavDestination(
  label: 'Branches',
  path: '/system/branches',
  icon: Icons.account_tree_outlined,
  selectedIcon: Icons.account_tree_rounded,
  roles: [UserRole.systemAdmin],
);
const _sysDomain = NavDestination(
  label: 'Custom domain',
  path: '/system/custom-domain',
  icon: Icons.language_outlined,
  selectedIcon: Icons.language_rounded,
  roles: [UserRole.systemAdmin],
);
const _sysSmsWallet = NavDestination(
  label: 'SMS wallet',
  path: '/system/sms-wallet',
  icon: Icons.account_balance_wallet_outlined,
  selectedIcon: Icons.account_balance_wallet_rounded,
  roles: [UserRole.systemAdmin],
);
const _sysDevices = NavDestination(
  label: 'Devices',
  path: '/system/devices',
  icon: Icons.devices_other_outlined,
  selectedIcon: Icons.devices_other_rounded,
  roles: [UserRole.systemAdmin],
);
const _sysMarketplace = NavDestination(
  label: 'Marketplace',
  path: '/system/marketplace',
  icon: Icons.travel_explore_outlined,
  selectedIcon: Icons.travel_explore_rounded,
  roles: [UserRole.systemAdmin],
);

/// The menu a SYSTEM_ADMIN sees while NOT in a support session: platform staff
/// belong to no store, so the console's sections are the whole map. A support
/// (impersonation) session temporarily swaps in the full tenant menu; the
/// tenant menu's own Admin → System item is the way back.
const platformOnlyGroups = <NavGroup>[
  NavGroup(
      label: 'Console',
      destinations: [_sysStores, _sysLeads, _sysStaff, _sysSupport, _sysAudit]),
  NavGroup(
    label: 'Platform setup',
    destinations: [_sysProviders, _sysWhatsapp, _sysReceipt, _sysMediaLibrary],
  ),
  NavGroup(
    label: 'Store management',
    destinations: [
      _sysFlags,
      _sysMarketplace,
      _sysSubscription,
      _sysPayouts,
      _sysBranches,
      _sysDomain,
      _sysSmsWallet,
      _sysDevices,
    ],
  ),
];

/// Console path → staff-RBAC section (mirrors SECTION_ROUTES server-side).
/// ⚠ NEW CONSOLE SECTION? Add it here too, or its sidebar item shows for
/// everyone (the server still enforces).
const kConsoleSectionByPath = <String, String>{
  '/system/stores': 'stores',
  '/system/leads': 'leads',
  '/system/lead-form': 'leads',
  '/system/staff': 'staff',
  '/system/support': 'support',
  '/system/audit': 'audit',
  '/system/providers': 'providers',
  '/system/whatsapp': 'whatsapp',
  '/system/receipt': 'receipt',
  '/system/media': 'media',
  '/system/feature-flags': 'feature_flags',
  '/system/marketplace': 'marketplace',
  '/system/subscription': 'subscription',
  '/system/payouts': 'payouts',
  '/system/branches': 'branches',
  '/system/custom-domain': 'custom_domain',
  '/system/sms-wallet': 'sms_wallet',
  '/system/devices': 'devices',
};

/// Sidebar slice of the atomic staff RBAC: keep only sections the operator
/// can READ. null = full access (superuser / legacy / still loading) — fail
/// open like the server; unmapped paths always show.
///
/// Sub-pages are filtered on their OWN section, not their parent's — a child
/// inheriting the parent's visibility would quietly widen a grant.
List<NavGroup> filterPlatformGroupsBySections(Set<String>? readable) {
  if (readable == null) return platformOnlyGroups;

  bool allowed(NavDestination d) {
    final section = kConsoleSectionByPath[d.path];
    return section == null || readable.contains(section);
  }

  final out = <NavGroup>[];
  for (final g in platformOnlyGroups) {
    final ds = <NavDestination>[];
    for (final d in g.destinations) {
      if (!allowed(d)) continue;
      final kids = d.children.where(allowed).toList();
      ds.add(kids.length == d.children.length
          ? d
          : NavDestination(
              label: d.label,
              path: d.path,
              icon: d.icon,
              selectedIcon: d.selectedIcon,
              permission: d.permission,
              roles: d.roles,
              children: kids,
            ));
    }
    if (ds.isNotEmpty) out.add(NavGroup(label: g.label, destinations: ds));
  }
  return out;
}

/// The full menu, organised into collapsible sections. Source of truth for the
/// rail and the phone "More" drawer.
const navGroups = <NavGroup>[
  // Chat sits at the top, not under Marketing: the accounts team reads payment
  // slips there as much as front-of-house answers customers.
  NavGroup(label: 'Overview', destinations: [_dashboard, _whatsappInbox]),
  NavGroup(
      label: 'Sales',
      destinations: [_pos, _sales, _tables, _delivery, _abandonedCheckouts]),
  NavGroup(label: 'Kitchen', destinations: [_kds, _kitchen]),
  NavGroup(
    label: 'Catalog',
    destinations: [_products, _categories, _inventory, _media],
  ),
  NavGroup(
    label: 'Marketing',
    destinations: [
      _customers,
      _coupons,
      _sms,
      _gifts,
      _feedback,
      _publicLinks,
      _storefrontShowcase,
    ],
  ),
  NavGroup(
    label: 'Pre-Orders',
    destinations: [_poOrders, _poLinks, _poMenus, _poDishes, _poSettings],
  ),
  // Feeding schools and companies is its own line of business, not marketing,
  // so it gets its own section. It vanishes with the `meal_programmes` flag
  // (all its paths are in [kMealProgrammesPaths], and an empty section is
  // dropped). Chat (the WhatsApp inbox) is not in here: it is the store's
  // general customer channel, used by the accounts team too, so it sits under
  // Overview.
  NavGroup(
    label: 'Meal Programmes',
    destinations: [_mealProgrammes, _mealParents, _mealServing, _mealReports, _mealPayments, _mealDashboard],
  ),
  NavGroup(
    label: 'Finance',
    destinations: [_expenses, _dailyCash, _budgets, _vendors, _credits],
  ),
  NavGroup(
    label: 'Accounting',
    destinations: [
      _accountingOverview,
      _accountingJournals,
      _accountingApprovals,
      _accountingBills,
      _accountingStock,
      _accountingTrialBalance,
      _accountingLedger,
      _accountingAccounts,
      _accountingSettings,
    ],
  ),
  NavGroup(
    label: 'Reports',
    destinations: [
      _reportPerformance,
      _reportProducts,
      _reportPayments,
      _reportCustomers,
      _reportStock,
      _reportShift,
      _reportKitchen,
    ],
  ),
  NavGroup(label: 'Admin', destinations: [_users, _roles, _settings, _system]),
];

/// Paths belonging to the tenant-toggleable Expenses module. Passed as
/// `hiddenPaths` by the shell when `financeModuleEnabled` is off so the menu
/// items disappear (the routes stay reachable; `FinanceModuleGate` handles
/// deep links).
const kFinanceModulePaths = <String>{
  '/expenses',
  '/daily-cash',
  '/budgets',
  '/vendors',
};

/// Paths of the opt-in WhatsApp inbox (`whatsapp_inbox` platform feature, OFF
/// by default). Hidden from the nav until the server says the store has it;
/// `FeatureModuleGate(defaultOn: false)` covers deep links and every
/// `/api/whatsapp-inbox` route 403s without it regardless.
const kWhatsappInboxPaths = <String>{'/whatsapp'};

/// Paths of the opt-in Meal programmes module (`meal_programmes` platform
/// feature, OFF by default). Same gating as the WhatsApp inbox above.
const kMealProgrammesPaths = <String>{'/meal-programmes', '/meal-parents', '/meal-serving', '/meal-reports', '/meal-payments', '/meal-dashboard', '/meal-check-in'};

/// Paths of the opt-in Finance accounting module (`finance_accounting`
/// platform feature, OFF by default). Hidden from the nav until the server says
/// the tenant has it; `FeatureModuleGate(defaultOn: false)` covers deep links
/// and every `/api/accounting` route 403s without it regardless.
const kAccountingModulePaths = <String>{
  '/accounting',
  '/accounting/journals',
  '/accounting/approvals',
  '/accounting/bills',
  '/accounting/stock',
  '/accounting/trial-balance',
  '/accounting/ledger',
  '/accounting/accounts',
  '/accounting/settings',
};

/// Paths belonging to the entitlement-gated Pre-Orders module. Passed as
/// `hiddenPaths` by the shell when the tenant lacks the `private_orders`
/// platform feature, so the whole section disappears from the nav.
const kPreOrdersModulePaths = <String>{
  '/pre-orders/orders',
  '/pre-orders/links',
  '/pre-orders/menus',
  '/pre-orders/dishes',
  '/pre-orders/settings',
};

/// Path of the entitlement-gated Abandoned Checkouts module. Hidden from the
/// nav when the tenant lacks the `abandoned_checkouts` platform feature;
/// `FeatureModuleGate` covers deep links, and the API is gated server-side
/// regardless (featureGuard + permission).
const kAbandonedCheckoutsPaths = <String>{'/abandoned-checkouts'};

/// Default-ON module flags → the nav paths they hide when a System Admin turns
/// them off for the tenant (System console → Feature flags). The shell folds
/// these into `hiddenPaths`; `FeatureModuleGate` covers deep links. Finance and
/// Pre-Orders keep their dedicated constants above (finance ANDs its flag with
/// the tenant's own store setting; pre-orders is opt-in, not default-ON).
const kFlagModulePaths = <String, Set<String>>{
  'gift_packages': {'/gifts'},
  'feedback_system': {'/feedback'},
  'sms_marketing': {'/sms'},
  'delivery_module': {'/delivery'},
  'kitchen_orders': {'/kds', '/kitchen'},
};

/// Groups with at least one destination visible to the given user, each already
/// filtered to its visible destinations. Empty groups are dropped.
/// [hiddenPaths] additionally drops destinations by path regardless of
/// permissions (used to hide the Expenses module when its toggle is off).
List<NavGroup> visibleGroupsFor(
  UserRole role,
  Set<String> permissions, {
  Set<String> hiddenPaths = const {},
}) {
  final out = <NavGroup>[];
  for (final g in navGroups) {
    final items = g
        .visible(role, permissions)
        .where((d) => !hiddenPaths.contains(d.path))
        .toList();
    if (items.isNotEmpty) {
      out.add(NavGroup(label: g.label, destinations: items));
    }
  }
  return out;
}

/// All destinations the user can see, flattened in group order. Used for
/// active-route index lookups in the rail / drawer.
List<NavDestination> allDestinationsFor(
  UserRole role,
  Set<String> permissions, {
  Set<String> hiddenPaths = const {},
}) =>
    [
      for (final g
          in visibleGroupsFor(role, permissions, hiddenPaths: hiddenPaths))
        ...g.destinations
    ];
