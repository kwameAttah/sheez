import 'package:flutter/material.dart';

import '../../../core/utils/formatters.dart';
import '../data/storefront_models.dart';
import 'storefront_theme.dart';
import 'storefront_widgets.dart';

/// What the customer chose on the item page: the options, how many, and an
/// optional note for the kitchen.
class ItemSheetResult {
  const ItemSheetResult({
    this.modifiers = const [],
    this.quantity = 1,
    this.notes,
  });

  final List<SelectedModifier> modifiers;
  final int quantity;

  /// Trimmed; null when the customer wrote nothing.
  final String? notes;
}

/// Longest note a customer can attach to one item.
const kItemNoteMaxLength = 200;

/// The item page every storefront design opens: the photo, name, price and
/// description, the product's option groups ("Extras", "Care for a drink" …)
/// as tick rows with the extra charge on the right, a note for the kitchen,
/// and a bar with the quantity and a live total.
///
/// Returns what the customer chose when they tap Add, or `null` if they close
/// the sheet (back gesture / scrim tap / the ✕).
///
/// A product with no option groups shows the same page without them, so a
/// layout may open it for any item.
Future<ItemSheetResult?> showItemSheet(
  BuildContext context,
  MenuProduct product, {
  required String symbol,
  bool popular = false,
}) {
  // Capture the tenant palette from the storefront-tree context *before*
  // opening the sheet — the sheet content mounts under the root Navigator,
  // outside BrandScope, so resolving it inside the builder would fall back to
  // the default palette.
  final brand = BrandScope.of(context);
  return showModalBottomSheet<ItemSheetResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Sf.cream50,
    barrierColor: const Color(0x6B22160A), // rgba(34,22,10,.42), the warm scrim
    clipBehavior: Clip.antiAlias,
    // A phone gets the full width; a desktop gets a phone-sized sheet instead
    // of options stretched across the window.
    constraints: const BoxConstraints(maxWidth: 560),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => BrandScope(
      palette: brand,
      child: _ItemSheet(product: product, symbol: symbol, popular: popular),
    ),
  );
}

class _ItemSheet extends StatefulWidget {
  const _ItemSheet({
    required this.product,
    required this.symbol,
    required this.popular,
  });

  final MenuProduct product;
  final String symbol;
  final bool popular;

  @override
  State<_ItemSheet> createState() => _ItemSheetState();
}

class _ItemSheetState extends State<_ItemSheet> {
  /// Active, sorted groups (the model filters group `isActive` already, but we
  /// sort defensively and drop any group with no selectable options).
  late final List<ModifierGroup> _groups;

  /// Per-group selected option ids. Single-select groups hold 0 or 1 id;
  /// multi-select groups hold up to `maxSelections`.
  final Map<String, Set<String>> _selected = {};

  final _note = TextEditingController();
  int _quantity = 1;

