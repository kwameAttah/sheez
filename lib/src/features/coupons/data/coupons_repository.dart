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

  Future<Coupon> create({
    required String code,
    required String name,
    required CouponType type,
    required double value,
    DateTime? startDate,
  }) =>
      _api.post<Coupon>('/coupons',
          body: {
            'code': code,
            'name': name,
            'type': type.wire,
            'value': value,
            'startDate': (startDate ?? DateTime.now()).toIso8601String(),
          },
          parse: (d) => Coupon.fromJson(d as Map<String, dynamic>));

  Future<Coupon> setStatus(String id, CouponStatus status) =>
      _api.patch<Coupon>('/coupons/$id/status',
          body: {'status': status.wire},
          parse: (d) => Coupon.fromJson(d as Map<String, dynamic>));

  Future<void> delete(String id) => _api.delete('/coupons/$id');

  Future<Map<String, dynamic>> validateCoupon({
    required String code,
    required double cartSubtotal,
    required int cartItemCount,
    required List<String> cartProductIds,
    required List<String> cartCategoryIds,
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
          'cartSubtotal': (cartSubtotal * 100).toInt(),
          'cartItemCount': cartItemCount,
          'cartProductIds': cartProductIds,
          'cartCategoryIds': cartCategoryIds,
          'hasManualDiscount': hasManualDiscount,
          'deliveryFee': (deliveryFee * 100).toInt(),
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
