import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import 'pre_orders_models.dart';

/// Admin API for the Pre-Orders (link-only private ordering) module.
/// Port of `client/src/api/private-orders.ts` (`privateOrdersApi`). Order
/// status + pay-later collection go through the shared delivery-orders API
/// (see the delivery feature's repository), not here.
class PreOrdersRepository {
  PreOrdersRepository(this._api);
  final ApiClient _api;

  // ---- Module config ----
  Future<PrivateOrderingConfig> getConfig() => _api.get(
        '/private-ordering/config',
        parse: (d) => PrivateOrderingConfig.fromJson(d as Map<String, dynamic>),
      );

  Future<PrivateOrderingConfig> updateConfig(Map<String, dynamic> patch) => _api.put(
        '/private-ordering/config',
        body: patch,
        parse: (d) => PrivateOrderingConfig.fromJson(d as Map<String, dynamic>),
      );

  // ---- Links ----
  Future<List<PrivateLink>> listLinks() => _api.get(
        '/private-ordering/links',
        parse: (d) => (d as List)
            .map((e) => PrivateLink.fromJson(e as Map<String, dynamic>))
            .toList(),
      );

  Future<PrivateLink> createLink(String name) => _api.post(
        '/private-ordering/links',
        body: {'name': name},
        parse: (d) => PrivateLink.fromJson(d as Map<String, dynamic>),
      );

  Future<PrivateLink> updateLink(String id, Map<String, dynamic> patch) => _api.patch(
        '/private-ordering/links/$id',
        body: patch,
        parse: (d) => PrivateLink.fromJson(d as Map<String, dynamic>),
      );

  Future<PrivateLink> setActive(String id, bool isActive) =>
      updateLink(id, {'isActive': isActive});

  Future<PrivateLink> setAvailability(String id, Availability availability) =>
      updateLink(id, {'availability': availabilityToJson(availability)});

  /// `form == null` clears the per-link override back to the tenant default.
  Future<PrivateLink> setCheckoutForm(String id, CheckoutFormConfig? form) =>
      updateLink(id, {'checkoutForm': form?.toJson()});

  // ---- Per-date overrides ----
  Future<Map<String, DateOverride>> listOverrides(
          String linkId, String from, String to) =>
      _api.get(
        '/private-ordering/links/$linkId/overrides',
        query: {'from': from, 'to': to},
        parse: (d) => (d as Map<String, dynamic>).map(
          (k, v) => MapEntry(k, DateOverride.fromJson(v as Map<String, dynamic>)),
        ),
      );

  /// `override == null` clears the date back to its weekday rule.
  Future<void> setOverride(String linkId, String date, DateOverride? override) async {
    await _api.put<void>(
      '/private-ordering/links/$linkId/overrides/$date',
      body: override == null ? {'clear': true} : override.toJson(),
      parse: (_) {},
    );
  }

  Future<int> duplicateWeek(String linkId, String fromWeekStart, String toWeekStart) =>
      _api.post(
        '/private-ordering/links/$linkId/overrides/duplicate',
        body: {'fromWeekStart': fromWeekStart, 'toWeekStart': toWeekStart},
        parse: (d) => ((d as Map<String, dynamic>)['copied'] as num?)?.toInt() ?? 0,
      );

  // ---- Orders by day ----
  Future<PrivateOrdersResult> listOrders({String? month, String? date, String? linkId}) =>
      _api.get(
        '/private-ordering/orders',
        query: {
          if (month != null) 'month': month,
          if (date != null) 'date': date,
          if (linkId != null) 'linkId': linkId,
        },
        parse: (d) => PrivateOrdersResult.fromJson(d as Map<String, dynamic>),
      );