  @override
  void initState() {
    super.initState();
    _groups =
        widget.product.modifierGroups
            .where((g) => _optionsOf(g).isNotEmpty)
            .toList()
          ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

    // Pre-select defaults: every default option for multi-select; for
    // single-select, the first default (or nothing — required groups force a
    // choice via the disabled CTA).
    for (final g in _groups) {
      final options = _optionsOf(g);
      if (g.multiSelect) {
        _selected[g.id] = options
            .where((o) => o.isDefault)
            .map((o) => o.id)
            .take(g.maxSelections > 0 ? g.maxSelections : options.length)
            .toSet();
      } else {
        final def = options.where((o) => o.isDefault);
        _selected[g.id] = {if (def.isNotEmpty) def.first.id};
      }
    }
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  /// Active options for a group, sorted by `sortOrder`.
  List<ModifierOption> _optionsOf(ModifierGroup g) =>
      (g.modifiers.where((o) => o.isActive).toList())
        ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

  double get _modifiersTotal {
    var sum = 0.0;
    for (final g in _groups) {
      final picked = _selected[g.id] ?? const {};
      for (final o in _optionsOf(g)) {
        if (picked.contains(o.id)) sum += o.priceAdjustment;
      }
    }
    return sum;
  }

  /// One plate, options included.
  double get _unit => widget.product.sellingPrice + _modifiersTotal;

  double get _total => _unit * _quantity;

  /// The first required group still short of its minimum (a required group
  /// with `minSelections <= 0` still needs at least one pick), or null when
  /// the item can be added.
  ModifierGroup? get _missing {
    for (final g in _groups) {
      if (!g.required) continue;
      final count = (_selected[g.id] ?? const {}).length;
      final min = g.minSelections > 0 ? g.minSelections : 1;
      if (count < min) return g;
    }
    return null;
  }

  void _toggle(ModifierGroup g, ModifierOption o) {
    setState(() {
      final picked = _selected.putIfAbsent(g.id, () => <String>{});
      if (g.multiSelect) {
        if (picked.contains(o.id)) {
          picked.remove(o.id);
        } else {
          // Enforce the max — silently ignore taps beyond the cap.
          if (g.maxSelections > 0 && picked.length >= g.maxSelections) return;
          picked.add(o.id);
        }
      } else {
        // Single-select: required groups can't be unticked, optional ones can.
        if (picked.contains(o.id)) {
          if (!g.required) picked.clear();
        } else {
          picked
            ..clear()
            ..add(o.id);
        }
      }
    });
  }

  ItemSheetResult _result() {
    final out = <SelectedModifier>[];
    for (final g in _groups) {
      final picked = _selected[g.id] ?? const {};
      for (final o in _optionsOf(g)) {
        if (!picked.contains(o.id)) continue;
        out.add(
          SelectedModifier(
            modifierId: o.id,
            groupId: g.id,
            groupName: g.name,
            modifierName: o.name,
            priceAdjustment: o.priceAdjustment,
          ),
        );
      }
    }
    final note = _note.text.trim();
    return ItemSheetResult(
      modifiers: out,
      quantity: _quantity,
      notes: note.isEmpty ? null : note,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.product;
    final hasPhoto = p.image != null && p.image!.isNotEmpty;
    final description = p.description?.trim() ?? '';
    final media = MediaQuery.of(context);
    // Tall enough to read as a page, never the whole screen: the strip of
    // store behind it is what tells the customer they can go back.
    final maxHeight = (media.size.height - media.padding.top) * 0.94;
    final missing = _missing;

    return Padding(
      // Keep the note field (and the Add bar) above the keyboard.
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: Stack(
                children: [
                  SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (hasPhoto)
                          SfProductImage(
                            url: p.image,
                            seed: p.name,
                            height: 220,
                          ),
                        _block(
                          first: !hasPhoto,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (widget.popular) ...[
                                const SfPopularBadge(),
                                const SizedBox(height: 8),
                              ],
                              Padding(
                                // Clear of the ✕ when there is no photo.
                                padding: EdgeInsets.only(
                                  right: hasPhoto ? 0 : 44,
                                ),
                                child: Text(
                                  p.name,
                                  style: Sf.display(21, height: 1.2),
                                ),
                              ),
                              const SizedBox(height: 5),
                              SfPriceText(
                                p.sellingPrice,
                                symbol: widget.symbol,
                                size: 19,
                                weight: FontWeight.w700,
                              ),
                              if (description.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Text(
                                  description,
                                  style: Sf.body(
                                    13.5,
                                    weight: FontWeight.w400,
                                    color: Sf.ink600,
                                    height: 1.45,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        for (final g in _groups) _block(child: _group(g)),
                        _block(child: _noteField()),
                        const SizedBox(height: 10),
                      ],
                    ),
                  ),
                  Positioned(
                    top: 12,
                    right: 12,
                    child: _CloseButton(
                      onTap: () => Navigator.of(context).pop(),
                    ),
                  ),
                ],
              ),
            ),
            _bar(missing),
          ],
        ),
      ),
    );
  }

  /// A white, rounded section on the cream sheet — the info, each option
  /// group, the note.
  Widget _block({required Widget child, bool first = false}) => Container(
    margin: EdgeInsets.only(top: first ? 0 : 8),
    padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
    decoration: BoxDecoration(
      color: Sf.surface,
      borderRadius: first
          ? const BorderRadius.vertical(bottom: Radius.circular(20))
          : BorderRadius.circular(20),
    ),
    child: child,
  );

  Widget _group(ModifierGroup g) {
    final options = _optionsOf(g);
    final unmet = identical(g, _missing);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Text(
                g.name,
                style: Sf.body(16.5, weight: FontWeight.w700, height: 1.25),
              ),
            ),
            const SizedBox(width: 10),
            if (g.required)
              _requiredPill(unmet: unmet)
            else
              Text(_optionalHint(g), style: Sf.body(12, color: Sf.ink400)),
          ],
        ),
        const SizedBox(height: 6),
        for (var i = 0; i < options.length; i++)
          _option(g, options[i], isLast: i == options.length - 1),
      ],
    );
  }

  Widget _requiredPill({required bool unmet}) {
    final brand = BrandScope.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: unmet ? brand.brand50 : Sf.sage50,
        borderRadius: BorderRadius.circular(Sf.radiusPill),
      ),
      child: Text(
        unmet ? 'Required' : 'Done',
        style: Sf.body(
          11,
          weight: FontWeight.w700,
          color: unmet ? brand.brand700 : Sf.sage700,
        ),
      ),
    );
  }

  String _optionalHint(ModifierGroup g) {
    if (g.multiSelect && g.maxSelections > 0) {
      return 'Optional · up to ${g.maxSelections}';
    }
    return 'Optional';
  }

  Widget _option(ModifierGroup g, ModifierOption o, {required bool isLast}) {
    final picked = (_selected[g.id] ?? const {}).contains(o.id);
    final atCap =
        g.multiSelect &&
        g.maxSelections > 0 &&
        !picked &&
        (_selected[g.id] ?? const {}).length >= g.maxSelections;
    final price = _adjustment(o.priceAdjustment);

    return Semantics(
      checked: g.multiSelect ? picked : null,
      selected: g.multiSelect ? null : picked,
      inMutuallyExclusiveGroup: !g.multiSelect,
      enabled: !atCap,
      child: InkWell(
        onTap: atCap ? null : () => _toggle(g, o),
        child: Container(
          decoration: BoxDecoration(
            border: isLast
                ? null
                : const Border(bottom: BorderSide(color: Sf.cream100)),
          ),
          padding: const EdgeInsets.symmetric(vertical: 13),
          child: Row(
            children: [
              g.multiSelect ? _checkbox(picked) : _radio(picked),
              const SizedBox(width: 13),
              Expanded(
                child: Text(
                  o.name,
                  style: Sf.body(
                    14.5,
                    color: atCap ? Sf.ink400 : Sf.ink900,
                    height: 1.3,
                  ),
                ),
              ),
              if (price != null) ...[
                const SizedBox(width: 12),
                Text(
                  price,
                  style: Sf.body(
                    14,
                    weight: picked ? FontWeight.w700 : FontWeight.w500,
                    color: atCap ? Sf.ink400 : Sf.ink700,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// "+GH₵54.00" on the right of an option; nothing for a free one.
  String? _adjustment(double amount) {
    if (amount == 0) return null;
    return '${amount > 0 ? '+' : '−'}${_money(amount.abs())}';
  }

  Widget _radio(bool on) {
    final brand = BrandScope.of(context);
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: on ? brand.brand500 : Sf.cream300, width: 2),
      ),
      child: on
          ? Center(
              child: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: brand.brand500,
                ),
              ),
            )
          : null,
    );
  }

  Widget _checkbox(bool on) {
    final brand = BrandScope.of(context);
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        color: on ? brand.brand500 : Sf.surface,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: on ? brand.brand500 : Sf.cream300, width: 2),
      ),
      child: on
          ? const Icon(Icons.check_rounded, size: 15, color: Colors.white)
          : null,
    );
  }

  Widget _noteField() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        controller: _note,
        minLines: 1,
        maxLines: 3,
        maxLength: kItemNoteMaxLength,
        textCapitalization: TextCapitalization.sentences,
        style: Sf.body(14.5, weight: FontWeight.w400),
        cursorColor: BrandScope.of(context).brand500,
        // Every border and the fill are switched off explicitly: the app theme
        // otherwise draws its own box inside this one.
        decoration: InputDecoration(
          isDense: true,
          filled: false,
          contentPadding: EdgeInsets.zero,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          counterText: '',
          hintText: 'Add a note',
          hintStyle: Sf.body(14.5, weight: FontWeight.w400, color: Sf.ink400),
        ),
      ),
      const SizedBox(height: 6),
      Text(
        'It may not be possible to meet all requests',
        style: Sf.body(11.5, weight: FontWeight.w400, color: Sf.ink400),
      ),
    ],
  );

  /// Quantity on the left, Add with the running total on the right.
  Widget _bar(ModifierGroup? missing) => Container(
    decoration: const BoxDecoration(
      color: Sf.surface,
      border: Border(top: BorderSide(color: Sf.cream200)),
    ),
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
    child: SafeArea(
      top: false,
      child: Row(
        children: [
          _QuantityPill(
            quantity: _quantity,
            onChanged: (q) => setState(() => _quantity = q),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: SfPrimaryButton(
              label: missing != null
                  ? 'Choose ${missing.name}'
                  : 'Add · ${_money(_total)}',
              onPressed: missing == null
                  ? () => Navigator.pop(context, _result())
                  : null,
            ),
          ),
        ],
      ),
    ),
  );

  String _money(num amount) => Formatters.money(amount, symbol: widget.symbol);
}

