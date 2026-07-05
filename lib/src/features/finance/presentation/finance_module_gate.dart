import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../auth/application/auth_controller.dart';
import '../../settings/data/settings_repository.dart';

/// Wraps every Expenses-module page (Expenses, Daily Cash, Budgets, Vendors).
///
/// The module is an opt-in store setting (`financeModuleEnabled`); when it is
/// off this gate replaces the page with an explainer instead of a router
/// redirect — settings load asynchronously, and a redirect would bounce
/// legitimate users while the fetch is still in flight on a cold start.
class FinanceModuleGate extends ConsumerWidget {
  const FinanceModuleGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(storeSettingsProvider);
    if (settings.isLoading && !settings.hasValue) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    // A failed settings fetch must not masquerade as "module off".
    if (settings.hasError && !settings.hasValue) {
      return Scaffold(
        body: ErrorState(
          message: 'Could not load store settings.',
          onRetry: () => ref.invalidate(storeSettingsProvider),
        ),
      );
    }
    // Platform entitlement first: when a System Admin has switched the module
    // off for this tenant, even the owner's own toggle can't bring it back —
    // and the explainer must not send anyone to a Settings row that is hidden.
    if (!ref.watch(defaultOnFlagProvider('finance_module'))) {
      return Scaffold(
        body: EmptyState(
          title: "Finance module isn't enabled",
          message: 'This module is turned off for this store. '
              'Contact support to enable it.',
          icon: Icons.account_balance_wallet_outlined,
          action: FilledButton.icon(
            onPressed: () => context.go('/dashboard'),
            icon: const Icon(Icons.space_dashboard_outlined, size: 18),
            label: const Text('Go to Dashboard'),
          ),
        ),
      );
    }
    if (ref.watch(financeModuleEnabledProvider)) return child;

    final isAdmin =
        ref.watch(authControllerProvider).valueOrNull?.user?.isAdmin ?? false;
    return Scaffold(
      body: EmptyState(
        title: 'Expenses module is turned off',
        message: isAdmin
            ? 'Turn it on under Settings → POS & feature toggles to track '
                'expenses, daily cash, budgets and vendors.'
            : 'An admin can enable it in Settings.',
        icon: Icons.account_balance_wallet_outlined,
        action: Wrap(
          spacing: 10,
          runSpacing: 10,
          alignment: WrapAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: () => context.go('/dashboard'),
              icon: const Icon(Icons.space_dashboard_outlined, size: 18),
              label: const Text('Go to Dashboard'),
            ),
            if (isAdmin)
              OutlinedButton.icon(
                onPressed: () => context.go('/settings'),
                icon: const Icon(Icons.settings_outlined, size: 18),
                label: const Text('Open Settings'),
              ),
          ],
        ),
      ),
    );
  }
}
