import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/help/help_button.dart';
import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/providers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../models/enums.dart';
import '../../auth/application/auth_controller.dart';
import '../../offline/presentation/offline_banner.dart';
import '../../offline/presentation/sync_status_bar.dart';
import '../../pos/presentation/online_order_alarm_bar.dart';
import '../../pos/presentation/online_order_alert_layer.dart';
import '../../subscription/data/subscription_repository.dart';
import '../../subscription/presentation/subscription_banner.dart';
import '../../system/application/acting_tenant_controller.dart';
import '../../system/data/system_repository.dart';
import '../../system/presentation/support_session_banner.dart';
import '../../system_update/presentation/update_banner.dart';
import '../../system_update/presentation/update_flow.dart';
import '../../system_update/application/app_update_provider.dart';
import '../../roles/data/roles_repository.dart';
import '../../branches/data/branches_repository.dart';
import '../../settings/data/settings_repository.dart';
import '../../branches/presentation/branch_switcher.dart';
import 'nav_destinations.dart';

/// The full-screen ("immersive") screen whose menu the user brought back, or
/// null. Immersive screens hide the side menu by default; the slim strip's menu
/// button sets this to that screen. It is keyed by screen, so going from a
/// revealed POS to Chat, or leaving and coming back, starts full-screen again.
final immersiveMenuRevealedOnProvider = StateProvider<String?>((_) => null);

/// Screens that open full-screen with the side menu hidden: the POS (a
/// full-screen register) and Chat (a full page of conversation).
const kImmersiveRoutes = <String>['/pos', '/whatsapp'];

/// The immersive screen [location] belongs to, or null.
String? immersiveRouteFor(String location) {
  for (final r in kImmersiveRoutes) {
    if (location == r || location.startsWith('$r/') || location.startsWith('$r?')) {
      return r;
    }
  }
  // The POS has always matched by prefix (e.g. its sub-pages); keep that.
  return location.startsWith('/pos') ? '/pos' : null;
}

/// Whether the menu is hidden on [location] right now. On a phone only the POS
/// goes full-screen: Chat has no side menu to hide there, and its own app bar
/// already fills the top.
bool isImmersive(String location, String? revealedOn, {required bool phone}) {
  final route = immersiveRouteFor(location);
  if (route == null || revealedOn == route) return false;
  return !phone || route == '/pos';
}

/// Labels of the nav groups the user has collapsed in the rail / drawer.
/// Defaults to **every** group collapsed; the group containing the active route
/// is always shown regardless (see `_GroupedNavList`), so on load only the
/// active section is open. Tapping a header toggles its label here.
final navCollapsedGroupsProvider = StateProvider<Set<String>>(
  (_) => navGroups.map((g) => g.label).toSet(),
);