/// `− 1 +` — how many of this item, 1 to 99.
class _QuantityPill extends StatelessWidget {
  const _QuantityPill({required this.quantity, required this.onChanged});

  final int quantity;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget button(IconData icon, String label, VoidCallback? onTap) =>
        Semantics(
          button: true,
          label: label,
          child: InkWell(
            onTap: onTap,
            customBorder: const CircleBorder(),
            child: SizedBox(
              width: 40,
              height: 52,
              child: Icon(
                icon,
                size: 20,
                color: onTap == null ? Sf.cream300 : Sf.ink900,
              ),
            ),
          ),
        );

    return Material(
      color: Sf.cream50,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Sf.radiusInput),
        side: const BorderSide(color: Sf.cream200),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          button(
            Icons.remove_rounded,
            'One less',
            quantity > 1 ? () => onChanged(quantity - 1) : null,
          ),
          SizedBox(
            width: 26,
            child: Text(
              '$quantity',
              textAlign: TextAlign.center,
              style: Sf.body(16, weight: FontWeight.w700),
            ),
          ),
          button(
            Icons.add_rounded,
            'One more',
            quantity < 99 ? () => onChanged(quantity + 1) : null,
          ),
        ],
      ),
    );
  }
}

/// The round ✕ over the photo (or the top-right corner when there is none).
class _CloseButton extends StatelessWidget {
  const _CloseButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: 'Close',
    child: DecoratedBox(
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: Color(0x29342818),
            blurRadius: 10,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: Material(
        color: Sf.surface,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: const SizedBox(
            width: 34,
            height: 34,
            child: Icon(Icons.close_rounded, size: 19, color: Sf.ink900),
          ),
        ),
      ),
    ),
  );
}
