import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/widgets/async_value_view.dart';

/// Wraps every Pre-Orders page. The module is a per-tenant platform entitlement
/// (`private_orders`); when the tenant isn't entitled this gate replaces the
/// page with an explainer instead of a router redirect — flags load async and a
/// redirect would bounce legitimate users while the fetch is still in flight.
class PreOrdersModuleGate extends ConsumerWidget {
  const PreOrdersModuleGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final flags = ref.watch(featureFlagsProvider);
    if (flags.isLoading && !flags.hasValue) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (flags.hasError && !flags.hasValue) {
      return Scaffold(
        body: ErrorState(
          message: 'Could not load your feature settings.',
          onRetry: () => ref.invalidate(featureFlagsProvider),
        ),
      );
    }
    if (ref.watch(privateOrderingEntitledProvider)) return child;
    return Scaffold(
      body: EmptyState(
        title: "Pre-Orders isn't enabled",
        message: 'This store is not set up for link-only pre-ordering. '
            'Contact support to enable it.',
        icon: Icons.event_note_outlined,
        action: FilledButton.icon(
          onPressed: () => context.go('/dashboard'),
          icon: const Icon(Icons.space_dashboard_outlined, size: 18),
          label: const Text('Go to Dashboard'),
        ),
      ),
    );
  }
}