  // ---- Cancel + refund follow-up ----
  Future<({num refundAmount, bool refunded, num storeCreditAmount})> cancelOrder(
    String orderId, {
    required num refundPct,
    String? reason,
    // When true, issue store credit instead of a cash refund. `creditAmount`
    // (major units) defaults server-side to the full amount paid.
    bool storeCredit = false,
    num? creditAmount,
  }) =>
      _api.post(
        '/private-ordering/orders/$orderId/cancel',
        body: {
          'refundPct': refundPct,
          if (reason != null && reason.isNotEmpty) 'reason': reason,
          if (storeCredit) 'storeCredit': true,
          if (storeCredit && creditAmount != null) 'creditAmount': creditAmount,
        },
        parse: (d) {
          final m = d as Map<String, dynamic>;
          return (
            refundAmount: (m['refundAmount'] as num?) ?? 0,
            refunded: m['refunded'] == true,
            storeCreditAmount: (m['storeCreditAmount'] as num?) ?? 0,
          );
        },
      );

  Future<bool> retryRefund(String orderId) => _api.post(
        '/private-ordering/orders/$orderId/refund/retry',
        parse: (d) => (d as Map<String, dynamic>)['refunded'] == true,
      );

  Future<void> markManualRefund(String orderId) async {
    await _api.post<void>(
      '/private-ordering/orders/$orderId/refund/mark-manual',
      parse: (_) {},
    );
  }

  // ---- Products (for the per-day menu picker) ----
  Future<List<PickableProduct>> listProducts() => _api.get(
        '/products',
        query: {'isActive': 'true', 'limit': '1000'},
        parse: (d) => (d as List)
            .map((e) => PickableProduct.fromJson(e as Map<String, dynamic>))
            .toList(),
      );

  // ---- Daily dishes (the privateOnly product catalog) ----
  /// Every daily-menu dish (active + archived), sorted by name server-side.
  Future<List<DailyDish>> listDishes() => _api.get(
        '/products',
        query: {'privateOnly': 'true', 'isActive': 'all', 'limit': '500'},
        parse: (d) => (d as List)
            .map((e) => DailyDish.fromJson(e as Map<String, dynamic>))
            .toList(),
      );

  Future<DailyDish> createDish({
    required String name,
    String? description,
    required double sellingPrice,
    String? categoryId,
    String? image,
  }) =>
      _api.post(
        '/products',
        body: {
          'name': name,
          'sellingPrice': sellingPrice,
          if (description != null && description.trim().isNotEmpty)
            'description': description.trim(),
          if (categoryId != null) 'categoryId': categoryId,
          if (image != null && image.isNotEmpty) 'image': image,
          'privateOnly': true,
          // Made-to-order — never blocked at qty 0, kept out of low-stock.
          'trackStock': false,
        },
        parse: (d) => DailyDish.fromJson(d as Map<String, dynamic>),
      );

  Future<DailyDish> updateDish(String id, Map<String, dynamic> patch) => _api.put(
        '/products/$id',
        body: patch,
        parse: (d) => DailyDish.fromJson(d as Map<String, dynamic>),
      );

  /// Archive / restore a dish (soft — toggles `isActive`). Archived dishes drop
  /// out of the day-menu picker and offered menus but can be restored.
  Future<DailyDish> setDishActive(String id, bool isActive) =>
      updateDish(id, {'isActive': isActive});
}

final preOrdersRepositoryProvider = Provider<PreOrdersRepository>(
  (ref) => PreOrdersRepository(ref.watch(apiClientProvider)),
);

/// Tenant module config (Gate B `enabled` + refund policy + default form).
final preOrdersConfigProvider =
    FutureProvider.autoDispose<PrivateOrderingConfig>(
  (ref) => ref.watch(preOrdersRepositoryProvider).getConfig(),
);

/// All private-ordering links for this tenant.
final preOrdersLinksProvider =
    FutureProvider.autoDispose<List<PrivateLink>>(
  (ref) => ref.watch(preOrdersRepositoryProvider).listLinks(),
);

/// Active products the per-day menu editor can pick from.
final pickableProductsProvider =
    FutureProvider.autoDispose<List<PickableProduct>>(
  (ref) => ref.watch(preOrdersRepositoryProvider).listProducts(),
);

/// The daily-menu dish catalog (privateOnly products) — active + archived.
final dailyDishesProvider = FutureProvider.autoDispose<List<DailyDish>>(
  (ref) => ref.watch(preOrdersRepositoryProvider).listDishes(),
);
