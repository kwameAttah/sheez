import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../models/subscription.dart';

/// Talks to this app's own server (`/api/subscription*`) for subscription
/// status + Paystack renewal — the external hirobase portal is retired.
class SubscriptionRepository {
  SubscriptionRepository(this._api);
  final ApiClient _api;

  Future<SubscriptionSummary> getSummary() => _api.get(
        '/subscription',
        parse: (d) => SubscriptionSummary.fromJson(d as Map<String, dynamic>),
      );

  /// Start a Paystack checkout for one billing cycle (MONTHLY | ANNUAL) at the
  /// price configured for this store in the System console.
  Future<PaystackInit> startCheckout({
    required String billingCycle,
    required String email,
    required String callbackUrl,
  }) =>
      _api.post(
        '/subscription/checkout',
        body: {
          'billingCycle': billingCycle,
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
  (ref) => ref.watch(subscriptionRepositoryProvider).getSummary(),
);
