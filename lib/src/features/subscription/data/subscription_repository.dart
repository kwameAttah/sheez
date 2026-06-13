import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/portal_api_client.dart';
import '../../../models/subscription.dart';

/// Talks to the hirobase-admin portal tenant API for subscription + invoices +
/// Paystack checkout. See portal `src/app/api/v1/tenant/*`.
class SubscriptionRepository {
  SubscriptionRepository(this._api);
  final PortalApiClient _api;

  Future<SubscriptionSummary> getSummary() async {
    final json = await _api.get('/subscription');
    return SubscriptionSummary.fromJson(json);
  }

  /// Start a recurring Paystack subscription for [planId] / [billingCycle].
  Future<PaystackInit> startCheckout({
    required String planId,
    required String billingCycle,
    required String callbackUrl,
  }) async {
    final json = await _api.post(
      '/subscription/checkout',
      body: {
        'planId': planId,
        'billingCycle': billingCycle,
        'callbackUrl': callbackUrl,
      },
    );
    return PaystackInit.fromJson(json);
  }

  /// One-off Paystack payment to settle an outstanding invoice.
  Future<PaystackInit> payInvoice({
    required String invoiceId,
    required String callbackUrl,
  }) async {
    final json = await _api.post(
      '/invoices/$invoiceId/pay',
      body: {'callbackUrl': callbackUrl},
    );
    return PaystackInit.fromJson(json);
  }

  /// Verify + reconcile a transaction (idempotent fallback to the webhook).
  Future<bool> verify(String reference) async {
    final json = await _api.get('/payments/$reference/verify');
    return json['success'] == true;
  }
}

final subscriptionRepositoryProvider = Provider<SubscriptionRepository>(
  (ref) => SubscriptionRepository(ref.watch(portalApiClientProvider)),
);

final subscriptionSummaryProvider =
    FutureProvider.autoDispose<SubscriptionSummary>(
  (ref) => ref.watch(subscriptionRepositoryProvider).getSummary(),
);
