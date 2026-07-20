import '../../../core/utils/json_utils.dart';
import '../../storefront/data/public_api_client.dart';
import 'pre_order_models.dart';

/// Data access for the customer-facing **link-only pre-ordering** endpoints.
/// One method per route in `client/src/api/private-order.ts`; every call is
/// scoped to a store [slug] + unguessable link [token] and goes through
/// [PublicApiClient] (no auth / no branch header), base-pathed at `/p/:slug/:token`.
class PreOrderRepository {
  PreOrderRepository(this._api, this.slug, this.token);

  final PublicApiClient _api;
  final String slug;
  final String token;

  String get _base => '/p/$slug/$token';

  Future<PreOrderConfig> getConfig() => _api.get(
        '$_base/config',
        parse: (d) => PreOrderConfig.fromJson(d as Map<String, dynamic>),
      );

  Future<List<DayAvailability>> getAvailability(String month) => _api.get(
        '$_base/availability',
        query: {'month': month},
        parse: (d) => asMapList(d).map(DayAvailability.fromJson).toList(),
      );

  Future<PreOrderDayMenu> getMenu(String date) => _api.get(
        '$_base/menu',
        query: {'date': date},
        parse: (d) => PreOrderDayMenu.fromJson(d as Map<String, dynamic>),
      );

  Future<PreOrderResponse> createOrder(PreOrderInput input) => _api.post(
        '$_base/orders',
        body: input.toJson(),
        parse: (d) => PreOrderResponse.fromJson(d as Map<String, dynamic>),
      );

  /// Multi-day checkout: one submission covering several delivery days, each a
  /// separate order linked by a shared batchId.
  Future<PreOrderBatchResponse> createBatch(PreOrderBatchInput input) => _api.post(
        '$_base/orders/batch',
        body: input.toJson(),
        parse: (d) => PreOrderBatchResponse.fromJson(d as Map<String, dynamic>),
      );

  Future<PreOrderTracked> trackOrder(String code) => _api.get(
        '$_base/orders/${Uri.encodeComponent(code)}',
        parse: (d) => PreOrderTracked.fromJson(d as Map<String, dynamic>),
      );

  /// Customer self-cancel — the code in the path is the auth. [method] chooses a
  /// cash 'REFUND' (default) or store 'CREDIT' when the policy offers it.
  Future<PreOrderCancelResult> cancelOrder(String code, {String? method}) =>
      _api.post(
        '$_base/orders/${Uri.encodeComponent(code)}/cancel',
        body: {if (method != null) 'method': method},
        parse: (d) => PreOrderCancelResult.fromJson(d as Map<String, dynamic>),
      );

  Future<PaymentInitResult> initializePayment(String orderId, num amount) =>
      _api.post(
        '$_base/payments/initialize',
        body: {'orderId': orderId, 'amount': amount},
        parse: (d) => PaymentInitResult.fromJson(d as Map<String, dynamic>),
      );

  /// One Paystack charge covering a whole multi-day batch.
  Future<PaymentInitResult> initializeBatchPayment(String batchId, {String? email}) =>
      _api.post(
        '$_base/payments/initialize-batch',
        body: {
          'batchId': batchId,
          if (email != null && email.isNotEmpty) 'email': email,
        },
        parse: (d) => PaymentInitResult.fromJson(d as Map<String, dynamic>),
      );

  Future<PaymentVerifyResult> verifyPayment(String reference) => _api.post(
        '$_base/payments/verify',
        body: {'reference': reference},
        parse: (d) => PaymentVerifyResult.fromJson(d as Map<String, dynamic>),
      );
}
