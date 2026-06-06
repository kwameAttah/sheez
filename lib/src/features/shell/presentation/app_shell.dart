import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../models/enums.dart';
import '../../auth/application/auth_controller.dart';
import '../../offline/presentation/offline_banner.dart';
import '../../offline/presentation/sync_status_bar.dart';
import '../../pos/presentation/online_order_alarm_bar.dart';
import '../../roles/data/roles_repository.dart';
import 'nav_destinations.dart';

/// Whether the nav chrome is revealed while on the immersive POS screen.
/// POS hides the rail / bottom bar by default for a full-screen register; the
/// in-page menu button flips this to bring navigation back.
final posMenuRevealedProvider = StateProvider<bool>((_) => false);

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
    final auth = ref.watch(authControllerProvider).valueOrNull;
    final role = auth?.user?.role ?? UserRole.cashier;
    final permissions =
        ref.watch(myPermissionsProvider).valueOrNull ?? const <String>{};

    final primary = primaryDestinations
        .where((d) => d.visibleFor(role, permissions))
        .toList();
    final all = allDestinationsFor(role, permissions);

    final onPos = location.startsWith('/pos');
    final revealed = ref.watch(posMenuRevealedProvider);
    final immersive = onPos && !revealed;
    // Leaving POS clears the reveal so the register is immersive again next time.
    if (!onPos && revealed) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => ref.read(posMenuRevealedProvider.notifier).state = false,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final isPhone = width < 720;
        final extended = width >= 1100;

        if (isPhone) {
          return _PhoneScaffold(
            primary: primary,
            all: all,
            location: location,
            auth: auth,
            immersive: immersive,
            child: child,
          );
        }

        // Immersive POS on tablet/desktop: collapse the rail to a slim strip
        // with just a menu button that brings the full rail back.
        if (immersive) {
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
                            .read(posMenuRevealedProvider.notifier)
                            .state = true,
                      ),
                    ],
                  ),
                ),
                const VerticalDivider(width: 1),
                Expanded(
                  child: Column(
                    children: [
                      const OfflineBanner(),
                      const OnlineOrderAlarmBar(),
                      Expanded(child: child),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        final railIndex = all.indexWhere((d) => location.startsWith(d.path));
        return Scaffold(
          body: Row(
            children: [
              // Scrollable rail (canonical pattern): the ConstrainedBox +
              // IntrinsicHeight let the `Expanded` trailing pin the account
              // button to the bottom while still allowing the destination list
              // to scroll when it is taller than the viewport.
              SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: IntrinsicHeight(
                    child: NavigationRail(
                      extended: extended,
                      minExtendedWidth: 212,
                      selectedIndex: railIndex < 0 ? null : railIndex,
                      onDestinationSelected: (i) => context.go(all[i].path),
                      leading: _RailHeader(extended: extended),
                      trailing: Expanded(
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child:
                                _AccountButton(auth: auth, extended: extended),
                          ),
                        ),
                      ),
                      destinations: [
                        for (final d in all)
                          NavigationRailDestination(
                            icon: Icon(d.icon),
                            selectedIcon: Icon(d.selectedIcon),
                            label: Text(d.label),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: Column(
                  children: [
                    const OfflineBanner(),
                    const OnlineOrderAlarmBar(),
                    Expanded(child: child),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _PhoneScaffold extends StatelessWidget {
  const _PhoneScaffold({
    required this.primary,
    required this.all,
    required this.location,
    required this.auth,
    required this.immersive,
    required this.child,
  });

  final List<NavDestination> primary;
  final List<NavDestination> all;
  final String location;
  final AuthState? auth;
  final bool immersive;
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
              title: Text(auth?.tenant?.name ?? 'goFoodBase'),
              actions: [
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
      drawer: _AppDrawer(destinations: all, location: location),
      body: Column(
        children: [
          const OfflineBanner(),
          const OnlineOrderAlarmBar(),
          Expanded(child: child),
        ],
      ),
      bottomNavigationBar: immersive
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
        ],
      ),
    );
  }
}

class _AppDrawer extends StatelessWidget {
  const _AppDrawer({required this.destinations, required this.location});
  final List<NavDestination> destinations;
  final String location;

  @override
  Widget build(BuildContext context) {
    return NavigationDrawer(
      selectedIndex: destinations.indexWhere((d) => location.startsWith(d.path)),
      onDestinationSelected: (i) {
        Navigator.pop(context);
        context.go(destinations[i].path);
      },
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 24, 16, 12),
          child: Text('Menu'),
        ),
        for (final d in destinations)
          NavigationDrawerDestination(
            icon: Icon(d.icon),
            selectedIcon: Icon(d.selectedIcon),
            label: Text(d.label),
          ),
      ],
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

    return PopupMenuButton<String>(
      tooltip: name,
      onSelected: (v) async {
        if (v == 'logout') {
          await ref.read(authControllerProvider.notifier).logout();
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
          CircleAvatar(
            radius: 16,
            backgroundColor: AppColors.brand100,
            child: Text(initials,
                style: const TextStyle(
                    color: AppColors.brand700, fontWeight: FontWeight.w700)),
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