/// Adaptive chrome around the routed page:
///  - phones (< 720): bottom [NavigationBar] (core items + "More") + a drawer
///  - tablets (720–1100): collapsed [NavigationRail] with every destination
///  - desktop (> 1100): extended [NavigationRail] with labels
class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.child, required this.location});

  final Widget child;
  final String location;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Server said SUBSCRIPTION_EXPIRED on some request: take the user to the
    // Subscription page (the one surface the server keeps unblocked so the
    // store can pay its way back in). No-op if they're already there.
    ref.listen(subscriptionExpiredSignalProvider, (_, __) {
      ref.invalidate(subscriptionSummaryProvider);
      if (!location.startsWith('/settings/subscription')) {
        context.go('/settings/subscription');
      }
    });

    final auth = ref.watch(authControllerProvider).valueOrNull;
    final role = auth?.user?.role ?? UserRole.cashier;
    final permissions =
        ref.watch(myPermissionsProvider).valueOrNull ?? const <String>{};
    // Keep the active-branch → x-branch-id header synced while signed in (also
    // triggers the branch list/config load that the switcher renders from).
    ref.watch(branchHeaderSyncProvider);
    // A branch may have its own POS settings, so the settings are the active
    // branch's: load them again whenever that branch changes.
    ref.listen(branchHeaderSyncProvider, (prev, next) {
      if (prev != next) ref.invalidate(storeSettingsProvider);
    });
    // Same for the x-acting-tenant header (platform staff acting on another
    // tenant); also restores an unexpired support session on boot.
    ref.watch(actingTenantHeaderSyncProvider);

    // Platform staff outside a support (impersonation) session belong to no
    // store: the shell shows ONLY the System console and skips the tenant
    // module lookups entirely. A support session swaps the full tenant menu in
    // for the acting store; a mere console pick (mode CONSOLE) does not.
    final acting = ref.watch(actingTenantControllerProvider).valueOrNull;
    final platformOnly =
        role == UserRole.systemAdmin && acting?.mode != 'SUPPORT';

    final primary = platformOnly
        ? const <NavDestination>[]
        : primaryDestinations
            .where((d) => d.visibleFor(role, permissions))
            .toList();
    final List<NavGroup> groups;
    final List<NavDestination> all;
    if (platformOnly) {
      // Atomic staff RBAC: show only console sections this operator can READ.
      // Fail-open (null = superuser/legacy/loading shows everything) — the
      // server enforces per request regardless of what the sidebar shows.
      final staffAccess = ref.watch(myStaffAccessProvider).valueOrNull;
      groups = filterPlatformGroupsBySections(staffAccess?.readableSections);
      all = [for (final g in groups) ...g.destinations];
    } else {
      // Hide the Expenses-module items unless the tenant's own toggle AND the
      // platform entitlement are both on (routes stay reachable;
      // FinanceModuleGate handles deep links).
      final financeEnabled = ref.watch(financeModuleEnabledProvider) &&
          ref.watch(defaultOnFlagProvider('finance_module'));
      final preOrdersEntitled = ref.watch(privateOrderingEntitledProvider);
      final abandonedEntitled = ref.watch(abandonedCheckoutsEntitledProvider);
      final accountingEntitled = ref.watch(financeAccountingEntitledProvider);
      final whatsappInboxEntitled = ref.watch(whatsappInboxEntitledProvider);
      final mealProgrammesEntitled = ref.watch(mealProgrammesEntitledProvider);
      final hiddenPaths = <String>{
        if (!financeEnabled) ...kFinanceModulePaths,
        if (!preOrdersEntitled) ...kPreOrdersModulePaths,
        if (!abandonedEntitled) ...kAbandonedCheckoutsPaths,
        if (!accountingEntitled) ...kAccountingModulePaths,
        if (!whatsappInboxEntitled) ...kWhatsappInboxPaths,
        if (!mealProgrammesEntitled) ...kMealProgrammesPaths,
        // Modules a System Admin has switched off for this tenant.
        for (final entry in kFlagModulePaths.entries)
          if (!ref.watch(defaultOnFlagProvider(entry.key))) ...entry.value,
        // During a support session the tenant menu is shown, but the way back
        // to the console is the banner's Exit (which ends the session) — not a
        // "System" nav item that would strand the operator on a console page
        // wearing tenant chrome.
        if (role == UserRole.systemAdmin) '/system',
      };
      groups = visibleGroupsFor(role, permissions, hiddenPaths: hiddenPaths);
      all = allDestinationsFor(role, permissions, hiddenPaths: hiddenPaths);
    }

    // Route-keyed help "?" overlay, wrapped once so every layout branch below
    // inherits it (phone / tablet / desktop / immersive POS).
    final content = GuideOverlay(location: location, child: child);

    final immersiveRoute = immersiveRouteFor(location);
    final revealedOn = ref.watch(immersiveMenuRevealedOnProvider);
    // Leaving the screen the menu was revealed on clears it, so that screen
    // (and any other immersive one) opens full-screen again next time.
    if (revealedOn != null && revealedOn != immersiveRoute) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => ref.read(immersiveMenuRevealedOnProvider.notifier).state = null,
      );
    }

    final shell = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final isPhone = width < 720;
        final extended = width >= 1100;

        if (isPhone) {
          return _PhoneScaffold(
            primary: primary,
            all: all,
            groups: groups,
            location: location,
            auth: auth,
            immersive: isImmersive(location, revealedOn, phone: true),
            platformOnly: platformOnly,
            child: content,
          );
        }

        // Immersive screen (POS, Chat) on tablet/desktop: collapse the rail to
        // a slim strip with just a menu button that brings the full rail back.
        if (isImmersive(location, revealedOn, phone: false)) {
          return Scaffold(
            body: Row(
              children: [
                SizedBox(
                  width: 48,
                  child: Column(
                    children: [
                      const SizedBox(height: 8),
                      IconButton(
                        tooltip: 'Show menu',
                        icon: const Icon(Icons.menu_rounded),
                        onPressed: () => ref
                            .read(immersiveMenuRevealedOnProvider.notifier)
                            .state = immersiveRoute,
                      ),
                    ],
                  ),
                ),
                const VerticalDivider(width: 1),
                Expanded(
                  child: Column(
                    children: [
                      const SupportSessionBanner(),
                      const OfflineBanner(),
                      const UpdateBanner(),
                      const SubscriptionBanner(),
                      OnlineOrderAlarmBar(location: location),
                      Expanded(child: content),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        return Scaffold(
          body: Row(
            children: [
              _GroupedRail(
                groups: groups,
                location: location,
                extended: extended,
                auth: auth,
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: Column(
                  children: [
                    const SupportSessionBanner(),
                    const OfflineBanner(),
                    const UpdateBanner(),
                    const SubscriptionBanner(),
                    OnlineOrderAlarmBar(location: location),
                    Expanded(child: content),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );

    // The new-online-order alert wraps every layout: it keeps the order poller
    // alive app-wide, draws the pop-up over the whole shell, and keeps the
    // screen awake on the POS.
    return OnlineOrderAlertLayer(location: location, child: shell);
  }
}

class _PhoneScaffold extends StatelessWidget {
  const _PhoneScaffold({
    required this.primary,
    required this.all,
    required this.groups,
    required this.location,
    required this.auth,
    required this.immersive,
    required this.platformOnly,
    required this.child,
  });

  final List<NavDestination> primary;
  final List<NavDestination> all;
  final List<NavGroup> groups;
  final String location;
  final AuthState? auth;
  final bool immersive;

  /// Platform staff outside a support session: no store context — the app bar
  /// drops the tenant name and the bottom bar (the console is the only page).
  final bool platformOnly;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final primaryIndex = primary.indexWhere((d) => location.startsWith(d.path));
    final onPrimary = primaryIndex >= 0;
    final hasMore = all.length > primary.length;

    // When the active route isn't a primary one, highlight the "More" slot.
    final selectedIndex = onPrimary ? primaryIndex : (hasMore ? primary.length : 0);

    return Scaffold(
      appBar: immersive
          ? AppBar(
              toolbarHeight: 44,
              elevation: 0,
              backgroundColor: Colors.transparent,
              automaticallyImplyLeading: false,
              leading: Builder(
                builder: (ctx) => IconButton(
                  tooltip: 'Show menu',
                  icon: const Icon(Icons.menu_rounded),
                  onPressed: () => Scaffold.of(ctx).openDrawer(),
                ),
              ),
              actions: const [
                Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: Center(child: SyncStatusChip()),
                ),
              ],
            )
          : AppBar(
              title: Text(platformOnly
                  ? 'System console'
                  : (auth?.tenant?.name ?? 'goFoodBase')),
              actions: [
                const Padding(
                  padding: EdgeInsets.only(right: 4),
                  child: Center(child: BranchSwitcher(compact: true)),
                ),
                const Padding(
                  padding: EdgeInsets.only(right: 4),
                  child: Center(child: SyncStatusChip()),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _AccountButton(auth: auth, extended: false),
                ),
              ],
            ),
      drawer: _AppDrawer(groups: groups, location: location),
      body: Column(
        children: [
          const SupportSessionBanner(),
          const OfflineBanner(),
          const UpdateBanner(),
          const SubscriptionBanner(),
          OnlineOrderAlarmBar(location: location),
          Expanded(child: child),
        ],
      ),
      bottomNavigationBar: immersive || primary.isEmpty
          ? null
          : Builder(
        builder: (scaffoldContext) => NavigationBar(
          selectedIndex: selectedIndex,
          onDestinationSelected: (i) {
            if (hasMore && i == primary.length) {
              Scaffold.of(scaffoldContext).openDrawer();
            } else {
              context.go(primary[i].path);
            }
          },
          destinations: [
            for (final d in primary)
              NavigationDestination(
                icon: Icon(d.icon),
                selectedIcon: Icon(d.selectedIcon),
                label: d.label,
              ),
            if (hasMore)
              const NavigationDestination(
                icon: Icon(Icons.menu_rounded),
                label: 'More',
              ),
          ],
        ),
      ),
    );
  }
}

class _RailHeader extends StatelessWidget {
  const _RailHeader({required this.extended});
  final bool extended;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Only render the wide logo lockup when the rail is expanded;
          // collapsed, the strip is too narrow for it, so we hide it.
          if (extended)
            Image.asset(
              'assets/go-foodbase-logo.png',
              height: 28,
              fit: BoxFit.contain,
            ),
          if (extended) const SizedBox(height: 12),
          const SyncStatusChip(),
          const SizedBox(height: 10),
          const BranchSwitcher(),
        ],
      ),
    );
  }
}

/// Tablet / desktop sidebar: logo header, a scrollable grouped destination
/// list, and the account button pinned to the bottom. Replaces Material's
/// [NavigationRail], which can't render section headers.
class _GroupedRail extends StatelessWidget {
  const _GroupedRail({
    required this.groups,
    required this.location,
    required this.extended,
    required this.auth,
  });

  final List<NavGroup> groups;
  final String location;
  final bool extended;
  final AuthState? auth;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: extended ? 220 : 72,
      child: Column(
        children: [
          _RailHeader(extended: extended),
          Expanded(
            child: SingleChildScrollView(
              child: _GroupedNavList(
                groups: groups,
                location: location,
                extended: extended,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: _AccountButton(auth: auth, extended: extended),
          ),
        ],
      ),
    );
  }
}

/// The grouped destination list shared by the rail and the phone "More" drawer.
/// Renders a collapsible header per section (when [extended]) followed by its
/// destination tiles. When not [extended] (icon-only rail) collapsing is
/// disabled and groups are separated by thin dividers instead.
class _GroupedNavList extends ConsumerWidget {
  const _GroupedNavList({
    required this.groups,
    required this.location,
    required this.extended,
    this.onNavigate,
  });

  final List<NavGroup> groups;
  final String location;
  final bool extended;

  /// Called after navigating (e.g. to close the drawer). No-op for the rail.
  final VoidCallback? onNavigate;

  bool _isSelected(NavDestination d) => location.startsWith(d.path);

  /// A destination counts as "active" for group/child purposes when it or one
  /// of its sub-pages is the current page.
  bool _isActive(NavDestination d) =>
      _isSelected(d) || d.children.any(_isSelected);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final collapsed = ref.watch(navCollapsedGroupsProvider);
    final children = <Widget>[];

    for (var i = 0; i < groups.length; i++) {
      final g = groups[i];
      final hasActive = g.destinations.any(_isActive);
      // Collapsing only applies to the extended layout; the active group is
      // always shown so the current page is never hidden.
      final isCollapsed = extended && collapsed.contains(g.label) && !hasActive;

      if (extended) {
        children.add(_NavGroupHeader(
          label: g.label,
          collapsed: isCollapsed,
          onTap: () {
            final next = {...collapsed};
            if (!next.remove(g.label)) next.add(g.label);
            ref.read(navCollapsedGroupsProvider.notifier).state = next;
          },
        ));
      } else if (i > 0) {
        children.add(const Divider(height: 12, indent: 12, endIndent: 12));
      }

      if (!isCollapsed) {
        for (final d in g.destinations) {
          children.add(_NavTile(
            destination: d,
            selected: _isSelected(d),
            extended: extended,
            onTap: () {
              onNavigate?.call();
              context.go(d.path);
            },
          ));
          // Sub-pages appear only while their section is where you are, so a
          // page you're nowhere near never takes up a menu slot.
          if (d.children.isNotEmpty && _isActive(d)) {
            for (final c in d.children) {
              children.add(_NavTile(
                destination: c,
                selected: _isSelected(c),
                extended: extended,
                isChild: true,
                onTap: () {
                  onNavigate?.call();
                  context.go(c.path);
                },
              ));
            }
          }
        }
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

/// A tappable section header with a collapse/expand chevron.
class _NavGroupHeader extends StatelessWidget {
  const _NavGroupHeader({
    required this.label,
    required this.collapsed,
    required this.onTap,
  });

  final String label;
  final bool collapsed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 12, 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label.toUpperCase(),
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                  color: AppColors.charcoal500,
                ),
              ),
            ),
            Icon(
              collapsed
                  ? Icons.chevron_right_rounded
                  : Icons.expand_more_rounded,
              size: 18,
              color: AppColors.charcoal400,
            ),
          ],
        ),
      ),
    );
  }
}

