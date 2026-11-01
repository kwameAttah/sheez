import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../storefront/presentation/storefront_widgets.dart';

/// One row of an arrange sheet: a main menu, a sub-menu or an item.
class ArrangeRow {
  const ArrangeRow({
    required this.id,
    required this.title,
    this.subtitle,
    this.photo,
    this.photoSeed,
  });

  final String id;
  final String title;
  final String? subtitle;

  /// Items show their photo (or the placeholder seeded by [photoSeed]); menus
  /// pass neither and show no thumbnail.
  final String? photo;
  final String? photoSeed;
}

/// Bottom sheet that puts [rows] in the order customers will see them,
/// numbered from the top: drag a row by its handle, or send it straight to the
/// top. Returns the ids in their new order, or null when closed without "Done".
Future<List<String>?> arrangeStorefrontRows(
  BuildContext context, {
  required String title,
  required String hint,
  required List<ArrangeRow> rows,
}) {
  return showModalBottomSheet<List<String>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _ArrangeSheet(title: title, hint: hint, rows: rows),
  );
}

class _ArrangeSheet extends StatefulWidget {
  const _ArrangeSheet({
    required this.title,
    required this.hint,
    required this.rows,
  });

  final String title;
  final String hint;
  final List<ArrangeRow> rows;

  @override
  State<_ArrangeSheet> createState() => _ArrangeSheetState();
}

class _ArrangeSheetState extends State<_ArrangeSheet> {
  late final List<ArrangeRow> _rows = [...widget.rows];

  void _toTop(int i) => setState(() => _rows.insert(0, _rows.removeAt(i)));

  @override
  Widget build(BuildContext context) {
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
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              '${widget.hint} Drag a row by its handle, or tap the arrow to send it to the top.',
              style: const TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: AppColors.charcoal500,
              ),
            ),
          ),
          Expanded(
            child: ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              buildDefaultDragHandles: false,
              itemCount: _rows.length,
              onReorder: (from, to) => setState(() {
                final r = _rows.removeAt(from);
                _rows.insert(to > from ? to - 1 : to, r);
              }),
              itemBuilder: (_, i) => _row(i),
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
                      Navigator.pop(context, [for (final r in _rows) r.id]),
                  child: const Text('Done'),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(int i) {
    final r = _rows[i];
    final seed = r.photoSeed;
    // A Material of its own, so the row paints while it is being dragged.
    return Material(
      key: ValueKey(r.id),
      type: MaterialType.transparency,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ReorderableDragStartListener(
              index: i,
              child: const Padding(
                padding: EdgeInsets.all(4),
                child: Icon(
                  Icons.drag_indicator_rounded,
                  color: AppColors.charcoal300,
                ),
              ),
            ),
            const SizedBox(width: 2),
            _Position(i + 1),
            if (seed != null) ...[
              const SizedBox(width: 10),
              SizedBox(
                width: 40,
                height: 40,
                child: SfProductImage(
                  url: r.photo,
                  seed: seed,
                  height: 40,
                  borderRadius: 10,
                ),
              ),
            ],
          ],
        ),
        title: Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: r.subtitle == null ? null : Text(r.subtitle!),
        trailing: IconButton(
          tooltip: 'Move to top',
          // Disabled rather than hidden on the first row, so rows don't shift.
          onPressed: i == 0 ? null : () => _toTop(i),
          icon: const Icon(Icons.vertical_align_top_rounded, size: 20),
        ),
      ),
    );
  }
}

/// The row's place in the order: 1 is what customers see first.
class _Position extends StatelessWidget {
  const _Position(this.n);

  final int n;

  @override
  Widget build(BuildContext context) {
    final top = n == 1;
    return Container(
      width: 26,
      height: 26,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: top ? AppColors.brand500 : AppColors.brand50,
        shape: BoxShape.circle,
      ),
      child: Text(
        '$n',
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: top ? Colors.white : AppColors.brand700,
        ),
      ),
    );
  }
}
