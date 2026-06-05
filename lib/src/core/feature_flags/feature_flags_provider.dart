import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/api_client.dart';
import '../providers.dart';

/// Reads the tenant's resolved feature flags from the server
/// (`GET /api/feature-flags/resolve` → `{ <flagKey>: bool }`). The same flags
/// drive server-side routing (e.g. whether public orders hit the kitchen
/// display), so the client reads them to keep its UX in sync.
class FeatureFlagsRepository {
  FeatureFlagsRepository(this._api);
  final ApiClient _api;

  Future<Map<String, bool>> resolve() => _api.get<Map<String, bool>>(
        '/feature-flags/resolve',
        parse: (d) => (d as Map<String, dynamic>? ?? const {})
            .map((k, v) => MapEntry(k, v == true)),
      );
}

final featureFlagsRepositoryProvider = Provider<FeatureFlagsRepository>(
  (ref) => FeatureFlagsRepository(ref.watch(apiClientProvider)),
);

/// Resolved feature flags for the session. Fetched once and cached (no
/// autoDispose) — it changes rarely and is read from several screens.
final featureFlagsProvider = FutureProvider<Map<String, bool>>(
  (ref) => ref.watch(featureFlagsRepositoryProvider).resolve(),
);

/// Whether the kitchen display (KDS) is enabled for this tenant.
///
/// Mirrors the server's `kitchen_orders` flag. Defaults to `true` (KDS-centric
/// behaviour) while the flags are loading or if the fetch fails, so the cashier
/// always gets a valid payment flow; the dine-in/pickup fulfillment selector is
/// an additive affordance shown only when the kitchen is known to be off.
final kitchenOrdersEnabledProvider = Provider<bool>((ref) {
  return ref.watch(featureFlagsProvider).maybeWhen(
        data: (flags) => flags['kitchen_orders'] ?? false,
        orElse: () => true,
      );
});
