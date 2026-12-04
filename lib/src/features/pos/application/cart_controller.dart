import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/delivery.dart';
import '../../../models/product.dart';
import '../data/online_orders_repository.dart' show SettleItemInput;

/// A line in the POS cart. (Modifier selection is added with the modifiers
/// feature in Phase 2; the data model already supports it.)
class CartLine {
  const CartLine({
    required this.product,
    required this.quantity,
    this.quotedUnitPrice,
    this.orderItemId,
    this.modifierNames = const [],
    this.note,
  });
  final Product product;
  final int quantity;

  /// The online order line this cart line came from; null for a line added at
  /// the counter. Sent back when settling an edited order, so the server prices
  /// the line from THAT order line and keeps its options and note.
  final String? orderItemId;

  /// The options the customer chose online ("Extra chicken"), in their order.
  /// Their price is already inside [quotedUnitPrice].
  final List<String> modifierNames;

  /// What the customer wrote for this item ("no pepper"), if anything.
  final String? note;

  /// Identifies the line in the cart. A counter line is keyed by its product, as
  /// it always was; an online order line by the order line, because the same
  /// dish can be ordered twice with different options and must stay two lines.
  String get key => orderItemId != null ? 'order-line:$orderItemId' : product.id;

  /// No options and no note: one more from the product grid can join it.
  bool get isPlain => modifierNames.isEmpty && (note?.trim() ?? '').isEmpty;

  /// Per-unit price the customer was QUOTED when they placed this line online
  /// (already includes modifier adjustments). Null for walk-in lines, which
  /// price from the live catalog.
  ///
  /// An online order is charged what it was quoted, not what the catalog says
  /// today — the server applies the same rule when it settles, so the figure on
  /// screen is the figure that gets charged.
  final double? quotedUnitPrice;

  double get unitPrice => quotedUnitPrice ?? product.sellingPrice;
  double get lineTotal => unitPrice * quantity;

  CartLine copyWith({int? quantity}) => CartLine(
        product: product,
        quantity: quantity ?? this.quantity,
        quotedUnitPrice: quotedUnitPrice,
        orderItemId: orderItemId,
        modifierNames: modifierNames,
        note: note,
      );
}

/// One open order ("tab") on the register — its own list of cart lines. A
/// cashier can keep several open at once (park one customer, serve another).
///
/// A tab carrying [onlineOrder] is a public/storefront order the cashier
/// accepted into the register: it looks and behaves exactly like a walk-in sale
/// (edit lines, add from the grid, Charge), but it settles the source order
/// instead of creating a standalone sale.
class PosTab {
  const PosTab({
    required this.id,
    required this.label,
    this.lines = const [],
    this.onlineOrder,
  });
  final String id;
  final String label;
  final List<CartLine> lines;
  final DeliveryOrder? onlineOrder;

  int get itemCount => lines.fold(0, (sum, l) => sum + l.quantity);
  bool get isOnlineOrder => onlineOrder != null;

  /// True when the cashier has changed what the customer ordered. Drives whether
  /// the settle call sends an item list at all: an untouched order is settled
  /// verbatim from its own stored snapshots (unchanged behaviour, exact totals).
  ///
  /// Measured per ORDER line: every line the customer ordered is still there at
  /// its quantity, and nothing was added at the counter.
  bool get isEditedFromOnlineOrder {
    final order = onlineOrder;
    if (order == null) return false;
    final ordered = onlineOrderLineQuantities(order);
    if (lines.length != ordered.length) return true;
    for (final l in lines) {
      final id = l.orderItemId;
      if (id == null || ordered[id] != l.quantity) return true;
    }
    return false;
  }

  /// The line-up the settle call sends: null for an untouched order, which the
  /// server settles verbatim from its own snapshots; otherwise one entry per
  /// line, naming the order line it came from (quantities only, never a price).
  List<SettleItemInput>? get settleItems => isEditedFromOnlineOrder
      ? [
          for (final l in lines)
            SettleItemInput(
              productId: l.product.id,
              quantity: l.quantity,
              orderItemId: l.orderItemId,
            ),
        ]
      : null;

  PosTab copyWith({String? label, List<CartLine>? lines}) => PosTab(
        id: id,
        label: label ?? this.label,
        lines: lines ?? this.lines,
        onlineOrder: onlineOrder,
      );
}

