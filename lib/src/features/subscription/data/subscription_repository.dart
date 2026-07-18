import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../models/subscription.dart';
import '../../branches/data/branches_repository.dart';

/// Talks to this app's own server (`/api/subscription*`) for subscription
/// status + Paystack renewal — the external hirobase portal is retired.
class SubscriptionRepository {
  SubscriptionRepository(this._api);
  final ApiClient _api;

  Future<SubscriptionSummary> getSummary() => _api.get(
        '/subscription',
        parse: (d) => SubscriptionSummary.fromJson(d as Map<String, dynamic>),
      );

  /// Start a Paystack checkout for the store's minimum term at the price
  /// configured in the System console.
  Future<PaystackInit> startCheckout({
    required String email,
    required String callbackUrl,
  }) =>
      _api.post(
        '/subscription/checkout',
        body: {
          'email': email,
          'callbackUrl': callbackUrl,
        },
        parse: (d) => PaystackInit.fromJson(d as Map<String, dynamic>),
      );

  /// Verify + apply a renewal (idempotent fallback to the webhook). Returns
  /// the refreshed summary the server sends back alongside the result.
  Future<SubscriptionSummary> verify(String reference) => _api.get(
        '/subscription/verify/$reference',
        parse: (d) => SubscriptionSummary.fromJson(
          (d as Map<String, dynamic>)['summary'] as Map<String, dynamic>,
        ),
      );
}

final subscriptionRepositoryProvider = Provider<SubscriptionRepository>(
  (ref) => SubscriptionRepository(ref.watch(apiClientProvider)),
);

final subscriptionSummaryProvider =
    FutureProvider.autoDispose<SubscriptionSummary>(
  (ref) {
    // Under per-branch billing this returns the ACTIVE branch's line, so refetch
    // when the branch switches. `x-branch-id` is already attached by
    // branchHeaderSyncProvider (watched here so its side-effect runs first).
    ref.watch(branchHeaderSyncProvider);
    ref.watch(currentBranchProvider);
    return ref.watch(subscriptionRepositoryProvider).getSummary();
  },
);
