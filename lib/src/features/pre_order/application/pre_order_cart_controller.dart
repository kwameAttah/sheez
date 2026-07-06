import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../storefront/application/storefront_cart_controller.dart' show StoreCartLine;
import '../../storefront/data/storefront_models.dart';

/// The pre-order cart, keyed by delivery date. Multi-day pre-ordering lets a
/// customer build a basket across several days and check out once; each day's
/// lines are an independent [StoreCartLine] list using the same
/// merge-by-signature logic as the storefront cart. Empty days are pruned so a
/// batch never carries one, which mirrors the React `carts` map that is the
/// single source of truth for the whole basket.
class PreOrderCartState {
  const PreOrderCartState(this.byDate);

  final Map<String, List<StoreCartLine>> byDate;

  /// Dates with at least one line, ascending (YYYY-MM-DD sorts lexically).
  List<String> get orderedDates {
    final ds = byDate.keys.where((d) => (byDate[d] ?? const []).isNotEmpty).toList();
    ds.sort();
    return ds;
  }

  List<StoreCartLine> linesFor(String date) => byDate[date] ?? const [];
  bool get isEmpty => orderedDates.isEmpty;
  int itemCountFor(String date) => linesFor(date).fold(0, (s, l) => s + l.quantity);
  double subtotalFor(String date) =>
      linesFor(date).fold<double>(0, (s, l) => s + l.lineTotal);
  int get totalItemCount => orderedDates.fold(0, (s, d) => s + itemCountFor(d));
  double get grandSubtotal =>
      orderedDates.fold<double>(0, (s, d) => s + subtotalFor(d));

  /// date -> item count, for the calendar count pills.
  Map<String, int> get badges => {for (final d in orderedDates) d: itemCountFor(d)};

  /// Total quantity of [productId] on [date] — drives the menu's quick-add
  /// stepper for products without modifiers.
  int quantityOfProduct(String date, String productId) => linesFor(date)
      .where((l) => l.product.id == productId)
      .fold(0, (s, l) => s + l.quantity);

  /// One day's lines as create-order request lines.
  List<PublicOrderLine> orderLinesFor(String date) => linesFor(date)
      .map((l) => PublicOrderLine(
            productId: l.product.id,
            quantity: l.quantity,
            notes: l.notes,
            modifiers: l.modifiers,
          ))
      .toList();
}

/// Per-date cart controller. Each mutation is scoped to one delivery date and
/// mirrors [StoreCartController]'s merge/increment/decrement so line identity
/// and pricing are provably identical to the single-day cart.
class PreOrderCartController extends Notifier<PreOrderCartState> {
  @override
  PreOrderCartState build() => const PreOrderCartState({});

  void _setDate(String date, List<StoreCartLine> lines) {
    final next = {...state.byDate};
    if (lines.isEmpty) {
      next.remove(date);
    } else {
      next[date] = lines;
    }
    state = PreOrderCartState(next);
  }

  void add(
    String date,
    MenuProduct product, {
    List<SelectedModifier> modifiers = const [],
    int quantity = 1,
    String? notes,
  }) {
    final line = StoreCartLine(
      product: product,
      quantity: quantity,
      modifiers: modifiers,
      notes: notes,
    );
    final lines = [...state.linesFor(date)];
    final idx = lines.indexWhere((l) => l.signature == line.signature);
    if (idx >= 0) {
      lines[idx] = lines[idx].copyWith(quantity: lines[idx].quantity + quantity);
    } else {
      lines.add(line);
    }
    _setDate(date, lines);
  }

  void incrementSig(String date, String signature) {
    final lines = [...state.linesFor(date)];
    final idx = lines.indexWhere((l) => l.signature == signature);
    if (idx < 0) return;
    lines[idx] = lines[idx].copyWith(quantity: lines[idx].quantity + 1);
    _setDate(date, lines);
  }

  void decrementSig(String date, String signature) {
    final current = state.linesFor(date);
    final idx = current.indexWhere((l) => l.signature == signature);
    if (idx < 0) return;
    final next = current[idx].quantity - 1;
    if (next <= 0) {
      _setDate(date, current.where((l) => l.signature != signature).toList());
      return;
    }
    final lines = [...current];
    lines[idx] = lines[idx].copyWith(quantity: next);
    _setDate(date, lines);
  }

  void removeSig(String date, String signature) =>
      _setDate(date, state.linesFor(date).where((l) => l.signature != signature).toList());

  /// Drop a whole day from the basket.
  void removeDay(String date) => _setDate(date, const []);

  /// Empty the entire multi-day basket (after a successful checkout).
  void clearAll() => state = const PreOrderCartState({});
}