/// The order lines the register can serve: catalog lines (a gift package has no
/// product) with a whole quantity above zero, the register selling whole units.
Iterable<DeliveryOrderItem> registerOrderLines(DeliveryOrder order) =>
    order.items.where((item) =>
        (item.productId ?? '').isNotEmpty && item.quantity.round() > 0);

/// Ordered quantity per ORDER line (not per product: the same dish can be on
/// the order twice with different options). Rounded to whole units.
Map<String, int> onlineOrderLineQuantities(DeliveryOrder order) => {
      for (final item in registerOrderLines(order))
        item.id: item.quantity.round(),
    };

/// Money for a tab that came from an online order.
///
/// The customer's own tax, delivery fee and coupon ride along; only the goods
/// total moves when the cashier edits the cart. An UNEDITED tab reports the
/// order's stored figures untouched, so the cashier sees exactly what the
/// customer was quoted. The server recomputes the same way and is authoritative.
class OnlineOrderTotals {
  const OnlineOrderTotals({
    required this.subtotal,
    required this.deliveryFee,
    required this.couponDiscount,
    required this.tax,
    required this.total,
    required this.alreadyPaid,
    required this.isEdited,
  });

  final double subtotal;
  final double deliveryFee;
  final double couponDiscount;
  final double tax;
  final double total;

  /// Prepaid credit (goods portion only — see [DeliveryOrder.paidTowardsGoods]).
  final double alreadyPaid;
  final bool isEdited;

  /// What the cashier collects now. Negative means the edit dropped the order
  /// below what the customer already paid — that needs a refund, which the
  /// register can't do (the server refuses it too).
  double get amountDue => total - alreadyPaid;
  bool get needsRefund => amountDue < -0.004;

  factory OnlineOrderTotals.of(PosTab tab) {
    final order = tab.onlineOrder!;
    final alreadyPaid = order.paidTowardsGoods;
    if (!tab.isEditedFromOnlineOrder) {
      return OnlineOrderTotals(
        subtotal: order.subtotal,
        deliveryFee: order.deliveryFee,
        couponDiscount: order.couponDiscount,
        tax: order.tax,
        total: order.total,
        alreadyPaid: alreadyPaid,
        isEdited: false,
      );
    }

    // Edited: re-price the goods, keep everything the customer's order carried.
    final subtotal = tab.lines.fold(0.0, (s, l) => s + l.lineTotal);
    final gross = subtotal + order.deliveryFee;
    // The coupon was already redeemed against this order, so it is preserved
    // rather than re-validated (re-validating a single-use code would fail).
    // Capped so a shrunken order can never total below zero.
    final coupon = order.couponDiscount > gross ? gross : order.couponDiscount;
    final goodsCoupon = coupon > subtotal ? subtotal : coupon;
    final taxable = subtotal - goodsCoupon;
    final tax = taxable * _orderTaxRate(order);
    return OnlineOrderTotals(
      subtotal: subtotal,
      deliveryFee: order.deliveryFee,
      couponDiscount: coupon,
      tax: tax,
      total: gross - coupon + tax,
      alreadyPaid: alreadyPaid,
      isEdited: true,
    );
  }
}

