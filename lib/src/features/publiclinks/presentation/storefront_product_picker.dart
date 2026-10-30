import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../storefront/data/storefront_models.dart';
import '../../storefront/presentation/storefront_widgets.dart';

/// Bottom-sheet product picker shared by the custom menu builder and the
/// Showcase featured list. Returns the new id list, or null when dismissed.
///
/// Order is the shop's: ids already picked keep their place and new picks are
/// appended, so re-opening the picker never reshuffles a menu.
Future<List<String>?> pickStorefrontProducts(
  BuildContext context, {
  required List<MenuProduct> products,
  required List<String> selected,
  required String title,
  required String symbol,
  int? max,
}) {
  return showModalBottomSheet<List<String>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _PickerSheet(
      products: products,
      initial: selected,
      title: title,
      symbol: symbol,
      max: max,
    ),
  );
}

class _PickerSheet extends StatefulWidget {
  const _PickerSheet({
    required this.products,
    required this.initial,
    required this.title,
    required this.symbol,
    this.max,
  });

  final List<MenuProduct> products;
  final List<String> initial;
  final String title;
  final String symbol;
  final int? max;

  @override
  State<_PickerSheet> createState() => _PickerSheetState();
}

class _PickerSheetState extends State<_PickerSheet> {
  late final List<String> _picked = [
    // Drop ids that are no longer on sale — the store won't show them anyway.
    for (final id in widget.initial)
      if (widget.products.any((p) => p.id == id)) id,
  ];
  String _query = '';

  bool get _full => widget.max != null && _picked.length >= widget.max!;

  void _toggle(String id) {
    setState(() {
      if (_picked.contains(id)) {
        _picked.remove(id);
      } else if (!_full) {
        _picked.add(id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final shown = q.isEmpty
        ? widget.products
        : widget.products
              .where((p) => p.name.toLowerCase().contains(q))
              .toList();
    final count = _picked.length;

    return SizedBox(
      height: MediaQuery.sizeOf(context).height * .86,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.title,
                    style: AppTypography.display(size: 20),
                  ),
                ),
                Text(
                  widget.max == null
                      ? '$count picked'
                      : '$count / ${widget.max}',
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppColors.charcoal500,
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              onChanged: (v) => setState(() => _query = v),
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search_rounded),
                hintText: 'Search products',
                isDense: true,
              ),
            ),
          ),
          if (_full)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
              child: Text(
                'That is the most you can pick. Untick one to swap it.',
                style: TextStyle(fontSize: 12.5, color: AppColors.brand700),
              ),
            ),
          Expanded(
            child: shown.isEmpty
                ? const Center(
                    child: Text(
                      'No products match.',
                      style: TextStyle(color: AppColors.charcoal500),
                    ),
                  )
                : ListView.builder(
                    itemCount: shown.length,
                    itemBuilder: (_, i) {
                      final p = shown[i];
                      final on = _picked.contains(p.id);
                      return CheckboxListTile(
                        value: on,
                        onChanged: on || !_full ? (_) => _toggle(p.id) : null,
                        controlAffinity: ListTileControlAffinity.trailing,
                        activeColor: AppColors.brand500,
                        secondary: SizedBox(
                          width: 44,
                          height: 44,
                          child: SfProductImage(
                            url: p.image,
                            seed: p.name,
                            height: 44,
                            borderRadius: 10,
                          ),
                        ),
                        title: Text(
                          p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          Formatters.money(
                            p.sellingPrice,
                            symbol: widget.symbol,
                          ),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton(
                  onPressed: () =>
                      Navigator.pop(context, List<String>.of(_picked)),
                  child: Text(
                    count == 1 ? 'Done · 1 picked' : 'Done · $count picked',
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
