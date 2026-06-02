import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../models/enums.dart';
import '../../auth/application/auth_controller.dart';
import 'nav_destinations.dart';

/// Adaptive chrome around the routed page:
///  - phones (< 720): bottom [NavigationBar] + a drawer for overflow
///  - tablets (720–1100): collapsed [NavigationRail]
///  - desktop (> 1100): extended [NavigationRail] with labels
class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.child, required this.location});

  final Widget child;
  final String location;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authControllerProvider).valueOrNull;
    final role = auth?.user?.role ?? UserRole.cashier;
    final destinations =
        primaryDestinations.where((d) => d.visibleFor(role)).toList();

    final selectedIndex = _selectedIndex(destinations);

    void go(int index) => context.go(destinations[index].path);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final isPhone = width < 720;
        final extended = width >= 1100;

        if (isPhone) {
          return Scaffold(
            appBar: _MobileAppBar(auth: auth),
            drawer: _AppDrawer(destinations: destinations, location: location),
            body: child,
            bottomNavigationBar: NavigationBar(
              selectedIndex: selectedIndex.clamp(0, destinations.length - 1),
              onDestinationSelected: go,
              destinations: [
                for (final d in destinations)
                  NavigationDestination(
                    icon: Icon(d.icon),
                    selectedIcon: Icon(d.selectedIcon),
                    label: d.label,
                  ),
              ],
            ),
          );
        }

        return Scaffold(
          body: Row(
            children: [
              NavigationRail(
                extended: extended,
                minExtendedWidth: 212,
                selectedIndex: selectedIndex < 0 ? null : selectedIndex,
                onDestinationSelected: go,
                leading: _RailHeader(extended: extended),
                trailing: Expanded(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _AccountButton(auth: auth, extended: extended),
                    ),
                  ),
                ),
                destinations: [
                  for (final d in destinations)
                    NavigationRailDestination(
                      icon: Icon(d.icon),
                      selectedIcon: Icon(d.selectedIcon),
                      label: Text(d.label),
                    ),
                ],
              ),
              const VerticalDivider(width: 1),
              Expanded(child: child),
            ],
          ),
        );
      },
    );
  }

  int _selectedIndex(List<NavDestination> destinations) {
    final i = destinations.indexWhere((d) => location.startsWith(d.path));
    return i;
  }
}

class _RailHeader extends StatelessWidget {
  const _RailHeader({required this.extended});
  final bool extended;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                  colors: [AppColors.brand400, AppColors.brand600]),
              borderRadius: BorderRadius.circular(11),
            ),
            child: const Icon(Icons.restaurant_rounded, color: Colors.white, size: 20),
          ),
          if (extended) ...[
            const SizedBox(width: 10),
            Text('Foodbase', style: AppTypography.display(size: 20)),
          ],
        ],
      ),
    );
  }
}

class _MobileAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _MobileAppBar({required this.auth});
  final AuthState? auth;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return AppBar(
      title: Text(auth?.tenant?.name ?? 'Foodbase'),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: _AccountButton(auth: auth, extended: false),
        ),
      ],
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
