import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../models/category.dart';
import '../../../models/enums.dart';
import '../../../models/product.dart';
import '../../../models/sale.dart';
import '../../../models/session.dart';
import '../../../models/store_settings.dart';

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

class CreateSaleInput {
  const CreateSaleInput({
    required this.items,
    required this.paymentMethod,
    required this.amountPaid,
    this.orderType = OrderType.dineIn,
    this.discount,
    this.notes,
  });

  final List<CreateSaleLine> items;
  final PaymentMethod paymentMethod;
  final double amountPaid;
  final OrderType orderType;
  final double? discount;
  final String? notes;

  Map<String, dynamic> toJson() => {
        'items': items.map((e) => e.toJson()).toList(),
        'paymentMethod': paymentMethod.wire,
        'amountPaid': amountPaid,
        'orderType': orderType.wire,
        if (discount != null && discount! > 0) 'discount': discount,
        if (notes != null && notes!.isNotEmpty) 'notes': notes,
      };
}

class ReceiptData {
  const ReceiptData({required this.sale, required this.store});
  final Sale sale;
  final StoreSettings store;
}

/// Port of `../client/src/api/pos.ts`.
class PosRepository {
  PosRepository(this._api);
  final ApiClient _api;

  Future<List<Product>> getProducts({String? search, String? categoryId}) =>
      _api.get<List<Product>>(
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

  Future<List<Category>> getCategories() => _api.get<List<Category>>(
        '/pos/categories',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Category.fromJson)
            .toList(),
      );

  Future<POSSession?> getCurrentSession() => _api.get<POSSession?>(
        '/pos/sessions/current',
        parse: (d) =>
            d is Map<String, dynamic> ? POSSession.fromJson(d) : null,
      );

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
}

final posRepositoryProvider =
    Provider<PosRepository>((ref) => PosRepository(ref.watch(apiClientProvider)));

final currentSessionProvider = FutureProvider.autoDispose<POSSession?>(
  (ref) => ref.watch(posRepositoryProvider).getCurrentSession(),
);

/// POS catalog search query (client state).
final posSearchProvider = StateProvider.autoDispose<String>((ref) => '');

final posProductsProvider = FutureProvider.autoDispose<List<Product>>((ref) {
  final search = ref.watch(posSearchProvider);
  return ref.watch(posRepositoryProvider).getProducts(search: search);
});
