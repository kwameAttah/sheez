import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../models/coupon.dart';
import '../../../models/enums.dart';

/// Port of `../client/src/api/coupons.ts`.
class CouponsRepository {
  CouponsRepository(this._api);
  final ApiClient _api;

  Future<Paginated<Coupon>> list({int page = 1}) => _api.getPaginated(
        '/coupons',
        query: {'page': page, 'limit': 50},
        parseItem: Coupon.fromJson,
      );

  /// Create a coupon. [body] is the full editor payload (see CouponEditor).
  Future<Coupon> create(Map<String, dynamic> body) => _api.post<Coupon>(
        '/coupons',
        body: body,
        parse: (d) => Coupon.fromJson(d as Map<String, dynamic>),
      );

  /// Update an existing coupon. `code` cannot change (server-side rule).
  Future<Coupon> update(String id, Map<String, dynamic> body) => _api.put<Coupon>(
        '/coupons/$id',
        body: body,
        parse: (d) => Coupon.fromJson(d as Map<String, dynamic>),
      );

  Future<Coupon> setStatus(String id, CouponStatus status) =>
      _api.patch<Coupon>('/coupons/$id/status',
          body: {'status': status.wire},
          parse: (d) => Coupon.fromJson(d as Map<String, dynamic>));

  Future<void> delete(String id) => _api.delete('/coupons/$id');

  /// Validate a coupon for POS. Money is sent in major currency; the returned
  /// `discountAmount` / `itemDiscount` / `deliveryDiscount` are major currency too.
  Future<Map<String, dynamic>> validateCoupon({
    required String code,
    required double cartSubtotal,
    required int cartItemCount,
    required List<String> cartProductIds,
    required List<String> cartCategoryIds,
    List<Map<String, dynamic>> cartItems = const [],
    String? customerId,
    String? customerPhone,
    bool hasManualDiscount = false,
    double deliveryFee = 0,
  }) =>
      _api.post<Map<String, dynamic>>(
        '/coupons/validate',
        body: {
          'code': code,
          'customerId': customerId,
          'customerPhone': customerPhone,
          'cartSubtotal': cartSubtotal,
          'cartItemCount': cartItemCount,
          'cartProductIds': cartProductIds,
          'cartCategoryIds': cartCategoryIds,
          if (cartItems.isNotEmpty) 'cartItems': cartItems,
          'hasManualDiscount': hasManualDiscount,
          'deliveryFee': deliveryFee,
        },
        parse: (d) => d as Map<String, dynamic>,
      );
}

final couponsRepositoryProvider = Provider<CouponsRepository>(
  (ref) => CouponsRepository(ref.watch(apiClientProvider)),
);

final couponsListProvider = FutureProvider.autoDispose<Paginated<Coupon>>(
  (ref) => ref.watch(couponsRepositoryProvider).list(),
);
