import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/auth/application/auth_controller.dart';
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

/// Resolved feature flags for the session. Cached for the session (no
/// autoDispose) since it changes rarely and is read from several screens, but
/// keyed to the signed-in tenant so a tenant switch (logout → login) refetches
/// instead of serving the previous tenant's flags.
final featureFlagsProvider = FutureProvider<Map<String, bool>>((ref) {
  ref.watch(currentTenantIdProvider); // rebuild on tenant switch (logout → login)
  return ref.watch(featureFlagsRepositoryProvider).resolve();
});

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

/// Whether this tenant is entitled to the Pre-Orders (link-only private
/// ordering) module — mirrors the server `private_orders` platform feature.
/// Defaults to `false` while flags load / on failure, so the whole section
/// stays hidden until entitlement is known (opt-in module).
final privateOrderingEntitledProvider = Provider<bool>((ref) {
  return ref.watch(featureFlagsProvider).maybeWhen(
        data: (flags) => flags['private_orders'] ?? false,
        orElse: () => false,
      );
});

/// Whether this tenant is entitled to the Abandoned Checkouts recovery board
/// (online orders the customer never paid for). Mirrors the server
/// `abandoned_checkouts` platform feature. Defaults to `false` while flags load
/// / on failure, so the section stays hidden until entitlement is known — the
/// server 403s the API regardless, this only keeps a dead nav item from
/// flickering into view.
final abandonedCheckoutsEntitledProvider = Provider<bool>((ref) {
  return ref.watch(featureFlagsProvider).maybeWhen(
        data: (flags) => flags['abandoned_checkouts'] ?? false,
        orElse: () => false,
      );
});

/// Whether this tenant has the Finance accounting module (double-entry ledger,
/// periods, journals, trial balance). Mirrors the server `finance_accounting`
/// platform feature — OFF by default, switched on per store in the System
/// console. Defaults to `false` while flags load / on failure, so the
/// Accounting section stays hidden until entitlement is known; the server 403s
/// every `/api/accounting` route regardless.
final financeAccountingEntitledProvider = Provider<bool>((ref) {
  return ref.watch(featureFlagsProvider).maybeWhen(
        data: (flags) => flags['finance_accounting'] ?? false,
        orElse: () => false,
      );
});

/// Whether this tenant has the WhatsApp inbox (the shop's own WhatsApp number,
/// read and answered inside the app). Mirrors the server `whatsapp_inbox`
/// platform feature — OFF by default, switched on per store in the System
/// console. Defaults to `false` while flags load / on failure, so the inbox
/// stays hidden until entitlement is known; the server 403s every
/// `/api/whatsapp-inbox` route regardless.
final whatsappInboxEntitledProvider = Provider<bool>((ref) {
  return ref.watch(featureFlagsProvider).maybeWhen(
        data: (flags) => flags['whatsapp_inbox'] ?? false,
        orElse: () => false,
      );
});

/// Whether this tenant has Meal programmes (schools and companies it feeds).
/// Mirrors the server `meal_programmes` platform feature — OFF by default,
/// switched on per store in the System console. Defaults to `false` while flags
/// load / on failure; the server 403s `/api/meal-programmes` regardless.
final mealProgrammesEntitledProvider = Provider<bool>((ref) {
  return ref.watch(featureFlagsProvider).maybeWhen(
        data: (flags) => flags['meal_programmes'] ?? false,
        orElse: () => false,
      );
});

/// Whether this tenant is entitled to Custom Domains (white-label — running the
/// whole app on the tenant's own host). Mirrors the server `custom_domain`
/// platform feature (the same key `domainService` gates provisioning on).
/// Defaults to `false` while flags load / on failure, so the domain surfaces
/// stay hidden until entitlement is known (paid add-on, opt-in).
final customDomainEntitledProvider = Provider<bool>((ref) {
  return ref.watch(featureFlagsProvider).maybeWhen(
        data: (flags) => flags['custom_domain'] ?? false,
        orElse: () => false,
      );
});

/// Entitlement lookup for the default-ON module flags (gifts, feedback, SMS
/// marketing, delivery, kitchen, finance). Unlike the opt-in
/// [privateOrderingEntitledProvider], these default to `true` while the flags
/// are loading, when the fetch fails (offline mode must not strip the nav),
/// and when the key hasn't been seeded server-side yet — a module only
/// disappears once the server has positively said it's off.
final defaultOnFlagProvider = Provider.family<bool, String>((ref, key) {
  return ref.watch(featureFlagsProvider).maybeWhen(
        data: (flags) => flags[key] ?? true,
        orElse: () => true,
      );
});