/// A single navigation destination. Selected state uses a [AppColors.brand100]
/// pill with [AppColors.brand700] icon/label (matching the M3 selection pill).
class _NavTile extends StatelessWidget {
  const _NavTile({
    required this.destination,
    required this.selected,
    required this.extended,
    required this.onTap,
    this.isChild = false,
  });

  /// A sub-page: indented under its parent, with a smaller icon and lighter
  /// label so the hierarchy reads at a glance.
  final bool isChild;

  final NavDestination destination;
  final bool selected;
  final bool extended;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected
        ? AppColors.brand700
        : isChild
            ? AppColors.charcoal500
            : AppColors.charcoal700;
    final icon = Icon(
      selected ? destination.selectedIcon : destination.icon,
      size: isChild ? 19 : 22,
      color: color,
    );

    final tile = Padding(
      padding: EdgeInsets.only(
        left: extended ? (isChild ? 30 : 12) : 10,
        right: extended ? 12 : 10,
        top: 2,
        bottom: 2,
      ),
      child: Material(
        color: selected ? AppColors.brand100 : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: extended ? 12 : 0,
              vertical: isChild ? 9 : 11,
            ),
            child: extended
                ? Row(
                    children: [
                      icon,
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          destination.label,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: color,
                            fontSize: isChild ? 13.5 : null,
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  )
                : Center(child: icon),
          ),
        ),
      ),
    );

    return extended ? tile : Tooltip(message: destination.label, child: tile);
  }
}

