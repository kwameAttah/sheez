import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/providers.dart';
import '../../../models/category.dart';
import '../../../models/enums.dart';
import '../../../models/product.dart';
import '../../../models/sale.dart';
import '../../../models/session.dart';
import '../../../models/store_settings.dart';
import '../../offline/application/offline_providers.dart';
import '../../offline/data/cache_store.dart';

/// A single line to send when creating a sale.
class CreateSaleLine {
  const CreateSaleLine({required this.productId, required this.quantity, this.modifiers = const []});
  final String productId;
  final int quantity;
  final List<({String modifierId, String groupId})> modifiers;

  Map<String, dynamic> toJson() => {
        'productId': productId,
        'quantity': quantity,
        if (modifiers.isNotEmpty)
          'modifiers': [
            for (final m in modifiers) {'modifierId': m.modifierId, 'groupId': m.groupId}
          ],
      };
}

/// One line of a split payment request: a method and the amount it covers.
/// (Distinct from `SalePayment` in `models/sale.dart`, which is the response.)
class SalePaymentInput {
  const SalePaymentInput({required this.method, required this.amount});
  final PaymentMethod method;
  final double amount;

  Map<String, dynamic> toJson() => {
        'paymentMethod': method.wire,
        'amount': amount,
      };
}

class CreateSaleInput {
  const CreateSaleInput({
    required this.items,
    required this.paymentMethod,
    required this.amountPaid,
    this.orderType = OrderType.dineIn,
    this.discount,
    this.notes,
    this.customerId,
    this.customerName,
    this.customerPhone,
    this.couponCode,
    this.payments,
  });

  final List<CreateSaleLine> items;
  final PaymentMethod paymentMethod;
  final double amountPaid;

  /// Split payment lines (optional). When non-empty, the sale is paid across
  /// multiple methods and the backend records each. [paymentMethod]/[amountPaid]
  /// still carry the primary method + total for the single-payment/offline path.
  final List<SalePaymentInput>? payments;

  final OrderType orderType;
  final double? discount;
  final String? notes;

  /// Existing customer to attach to the sale.
  final String? customerId;

  /// Inline new-customer capture (POS "Show customer field"). The backend only
  /// creates one when BOTH a name and phone are supplied.
  final String? customerName;
  final String? customerPhone;

  /// Coupon code to apply to the sale (optional).
  final String? couponCode;

  Map<String, dynamic> toJson() => {
        'items': items.map((e) => e.toJson()).toList(),
        'paymentMethod': paymentMethod.wire,
        'amountPaid': amountPaid,
        if (payments != null && payments!.isNotEmpty)
          'payments': payments!.map((e) => e.toJson()).toList(),
        'orderType': orderType.wire,
        if (discount != null && discount! > 0) 'discount': discount,
        if (notes != null && notes!.isNotEmpty) 'notes': notes,
        if ((customerId ?? '').isNotEmpty) 'customerId': customerId,
        if ((customerId ?? '').isEmpty &&
            (customerName ?? '').isNotEmpty &&
            (customerPhone ?? '').isNotEmpty)
          'newCustomer': {'name': customerName, 'phone': customerPhone},
        if ((couponCode ?? '').isNotEmpty) 'couponCode': couponCode,
      };
}

class ReceiptData {
  const ReceiptData({required this.sale, required this.store});
  final Sale sale;
  final StoreSettings store;
}

/// Port of `../client/src/api/pos.ts`, with an **offline cache fallback**: when
/// a request fails with a network error, catalog/session reads return the
/// locally-cached copy populated by the sync layer (`features/offline`).
class PosRepository {
  PosRepository(this._api, this._cache);
  final ApiClient _api;

  /// Best-effort accessor for the tenant cache (null before login / cache open).
  final CacheStore? Function() _cache;

