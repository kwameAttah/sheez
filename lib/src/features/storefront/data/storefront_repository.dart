import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'public_api_client.dart';
import 'storefront_models.dart';

/// Data access for the public storefront. One method per endpoint in
/// `client/src/api/public.ts`; every call is scoped to a store [slug] and goes
/// through [PublicApiClient] (no auth / no branch header).
class StorefrontRepository {
  StorefrontRepository(this._api);
  final PublicApiClient _api;

  String _base(String slug) => '/public/$slug';

  // ---- discovery ----

  Future<PublicFeatures> features(String slug) => _api.get(
        '${_base(slug)}/features',
        parse: (d) => PublicFeatures.fromJson(d as Map<String, dynamic>),
      );

  Future<StoreBranding> branding(String slug) => _api.get(
        '${_base(slug)}/branding',
        parse: (d) => StoreBranding.fromJson(d as Map<String, dynamic>),
      );

  Future<MenuResponse> menu(String slug) => _api.get(
        '${_base(slug)}/menu',
        parse: (d) => MenuResponse.fromJson(d as Map<String, dynamic>),
      );

  /// Active delivery zones for this store (read from `storefront-config`). Empty
  /// when the tenant has none — the checkout then hides the zone picker.
  Future<List<DeliveryZone>> deliveryZones(String slug) => _api.get(
        '${_base(slug)}/storefront-config',
        parse: (d) {
          final zones = d is Map<String, dynamic> ? d['deliveryZones'] : null;
          return (zones as List? ?? const [])
              .whereType<Map<String, dynamic>>()
              .map(DeliveryZone.fromJson)
              .toList();
        },
      );

  // ---- ordering ----

  Future<PublicOrderResponse> createOrder(
    String slug, {
    required StoreOrderType orderType,
    required String name,
    required String phone,
    String? address,
    required List<PublicOrderLine> items,
    String? notes,
    String? couponCode,
    String? sessionId,
    String? deliveryZoneId,
    String paymentMethod = PayMethod.cash,
    // Set when the tenant has terms enabled: the customer ticked "I agree" and
    // this is the policy version they saw. Enforced + recorded server-side.
    int? termsAcceptedVersion,
  }) =>
      _api.post(
        '${_base(slug)}/orders',
        body: {
          'orderType': orderType.wire,
          if (deliveryZoneId != null && deliveryZoneId.isNotEmpty)
            'deliveryZoneId': deliveryZoneId,
          'customer': {
            'name': name,
            'phone': phone,
            if (address != null && address.trim().isNotEmpty)
              'address': address.trim(),
          },
          'items': items.map((l) => l.toJson()).toList(),
          if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
          if (couponCode != null && couponCode.trim().isNotEmpty)
            'couponCode': couponCode.trim(),
          if (sessionId != null) 'sessionId': sessionId,
          'paymentMethod': paymentMethod,
          if (termsAcceptedVersion != null)
            'termsAcceptance': {'accepted': true, 'version': termsAcceptedVersion},
        },
        parse: (d) => PublicOrderResponse.fromJson(d as Map<String, dynamic>),
      );

  Future<OrderTrackingResponse> trackOrder(String slug, String orderNumber) =>
      _api.get(
        '${_base(slug)}/orders/${Uri.encodeComponent(orderNumber)}',
        parse: (d) => OrderTrackingResponse.fromJson(d as Map<String, dynamic>),
      );

  Future<CouponValidationResult> validateCoupon(
    String slug, {
    required String code,
    double? cartSubtotal,
    int? cartItemCount,
    List<String>? cartProductIds,
    List<String>? cartCategoryIds,
    List<Map<String, dynamic>>? cartItems,
    double? deliveryFee,
  }) =>
      _api.post(
        '${_base(slug)}/coupons/validate',
        body: {
          'code': code,
          if (deliveryFee != null) 'deliveryFee': deliveryFee,
          if (cartSubtotal != null) 'cartSubtotal': cartSubtotal,
          if (cartItemCount != null) 'cartItemCount': cartItemCount,
          if (cartProductIds != null) 'cartProductIds': cartProductIds,
          if (cartCategoryIds != null) 'cartCategoryIds': cartCategoryIds,
          if (cartItems != null && cartItems.isNotEmpty) 'cartItems': cartItems,
        },
        parse: (d) =>
            CouponValidationResult.fromJson(d as Map<String, dynamic>),
      );

