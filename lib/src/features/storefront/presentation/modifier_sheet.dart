import 'package:flutter/material.dart';

import '../../../core/utils/formatters.dart';
import '../data/storefront_models.dart';
import 'storefront_theme.dart';
import 'storefront_widgets.dart';

/// Presents the "Customize your plate" bottom sheet for a product that has
/// modifier groups, mirroring screen "2b · Modifier sheet" in
/// `design/storefront-prototype.html`.
///
/// Returns the selected modifiers when the customer taps "Add to cart", or
/// `null` if they dismiss the sheet (back gesture / scrim tap / handle drag).
Future<List<SelectedModifier>?> showModifierSheet(
  BuildContext context,
  MenuProduct product, {
  required String symbol,
}) {
  // Capture the tenant palette from the storefront-tree context *before*
  // opening the sheet — the sheet content mounts under the root Navigator,
  // outside BrandScope, so resolving it inside the builder would fall back to
  // the default palette.
  final brand = BrandScope.of(context);
  return showModalBottomSheet<List<SelectedModifier>>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Sf.surface,
    barrierColor: const Color(0x6B22160A), // rgba(34,22,10,.42), the warm scrim
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (_) =>
        _ModifierSheet(product: product, symbol: symbol, brand: brand),
  );
}

class _ModifierSheet extends StatefulWidget {
  const _ModifierSheet({
    required this.product,
    required this.symbol,
    required this.brand,
  });

  final MenuProduct product;
  final String symbol;
  final BrandPalette brand;

  @override
  State<_ModifierSheet> createState() => _ModifierSheetState();
}

class _ModifierSheetState extends State<_ModifierSheet> {
  /// Active, sorted groups (the model filters group `isActive` already, but we
  /// sort defensively and drop any group with no selectable options).
  late final List<ModifierGroup> _groups;

  /// Per-group selected option ids. Single-select groups hold 0 or 1 id;
  /// multi-select groups hold up to `maxSelections`.
  final Map<String, Set<String>> _selected = {};

  @override
  void initState() {
    super.initState();
    _groups = widget.product.modifierGroups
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

  double get _total => widget.product.sellingPrice + _modifiersTotal;

  /// Every required group must meet its minimum (a required group with
  /// `minSelections <= 0` still needs at least one pick).
  bool get _isValid {
    for (final g in _groups) {
      if (!g.required) continue;
      final count = (_selected[g.id] ?? const {}).length;
      final min = g.minSelections > 0 ? g.minSelections : 1;
      if (count < min) return false;
    }
    return true;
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

  List<SelectedModifier> _buildSelection() {
    final out = <SelectedModifier>[];
    for (final g in _groups) {
      final picked = _selected[g.id] ?? const {};
      for (final o in _optionsOf(g)) {
        if (!picked.contains(o.id)) continue;
        out.add(SelectedModifier(
          modifierId: o.id,
          groupId: g.id,
          groupName: g.name,
          modifierName: o.name,
          priceAdjustment: o.priceAdjustment,
        ));
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.product;
    final subtitle = (p.description != null && p.description!.trim().isNotEmpty)
        ? p.description!.trim()
        : 'Customize your plate';

    // Cap the sheet so long modifier lists scroll instead of overflowing.
    final maxHeight = MediaQuery.of(context).size.height * 0.85;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // drag handle
              Center(
                child: Container(
                  width: 44,
                  height: 5,
                  margin: const EdgeInsets.only(top: 4, bottom: 14),
                  decoration: BoxDecoration(
                    color: Sf.cream300,
                    borderRadius: BorderRadius.circular(Sf.radiusPill),
                  ),
                ),
              ),
              Text(p.name, style: Sf.display(20)),
              const SizedBox(height: 2),
              Text(subtitle, style: Sf.body(13, color: Sf.ink400)),
              const SizedBox(height: 16),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final g in _groups) _group(g),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SfPrimaryButton(
                label: 'Add to cart · ${_money(_total)}',
                onPressed:
                    _isValid ? () => Navigator.pop(context, _buildSelection()) : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _group(ModifierGroup g) {
    final options = _optionsOf(g);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 9),
            child: Row(
              children: [
                Expanded(
                  child: Text(g.name, style: Sf.body(14.5, weight: FontWeight.w600)),
                ),
                if (g.required)
                  _requiredPill()
                else
                  Text(_optionalHint(g), style: Sf.body(11.5, color: Sf.ink400)),
              ],
            ),
          ),
          for (var i = 0; i < options.length; i++)
            _option(g, options[i], isLast: i == options.length - 1),
        ],
      ),
    );
  }

  Widget _requiredPill() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(
          color: widget.brand.brand50,
          borderRadius: BorderRadius.circular(Sf.radiusPill),
        ),
        child: Text(
          'Required',
          style: Sf.body(11, weight: FontWeight.w700, color: widget.brand.brand700),
        ),
      );

  String _optionalHint(ModifierGroup g) {
    if (g.multiSelect && g.maxSelections > 0) {
      return 'Optional · up to ${g.maxSelections}';
    }
    return 'Optional';
  }

  Widget _option(ModifierGroup g, ModifierOption o, {required bool isLast}) {
    final picked = (_selected[g.id] ?? const {}).contains(o.id);
    final atCap = g.multiSelect &&
        g.maxSelections > 0 &&
        !picked &&
        (_selected[g.id] ?? const {}).length >= g.maxSelections;

    return InkWell(
      onTap: atCap ? null : () => _toggle(g, o),
      child: Container(
        decoration: BoxDecoration(
          border: isLast
              ? null
              : const Border(bottom: BorderSide(color: Sf.cream100)),
        ),
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: RichText(
                text: TextSpan(
                  text: o.name,
                  style: Sf.body(
                    14.5,
                    color: atCap ? Sf.ink400 : Sf.ink900,
                  ),
                  children: [
                    if (o.priceAdjustment > 0)
                      TextSpan(
                        text: '  +${_money(o.priceAdjustment)}',
                        style: Sf.body(13, color: Sf.ink400),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 10),
            g.multiSelect ? _checkbox(picked) : _radio(picked),
          ],
        ),
      ),
    );
  }

  Widget _radio(bool on) => Container(
        width: 21,
        height: 21,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: on ? widget.brand.brand500 : Sf.cream300, width: 2),
        ),
        child: on
            ? Center(
                child: Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.brand.brand500,
                  ),
                ),
              )
            : null,
      );

  Widget _checkbox(bool on) => Container(
        width: 21,
        height: 21,
        decoration: BoxDecoration(
          color: on ? widget.brand.brand500 : Sf.surface,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: on ? widget.brand.brand500 : Sf.cream300, width: 2),
        ),
        child: on
            ? const Icon(Icons.check_rounded, size: 14, color: Colors.white)
            : null,
      );

  String _money(num amount) => Formatters.money(amount, symbol: widget.symbol);
}
