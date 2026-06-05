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

/// One open order ("tab") on the register — its own list of cart lines. A
/// cashier can keep several open at once (park one customer, serve another).
class PosTab {
  const PosTab({required this.id, required this.label, this.lines = const []});
  final String id;
  final String label;
  final List<CartLine> lines;

  int get itemCount => lines.fold(0, (sum, l) => sum + l.quantity);

  PosTab copyWith({String? label, List<CartLine>? lines}) =>
      PosTab(id: id, label: label ?? this.label, lines: lines ?? this.lines);
}

/// Multi-tab cart state. The `lines`/`isEmpty`/`itemCount`/`subtotal` accessors
/// always reflect the ACTIVE tab, so existing single-cart read sites keep
/// working unchanged.
class CartState {
  const CartState({required this.tabs, required this.activeTabId});

  /// Convenience for a single-tab cart (used by tests / one-off computations).
  factory CartState.singleTab(List<CartLine> lines) => CartState(
        tabs: [PosTab(id: 't1', label: 'Order 1', lines: lines)],
        activeTabId: 't1',
      );

  final List<PosTab> tabs;
  final String activeTabId;

  PosTab get activeTab =>
      tabs.firstWhere((t) => t.id == activeTabId, orElse: () => tabs.first);

  List<CartLine> get lines => activeTab.lines;
  bool get isEmpty => lines.isEmpty;
  int get itemCount => activeTab.itemCount;
  double get subtotal => lines.fold(0, (sum, l) => sum + l.lineTotal);
}

/// Port of the web app's `cartStore` (Zustand), extended with multiple open
/// order tabs. Mutators act on the active tab; tab management adds/switches/closes.
class CartController extends Notifier<CartState> {
  // Monotonic order number for tab ids + labels (so labels never reuse while
  // the register stays open). Not reset across provider invalidations.
  int _counter = 1;

  @override
  CartState build() =>
      CartState(tabs: [PosTab(id: 't1', label: 'Order 1')], activeTabId: 't1');

  // --- line mutations (active tab) ---

  void _updateActive(List<CartLine> Function(List<CartLine> lines) transform) {
    state = CartState(
      tabs: [
        for (final t in state.tabs)
          if (t.id == state.activeTabId) t.copyWith(lines: transform(t.lines)) else t,
      ],
      activeTabId: state.activeTabId,
    );
  }

  void add(Product product) {
    _updateActive((lines) {
      final idx = lines.indexWhere((l) => l.product.id == product.id);
      if (idx >= 0) {
        final copy = [...lines];
        copy[idx] = copy[idx].copyWith(quantity: copy[idx].quantity + 1);
        return copy;
      }
      return [...lines, CartLine(product: product, quantity: 1)];
    });
  }

  void increment(String productId) {
    _updateActive((lines) {
      final idx = lines.indexWhere((l) => l.product.id == productId);
      if (idx < 0) return lines;
      final copy = [...lines];
      copy[idx] = copy[idx].copyWith(quantity: copy[idx].quantity + 1);
      return copy;
    });
  }

  void decrement(String productId) {
    _updateActive((lines) {
      final idx = lines.indexWhere((l) => l.product.id == productId);
      if (idx < 0) return lines;
      final next = lines[idx].quantity - 1;
      if (next <= 0) return lines.where((l) => l.product.id != productId).toList();
      final copy = [...lines];
      copy[idx] = copy[idx].copyWith(quantity: next);
      return copy;
    });
  }

  void remove(String productId) {
    _updateActive((lines) => lines.where((l) => l.product.id != productId).toList());
  }

  void clear() => _updateActive((_) => const []);

  // --- tab management ---

  void newTab() {
    _counter += 1;
    final id = 't$_counter';
    state = CartState(
      tabs: [...state.tabs, PosTab(id: id, label: 'Order $_counter')],
      activeTabId: id,
    );
  }

  void switchTab(String id) {
    if (state.tabs.any((t) => t.id == id)) {
      state = CartState(tabs: state.tabs, activeTabId: id);
    }
  }

  void closeTab(String id) {
    final remaining = state.tabs.where((t) => t.id != id).toList();
    if (remaining.isEmpty) {
      // Always keep at least one tab open.
      _counter += 1;
      final nid = 't$_counter';
      state = CartState(
        tabs: [PosTab(id: nid, label: 'Order $_counter')],
        activeTabId: nid,
      );
      return;
    }
    final activeId =
        state.activeTabId == id ? remaining.last.id : state.activeTabId;
    state = CartState(tabs: remaining, activeTabId: activeId);
  }
}

final cartControllerProvider =
    NotifierProvider<CartController, CartState>(CartController.new);
