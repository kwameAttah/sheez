import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/async_value_view.dart';
import '../application/acting_tenant_controller.dart';
import 'tenant_picker.dart';

/// Gate for per-store console surfaces. Platform staff belong to no store, so
/// tabs that configure ONE store (flags, subscription, wallet, payouts…) show
/// a "choose a store" prompt until one is picked — there is no home-store
/// fallback. Once a store is acting (console pick or support session), the
/// child renders and every API call rides the x-acting-tenant header.
class RequiresStore extends ConsumerWidget {
  const RequiresStore({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final acting = ref.watch(actingTenantControllerProvider).valueOrNull;
    if (acting != null) return child;

    return EmptyState(
      title: 'Choose a store',
      message:
          'This section manages one store. Pick which store to manage — the '
          'Stores tab lists them all with their billing state.',
      icon: Icons.storefront_outlined,
      action: FilledButton.icon(
        onPressed: () => showDialog<void>(
          context: context,
          builder: (_) => const TenantPickerDialog(),
        ),
        icon: const Icon(Icons.search_rounded, size: 18),
        label: const Text('Choose store'),
      ),
    );
  }
}