/// The effective tax rate this order was priced at, derived from the order
/// itself rather than from current settings — an order keeps the rate it was
/// quoted at even if the shop has changed it since.
double _orderTaxRate(DeliveryOrder order) {
  final goodsCoupon = order.couponDiscount > order.subtotal
      ? order.subtotal
      : order.couponDiscount;
  final base = order.subtotal - goodsCoupon;
  if (base <= 0 || order.tax <= 0) return 0;
  return order.tax / base;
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

  /// The online order the active tab is settling, if any.
  DeliveryOrder? get activeOnlineOrder => activeTab.onlineOrder;

  /// Totals for the active tab when it is an online order; null for walk-ins.
  OnlineOrderTotals? get onlineTotals =>
      activeTab.isOnlineOrder ? OnlineOrderTotals.of(activeTab) : null;

  /// What the Charge button collects: the online balance due when the active tab
  /// is an online order, otherwise the plain cart subtotal (walk-in behaviour).
  double get chargeableTotal => onlineTotals?.amountDue ?? subtotal;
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

  /// One more of [product] from the grid. It joins a PLAIN line of that product
  /// (on an online order, that keeps the price the customer was quoted), never
  /// one the customer chose options for or wrote a note on: those are their
  /// plate, not "one more".
  void add(Product product) {
    _updateActive((lines) {
      final idx =
          lines.indexWhere((l) => l.product.id == product.id && l.isPlain);
      if (idx >= 0) {
        final copy = [...lines];
        copy[idx] = copy[idx].copyWith(quantity: copy[idx].quantity + 1);
        return copy;
      }
      return [...lines, CartLine(product: product, quantity: 1)];
    });
  }

  /// [key] is [CartLine.key]: the product id for a counter line.
  void increment(String key) {
    _updateActive((lines) {
      final idx = lines.indexWhere((l) => l.key == key);
      if (idx < 0) return lines;
      final copy = [...lines];
      copy[idx] = copy[idx].copyWith(quantity: copy[idx].quantity + 1);
      return copy;
    });
  }

  void decrement(String key) {
    _updateActive((lines) {
      final idx = lines.indexWhere((l) => l.key == key);
      if (idx < 0) return lines;
      final next = lines[idx].quantity - 1;
      if (next <= 0) return lines.where((l) => l.key != key).toList();
      final copy = [...lines];
      copy[idx] = copy[idx].copyWith(quantity: next);
      return copy;
    });
  }

  void remove(String key) {
    _updateActive((lines) => lines.where((l) => l.key != key).toList());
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

  // --- online orders ---

  /// Accept an online order into the register: it becomes its own tab, seeded
  /// with the customer's lines at the prices they were quoted, and is served
  /// from then on exactly like a walk-in order.
  ///
  /// Idempotent — accepting an order that is already loaded just focuses its tab
  /// (and keeps any edits in progress), so a double-tap can't produce two tabs
  /// for one order or wipe what the cashier just changed.
  ///
  /// An EMPTY tab is reused rather than added to, so accepting an order from a
  /// fresh register doesn't leave a stray "Order 1" behind.
  void openOnlineOrder(DeliveryOrder order, List<Product> catalog) {
    final existing =
        state.tabs.where((t) => t.onlineOrder?.id == order.id).toList();
    if (existing.isNotEmpty) {
      switchTab(existing.first.id);
      return;
    }

    final lines = _linesFor(order, catalog);
    final active = state.activeTab;
    final reuse = active.lines.isEmpty && !active.isOnlineOrder;
    final id = reuse ? active.id : 't${++_counter}';
    final tab =
        PosTab(id: id, label: order.orderNumber, lines: lines, onlineOrder: order);
    state = CartState(
      tabs: reuse
          ? [for (final t in state.tabs) if (t.id == id) tab else t]
          : [...state.tabs, tab],
      activeTabId: id,
    );
  }

  /// Undo every edit on an online tab — back to exactly what the customer
  /// ordered. The escape hatch for a mis-tap on a line the shop is charging for.
  void resetOnlineOrder(List<Product> catalog) {
    final order = state.activeTab.onlineOrder;
    if (order == null) return;
    _updateActive((_) => _linesFor(order, catalog));
  }

  /// Cart lines for an online order, resolved against the live catalog so the
  /// cashier gets real products (stock, category, image) to work with.
  ///
  /// ONE cart line per order line, never merged: the same dish ordered twice
  /// with different options is two plates, each with its own options, note and
  /// quoted price. The settle payload names each line's order line, so the
  /// server prices it the same way.
  ///
  /// A product that has since been deleted or deactivated is stood up from the
  /// order's own snapshot rather than dropped: the cashier can still settle the
  /// order (the server validates it), and silently losing a line the customer
  /// paid for would be worse than showing one that no longer sells.
  List<CartLine> _linesFor(DeliveryOrder order, List<Product> catalog) {
    final byId = {for (final p in catalog) p.id: p};
    String? note(String? n) => (n?.trim().isEmpty ?? true) ? null : n!.trim();
    return [
      for (final item in registerOrderLines(order))
        CartLine(
          product: byId[item.productId] ??
              _snapshotProduct(item.productId!, item),
          quantity: item.quantity.round(),
          quotedUnitPrice: item.unitPrice,
          orderItemId: item.id,
          modifierNames: item.modifierNames,
          note: note(item.notes),
        ),
    ];
  }

  Product _snapshotProduct(String productId, DeliveryOrderItem item) => Product(
        id: productId,
        name: item.productName,
        costPrice: 0,
        sellingPrice: item.unitPrice,
        quantity: 0,
        minStock: 0,
        isActive: true,
        // Off the catalog, so nothing local knows its stock — don't let the
        // register block the sale on a quantity we don't have.
        trackStock: false,
      );
}

final cartControllerProvider =
    NotifierProvider<CartController, CartState>(CartController.new);
