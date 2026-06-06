import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../application/offline_providers.dart';

/// Routes that may be used while offline (when offline mode is enabled).
const _offlineAllowedRoutes = {'/pos', '/sales'};

/// Wraps a routed page: when the device is offline and the page isn't one of the
/// offline-allowed routes (or offline mode is disabled), it swaps the page
/// content for [ConnectionRequiredScreen]. Keeps the URL and the app chrome, and
/// auto-restores the page the moment connectivity returns.
class OfflineGate extends ConsumerWidget {
  const OfflineGate({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // `connectivity_plus` link state; default to online while it's resolving so
    // we never flash the gate on a normal (connected) launch.
    final online = ref.watch(connectivityProvider).valueOrNull ?? true;
    if (online) return child;

    final offlineMode = ref.watch(offlineModeEnabledProvider);
    final allowed = offlineMode && _offlineAllowedRoutes.contains(location);
    return allowed ? child : const ConnectionRequiredScreen();
  }
}

/// Full-screen "you're offline, this page needs internet" message. Shown for
/// non-POS/Sales pages while offline. POS + Sales remain reachable.
class ConnectionRequiredScreen extends ConsumerWidget {
  const ConnectionRequiredScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final offlineMode = ref.watch(offlineModeEnabledProvider);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: const BoxDecoration(
                color: AppColors.cream100,
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.wifi_off_rounded,
                  size: 44, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 20),
            Text("You're offline",
                style: AppTypography.display(size: 22),
                textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(
              offlineMode
                  ? 'This page needs an internet connection. The POS and Sales pages stay available while offline.'
                  : 'This page needs an internet connection. It will come back automatically once you reconnect.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.charcoal500, height: 1.4),
            ),
            const SizedBox(height: 24),
            if (offlineMode)
              FilledButton.icon(
                onPressed: () => context.go('/pos'),
                icon: const Icon(Icons.point_of_sale_rounded),
                label: const Text('Go to POS'),
              ),
          ],
        ),
      ),
    );
  }
}
