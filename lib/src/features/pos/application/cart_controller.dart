import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/product.dart';

/// A line in the POS cart. (Modifier selection is added with the modifiers
/// feature in Phase 2; the data model already supports it.)
class CartLine {
  const CartLine({required this.product, required this.quantity});
  final Product product;
  final int quantity;

  double get lineTotal => product.sellingPrice * quantity;

  CartLine copyWith({int? quantity}) =>
      CartLine(product: product, quantity: quantity ?? this.quantity);
}

class CartState {
  const CartState({this.lines = const []});
  final List<CartLine> lines;

  bool get isEmpty => lines.isEmpty;
  int get itemCount => lines.fold(0, (sum, l) => sum + l.quantity);
  double get subtotal => lines.fold(0, (sum, l) => sum + l.lineTotal);
}

/// Port of the web app's `cartStore` (Zustand) — client-side cart state.
class CartController extends Notifier<CartState> {
  @override
  CartState build() => const CartState();

  void add(Product product) {
    final idx = state.lines.indexWhere((l) => l.product.id == product.id);
    if (idx >= 0) {
      _setQuantity(idx, state.lines[idx].quantity + 1);
    } else {
      state = CartState(lines: [...state.lines, CartLine(product: product, quantity: 1)]);
    }
  }

  void increment(String productId) {
    final idx = state.lines.indexWhere((l) => l.product.id == productId);
    if (idx >= 0) _setQuantity(idx, state.lines[idx].quantity + 1);
  }

  void decrement(String productId) {
    final idx = state.lines.indexWhere((l) => l.product.id == productId);
    if (idx < 0) return;
    final next = state.lines[idx].quantity - 1;
    if (next <= 0) {
      remove(productId);
    } else {
      _setQuantity(idx, next);
    }
  }

  void remove(String productId) {
    state = CartState(
      lines: state.lines.where((l) => l.product.id != productId).toList(),
    );
  }

  void clear() => state = const CartState();

  void _setQuantity(int index, int quantity) {
    final lines = [...state.lines];
    lines[index] = lines[index].copyWith(quantity: quantity);
    state = CartState(lines: lines);
  }
}

final cartControllerProvider =
    NotifierProvider<CartController, CartState>(CartController.new);