  Future<List<Product>> getProducts({String? search, String? categoryId}) async {
    try {
      return await _api.get<List<Product>>(
        '/pos/products',
        query: {
          if (search != null && search.isNotEmpty) 'search': search,
          if (categoryId != null) 'categoryId': categoryId,
        },
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Product.fromJson)
            .toList(),
      );
    } on ApiException catch (e) {
      final cache = _cache();
      if (!e.isNetworkError || cache == null) rethrow;
      var list = cache.products().map(_productFromCache).toList();
      // Branch menus: the cache holds the whole catalogue, so drop what this
      // branch's till does not sell, as the server does online.
      final hidden = _hiddenCategoryIds(cache);
      if (hidden.isNotEmpty) {
        list = list
            .where((p) => !hidden.contains(p.categoryId ?? p.category?.id))
            .toList();
      }
      if (search != null && search.isNotEmpty) {
        final q = search.toLowerCase();
        list = list
            .where((p) =>
                p.name.toLowerCase().contains(q) ||
                (p.sku?.toLowerCase().contains(q) ?? false) ||
                (p.barcode?.toLowerCase().contains(q) ?? false))
            .toList();
      }
      if (categoryId != null) {
        list = list.where((p) => p.categoryId == categoryId).toList();
      }
      return list;
    }
  }

  Future<List<Category>> getCategories() async {
    try {
      return await _api.get<List<Category>>(
        '/pos/categories',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Category.fromJson)
            .toList(),
      );
    } on ApiException catch (e) {
      final cache = _cache();
      if (!e.isNetworkError || cache == null) rethrow;
      // The API client carries the active branch only while multi-branch is on.
      final branchId = _api.branchId;
      return cache
          .categories()
          .map(Category.fromJson)
          .where((c) => c.soldAtBranch(branchId))
          .toList();
    }
  }

  /// Cached categories the active branch's till does not sell. Empty for a
  /// single-location shop.
  Set<String> _hiddenCategoryIds(CacheStore cache) {
    final branchId = _api.branchId;
    if (branchId == null) return const {};
    return {
      for (final c in cache.categories().map(Category.fromJson))
        if (!c.soldAtBranch(branchId)) c.id,
    };
  }

  Future<POSSession?> getCurrentSession() async {
    try {
      // Prefer the signed-in user's own session; if they have none, fall back
      // to the store's open session so an already-running register is picked
      // up (and can be continued/closed) instead of prompting to open a new
      // one — only a single session can be open at a time.
      var raw = await _api.get<Map<String, dynamic>?>(
        '/pos/sessions/current',
        parse: (d) => d is Map<String, dynamic> ? d : null,
      );
      raw ??= await _api.get<Map<String, dynamic>?>(
        '/pos/sessions/open',
        parse: (d) => d is Map<String, dynamic> ? d : null,
      );
      // Cache the open session so the register still opens when offline.
      await _cache()?.putSession(raw);
      return raw == null ? null : POSSession.fromJson(raw);
    } on ApiException catch (e) {
      final cache = _cache();
      if (!e.isNetworkError || cache == null) rethrow;
      final cached = cache.session();
      return cached == null ? null : POSSession.fromJson(cached);
    }
  }

  /// The `/sync` product shape carries category name/color flat; reshape into
  /// the nested `category` object `Product.fromJson` expects.
  Product _productFromCache(Map<String, dynamic> m) {
    if (m['categoryId'] != null && m['category'] == null) {
      m = {
        ...m,
        'category': {
          'id': m['categoryId'],
          'name': m['categoryName'],
          'color': m['categoryColor'],
        },
      };
    }
    return Product.fromJson(m);
  }

  Future<POSSession> openSession(double openingCash) => _api.post<POSSession>(
        '/pos/sessions/open',
        body: {'openingCash': openingCash},
        parse: (d) => POSSession.fromJson(d as Map<String, dynamic>),
      );

  Future<POSSession> closeSession(String id, double closingCash, {String? notes}) =>
      _api.post<POSSession>(
        '/pos/sessions/$id/close',
        body: {'closingCash': closingCash, if (notes != null) 'closingNotes': notes},
        parse: (d) => POSSession.fromJson(d as Map<String, dynamic>),
      );

  Future<Sale> createSale(CreateSaleInput input) => _api.post<Sale>(
        '/pos/sales',
        body: input.toJson(),
        parse: (d) => Sale.fromJson(d as Map<String, dynamic>),
      );

  /// Sends the sale's receipt to [phone] over SMS (Hubtel, server-side). The
  /// backend deducts from the tenant's SMS wallet/credits.
  Future<void> sendSmsReceipt(String saleId, String phone) => _api.post<void>(
        '/pos/sales/$saleId/sms-receipt',
        body: {'phone': phone},
        parse: (_) {},
      );
}