/// Phone "More" drawer: the same grouped, collapsible list as the rail.
class _AppDrawer extends StatelessWidget {
  const _AppDrawer({required this.groups, required this.location});
  final List<NavGroup> groups;
  final String location;

  @override
  Widget build(BuildContext context) {
    return Drawer(
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 24, 16, 12),
              child: Text(
                'Menu',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                child: _GroupedNavList(
                  groups: groups,
                  location: location,
                  extended: true,
                  onNavigate: () => Navigator.pop(context),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AccountButton extends ConsumerWidget {
  const _AccountButton({required this.auth, required this.extended});
  final AuthState? auth;
  final bool extended;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = auth?.user?.name ?? 'Account';
    final initials = name.isNotEmpty ? name.trim()[0].toUpperCase() : '?';
    // Web-only "Check for updates" — reachable by every role (cashiers can't
    // open admin Settings). The dot/label light up when a release is offered.
    final updateAvailable = kIsWeb && ref.watch(updateAvailableProvider);
    final latest =
        ref.watch(appUpdateStatusProvider).valueOrNull?.latestVersion ?? '';

    return PopupMenuButton<String>(
      tooltip: name,
      onSelected: (v) async {
        if (v == 'logout') {
          await ref.read(authControllerProvider.notifier).logout();
        } else if (v == 'check_update') {
          await showUpdateFlow(context);
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(
          enabled: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
              if (auth?.user?.email != null)
                Text(auth!.user!.email,
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal500)),
            ],
          ),
        ),
        const PopupMenuDivider(),
        if (kIsWeb)
          PopupMenuItem(
            value: 'check_update',
            child: Row(children: [
              Icon(
                  updateAvailable
                      ? Icons.system_update_rounded
                      : Icons.refresh_rounded,
                  size: 18),
              const SizedBox(width: 10),
              Text(updateAvailable && latest.isNotEmpty
                  ? 'Update now (v$latest)'
                  : 'Check for updates'),
            ]),
          ),
        if (kIsWeb) const PopupMenuDivider(),
        const PopupMenuItem(
          value: 'logout',
          child: Row(children: [
            Icon(Icons.logout_rounded, size: 18),
            SizedBox(width: 10),
            Text('Sign out'),
          ]),
        ),
      ],
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Badge(
            isLabelVisible: updateAvailable,
            backgroundColor: AppColors.brand600,
            child: CircleAvatar(
              radius: 16,
              backgroundColor: AppColors.brand100,
              child: Text(initials,
                  style: const TextStyle(
                      color: AppColors.brand700, fontWeight: FontWeight.w700)),
            ),
          ),
          if (extended) ...[
            const SizedBox(width: 10),
            Flexible(
              child: Text(name,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
          ],
        ],
      ),
    );
  }
}
