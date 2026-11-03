import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../widgets/async_value_view.dart';
import 'feature_flags_provider.dart';

/// Wraps a module page whose availability is a default-ON platform flag a
/// System Admin can switch off per tenant (gifts, feedback, SMS marketing,
/// delivery, kitchen). The nav already hides these paths when the flag is off;
/// this gate covers deep links. Mirrors [PreOrdersModuleGate]'s three phases —
/// in particular a FAILED flags fetch shows a retry, never a false "module
/// off" (and while loading, [defaultOnFlagProvider] already defaults to on).
class FeatureModuleGate extends ConsumerWidget {
  const FeatureModuleGate({
    super.key,
    required this.flagKey,
    required this.title,
    required this.icon,
    required this.child,
    this.defaultOn = true,
  });

  final String flagKey;

  /// Module name shown in the "turned off" explainer, e.g. `Gift packages`.
  final String title;
  final IconData icon;
  final Widget child;

  /// `false` for an opt-in module (OFF unless the server positively says the
  /// flag is on — e.g. `finance_accounting`); `true` for the default-ON module
  /// flags, which only hide once the server says they are off.
  final bool defaultOn;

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
    final on = defaultOn
        ? ref.watch(defaultOnFlagProvider(flagKey))
        : (flags.valueOrNull?[flagKey] ?? false);
    if (on) return child;
    return Scaffold(
      body: EmptyState(
        title: "$title isn't enabled",
        message: 'This module is turned off for this store. '
            'Contact support to enable it.',
        icon: icon,
        action: FilledButton.icon(
          onPressed: () => context.go('/dashboard'),
          icon: const Icon(Icons.space_dashboard_outlined, size: 18),
          label: const Text('Go to Dashboard'),
        ),
      ),
    );
  }
}
