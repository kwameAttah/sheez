import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/storefront_models.dart';

/// One line in the storefront cart. Unlike the POS cart, lines carry their
/// selected modifiers; the same product chosen with different modifiers forms
/// separate lines (distinguished by [signature]).
class StoreCartLine {
  const StoreCartLine({
    required this.product,
    required this.quantity,
    this.modifiers = const [],
    this.notes,
  });

  final MenuProduct product;
  final int quantity;
  final List<SelectedModifier> modifiers;
  final String? notes;

  /// Identity used to merge/locate lines: product id + the sorted modifier ids,
  /// + the note when there is one. A line with no note keeps the bare
  /// `id#mods` signature the menu's quick-add stepper looks up, and two plates
  /// of the same dish with DIFFERENT notes stay separate lines — merging them
  /// would silently drop one customer request.
  String get signature {
    final mods = (modifiers.map((m) => m.modifierId).toList()..sort()).join(',');
    final note = notes?.trim() ?? '';
    return '${product.id}#$mods${note.isEmpty ? '' : '|$note'}';
  }

  double get unitPrice =>
      product.sellingPrice + modifiers.fold<double>(0, (s, m) => s + m.priceAdjustment);

  double get lineTotal => unitPrice * quantity;

  /// "Grilled chicken, extra sauce" — shown under the product name.
  String? get modifierLabel =>
      modifiers.isEmpty ? null : modifiers.map((m) => m.modifierName).join(', ');

  StoreCartLine copyWith({int? quantity}) => StoreCartLine(
        product: product,
        quantity: quantity ?? this.quantity,
        modifiers: modifiers,
        notes: notes,
      );
}

class StoreCartState {
  const StoreCartState(this.lines);
  final List<StoreCartLine> lines;

  bool get isEmpty => lines.isEmpty;
  int get itemCount => lines.fold(0, (s, l) => s + l.quantity);
  double get subtotal => lines.fold<double>(0, (s, l) => s + l.lineTotal);
}

/// Single-cart controller for the public storefront (cf. the POS multi-tab
/// [CartController]). Mutates by line [signature] so modifier variants coexist.
class StoreCartController extends Notifier<StoreCartState> {
  @override
  StoreCartState build() => const StoreCartState([]);

  void _set(List<StoreCartLine> lines) => state = StoreCartState(lines);

  /// Add [product] (optionally with [modifiers]); merges into an identical line.
  void add(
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
    final idx = state.lines.indexWhere((l) => l.signature == line.signature);
    if (idx >= 0) {
      final copy = [...state.lines];
      copy[idx] = copy[idx].copyWith(quantity: copy[idx].quantity + quantity);
      _set(copy);
    } else {
      _set([...state.lines, line]);
    }
  }

  void incrementSig(String signature) {
    final copy = [...state.lines];
    final idx = copy.indexWhere((l) => l.signature == signature);
    if (idx < 0) return;
    copy[idx] = copy[idx].copyWith(quantity: copy[idx].quantity + 1);
    _set(copy);
  }

  void decrementSig(String signature) {
    final idx = state.lines.indexWhere((l) => l.signature == signature);
    if (idx < 0) return;
    final next = state.lines[idx].quantity - 1;
    if (next <= 0) {
      _set(state.lines.where((l) => l.signature != signature).toList());
      return;
    }
    final copy = [...state.lines];
    copy[idx] = copy[idx].copyWith(quantity: next);
    _set(copy);
  }

  void removeSig(String signature) =>
      _set(state.lines.where((l) => l.signature != signature).toList());

  void clear() => _set(const []);

  /// Total quantity of [productId] across all lines — drives the menu's
  /// quick-add stepper for products that have no modifiers.
  int quantityOfProduct(String productId) =>
      state.lines.where((l) => l.product.id == productId).fold(0, (s, l) => s + l.quantity);

  /// Materialise the cart as create-order request lines.
  List<PublicOrderLine> toOrderLines() => state.lines
      .map((l) => PublicOrderLine(
            productId: l.product.id,
            quantity: l.quantity,
            notes: l.notes,
            modifiers: l.modifiers,
          ))
      .toList();
}

final storeCartProvider =
    NotifierProvider<StoreCartController, StoreCartState>(StoreCartController.new);
