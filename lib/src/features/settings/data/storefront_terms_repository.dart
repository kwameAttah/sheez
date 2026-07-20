import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../auth/application/auth_controller.dart';
import 'storefront_terms.dart';

/// Reads/writes the tenant's storefront Terms of Service + Refund Policy
/// (`/api/storefront-terms`). Admin-only (guarded by `settings.edit` server-side).
class StorefrontTermsRepository {
  StorefrontTermsRepository(this._api);
  final ApiClient _api;

  Future<StorefrontTerms> get() => _api.get<StorefrontTerms>(
        '/storefront-terms',
        parse: (d) => StorefrontTerms.fromJson(d as Map<String, dynamic>),
      );

  Future<StorefrontTerms> update(Map<String, dynamic> patch) =>
      _api.put<StorefrontTerms>(
        '/storefront-terms',
        body: patch,
        parse: (d) => StorefrontTerms.fromJson(d as Map<String, dynamic>),
      );
}

final storefrontTermsRepositoryProvider = Provider<StorefrontTermsRepository>(
  (ref) => StorefrontTermsRepository(ref.watch(apiClientProvider)),
);

/// The tenant's storefront terms — used by the settings editor.
final storefrontTermsProvider = FutureProvider<StorefrontTerms>((ref) {
  ref.watch(currentTenantIdProvider); // rebuild on tenant switch
  return ref.watch(storefrontTermsRepositoryProvider).get();
});
