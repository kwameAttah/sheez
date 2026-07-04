import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_typography.dart';

/// Bottom-sheet picker with a search box — for lists too tall for a plain
/// [DropdownButton] (a 200-product menu, a growing ingredient catalog…).
/// Filters client-side on the label (and optional detail line). Returns the
/// picked item, or null when dismissed.
Future<T?> showSearchablePicker<T>({
  required BuildContext context,
  required String title,
  required List<T> items,
  required String Function(T) labelOf,
  String Function(T)? detailOf,
  T? selected,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _SearchablePickerSheet<T>(
      title: title,
      items: items,
      labelOf: labelOf,
      detailOf: detailOf,
      selected: selected,
    ),
  );
}

class _SearchablePickerSheet<T> extends StatefulWidget {
  const _SearchablePickerSheet({
    required this.title,
    required this.items,
    required this.labelOf,
    this.detailOf,
    this.selected,
  });

  final String title;
  final List<T> items;
  final String Function(T) labelOf;
  final String Function(T)? detailOf;
  final T? selected;

  @override
  State<_SearchablePickerSheet<T>> createState() =>
      _SearchablePickerSheetState<T>();
}

class _SearchablePickerSheetState<T> extends State<_SearchablePickerSheet<T>> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? widget.items
        : widget.items.where((item) {
            final label = widget.labelOf(item).toLowerCase();
            final detail = widget.detailOf?.call(item).toLowerCase() ?? '';
            return label.contains(q) || detail.contains(q);
          }).toList();

    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.72,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
              child: Text(widget.title, style: AppTypography.display(size: 20)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
              child: TextField(
                controller: _query,
                autofocus: true,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'Search…',
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: q.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () =>
                              setState(() => _query.clear()),
                        ),
                ),
              ),
            ),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(
                      child: Text('No matches',
                          style: TextStyle(color: AppColors.charcoal400)),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 20),
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const Divider(
                          height: 1, color: AppColors.cream100),
                      itemBuilder: (_, i) {
                        final item = filtered[i];
                        final detail = widget.detailOf?.call(item);
                        final isSelected = item == widget.selected;
                        return ListTile(
                          dense: true,
                          title: Text(widget.labelOf(item)),
                          subtitle: detail == null || detail.isEmpty
                              ? null
                              : Text(detail,
                                  style: const TextStyle(fontSize: 12)),
                          trailing: isSelected
                              ? const Icon(Icons.check_rounded,
                                  color: AppColors.brand600, size: 20)
                              : null,
                          onTap: () => Navigator.pop(context, item),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A tap-to-pick form field that pairs with [showSearchablePicker] — looks
/// like the app's dropdowns (InputDecorator + label) but opens the searchable
/// sheet instead of a dropdown overlay.
class SearchablePickerField extends StatelessWidget {
  const SearchablePickerField({
    super.key,
    required this.label,
    required this.value,
    required this.onTap,
    this.hint = 'Choose',
  });

  final String label;
  final String? value;
  final String hint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: InputDecorator(
        decoration: InputDecoration(labelText: label),
        child: Row(
          children: [
            Expanded(
              child: Text(
                value ?? hint,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color:
                      value == null ? AppColors.charcoal400 : AppColors.charcoal800,
                ),
              ),
            ),
            const Icon(Icons.unfold_more_rounded,
                size: 18, color: AppColors.charcoal400),
          ],
        ),
      ),
    );
  }
}