  // ---- gifts ----

  Future<List<PublicGiftPackage>> giftPackages(String slug) => _api.get(
        '${_base(slug)}/gift-packages',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(PublicGiftPackage.fromJson)
            .toList(),
      );

  Future<GiftOrderResponse> createGiftOrder(
    String slug, {
    required List<({String giftPackageId, int quantity})> packages,
    required String senderName,
    required String senderPhone,
    required String receiverName,
    required String receiverPhone,
    required String receiverAddress,
    String? cardMessage,
    String? occasion,
    String? deliveryDate,
    String? couponCode,
    String? sessionId,
    String paymentMethod = PayMethod.cash,
  }) =>
      _api.post(
        '${_base(slug)}/gift-orders',
        body: {
          'packages': packages
              .map((p) =>
                  {'giftPackageId': p.giftPackageId, 'quantity': p.quantity})
              .toList(),
          'sender': {'name': senderName, 'phone': senderPhone},
          'receiver': {
            'name': receiverName,
            'phone': receiverPhone,
            'address': receiverAddress,
          },
          if (cardMessage != null && cardMessage.trim().isNotEmpty)
            'cardMessage': cardMessage.trim(),
          if (occasion != null && occasion.isNotEmpty) 'occasion': occasion,
          if (deliveryDate != null && deliveryDate.isNotEmpty)
            'deliveryDate': deliveryDate,
          if (couponCode != null && couponCode.trim().isNotEmpty)
            'couponCode': couponCode.trim(),
          if (sessionId != null) 'sessionId': sessionId,
          'paymentMethod': paymentMethod,
        },
        parse: (d) => GiftOrderResponse.fromJson(d as Map<String, dynamic>),
      );

  // ---- feedback ----

  Future<FeedbackFormData?> feedbackForm(String slug) => _api.get(
        '${_base(slug)}/feedback',
        parse: (d) =>
            d == null ? null : FeedbackFormData.fromJson(d as Map<String, dynamic>),
      );

  Future<void> submitFeedback(
    String slug, {
    required List<({String questionId, String? optionId, String? textResponse})>
        responses,
    String? customerPhone,
    String? orderNumber,
  }) =>
      _api.post<void>(
        '${_base(slug)}/feedback',
        body: {
          'responses': responses
              .map((r) => {
                    'questionId': r.questionId,
                    if (r.optionId != null) 'optionId': r.optionId,
                    if (r.textResponse != null) 'textResponse': r.textResponse,
                  })
              .toList(),
          if (customerPhone != null) 'customerPhone': customerPhone,
          if (orderNumber != null) 'orderNumber': orderNumber,
        },
        parse: (_) {},
      );

  // ---- payments (Paystack) ----

  Future<PaymentInitResult> initializePayment(
    String slug, {
    required String orderId,
    required double amount,
    String? email,
  }) =>
      _api.post(
        '${_base(slug)}/payments/initialize',
        body: {
          'orderId': orderId,
          'amount': amount,
          if (email != null && email.isNotEmpty) 'email': email,
        },
        parse: (d) => PaymentInitResult.fromJson(d as Map<String, dynamic>),
      );

  Future<PaymentVerifyResult> verifyPayment(String slug, String reference) =>
      _api.post(
        '${_base(slug)}/payments/verify',
        body: {'reference': reference},
        parse: (d) => PaymentVerifyResult.fromJson(d as Map<String, dynamic>),
      );

  // ---- analytics (fire-and-forget) ----

  /// One of PAGE_VIEW | MENU_VIEW | CHECKOUT_START | ORDER_PLACED.
  void trackEvent(String slug, String eventType, String sessionId) {
    _api.postSilent(
      '${_base(slug)}/track',
      body: {'sessionId': sessionId, 'eventType': eventType},
    );
  }
}

final storefrontRepositoryProvider = Provider<StorefrontRepository>(
  (ref) => StorefrontRepository(ref.watch(publicApiClientProvider)),
);