final posRepositoryProvider = Provider<PosRepository>(
  (ref) => PosRepository(
    ref.watch(apiClientProvider),
    () => readCache(ref),
  ),
);

final currentSessionProvider = FutureProvider.autoDispose<POSSession?>(
  (ref) => ref.watch(posRepositoryProvider).getCurrentSession(),
);

/// POS catalog search query (client state).
final posSearchProvider = StateProvider.autoDispose<String>((ref) => '');

/// Selected category filter on the POS register; `null` = "All".
final posCategoryProvider = StateProvider.autoDispose<String?>((ref) => null);

/// Selected main-category (group) filter on the POS register; `null` = "All
/// groups". When a group is selected without a specific category, the grid
/// shows every product whose category belongs to that group.
final posGroupProvider = StateProvider.autoDispose<String?>((ref) => null);

/// Sentinel [posGroupProvider] value for the synthetic "Other" bucket that
/// gathers categories with no assigned main-category (group). Without this, a
/// category created while the grouped menu is on but left at "Main category:
/// None" is unreachable on the POS (no group card, no group chip) even though it
/// shows in admin. Held as a non-typeable sentinel so it can never collide with
/// a real group name a tenant enters in the category editor.
const kPosUngroupedGroupKey = ' __ungrouped__';

/// Display label for the [kPosUngroupedGroupKey] bucket.
const kPosUngroupedGroupLabel = 'Other';

/// Whether a category has no assigned main-category (group).
bool categoryIsUngrouped(Category c) => (c.group ?? '').trim().isEmpty;

/// Active categories (in menu `sortOrder`) for the POS chip strip — the
/// authoritative, ordered source. Offline-aware. The chip widget falls back to
/// deriving categories from [posCatalogProvider] if this ever fails/empties.
final posCategoriesProvider = FutureProvider.autoDispose<List<Category>>(
  (ref) => ref.watch(posRepositoryProvider).getCategories(),
);

/// Full catalog (no search / no category filter), used as the FALLBACK source
/// for the chip strip when [posCategoriesProvider] is unavailable — each
/// product already embeds its `category`, so chips still render offline/degraded.
final posCatalogProvider = FutureProvider.autoDispose<List<Product>>(
  (ref) => ref.watch(posRepositoryProvider).getProducts(),
);

final posProductsProvider = FutureProvider.autoDispose<List<Product>>((ref) async {
  final search = ref.watch(posSearchProvider);
  final categoryId = ref.watch(posCategoryProvider);
  final group = ref.watch(posGroupProvider);
  final repo = ref.watch(posRepositoryProvider);

  // A specific subcategory wins — server-side filter (unchanged path).
  if (categoryId != null) {
    return repo.getProducts(search: search, categoryId: categoryId);
  }
  // A main category (group) but no subcategory → show every product whose
  // category belongs to that group. Map categoryId -> group from the loaded
  // categories list and filter client-side. Note: /pos/products sends the
  // category only as a nested object (no top-level categoryId), so read the id
  // from `p.category?.id` (falling back to `p.categoryId` for cached shapes).
  if (group != null) {
    final cats = await ref.watch(posCategoriesProvider.future);
    final ungrouped = group == kPosUngroupedGroupKey;
    final ids = {
      for (final c in cats)
        if (ungrouped ? categoryIsUngrouped(c) : c.group == group) c.id,
    };
    final all = await repo.getProducts(search: search);
    return all.where((p) {
      final cid = p.categoryId ?? p.category?.id;
      return cid != null && ids.contains(cid);
    }).toList();
  }
  return repo.getProducts(search: search);
});
