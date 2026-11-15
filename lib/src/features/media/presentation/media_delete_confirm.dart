import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../models/media.dart';

/// Loads where each picture is shown (`MediaRepository.usage`).
typedef MediaUsageLoader = Future<Map<String, List<MediaUsagePlace>>> Function(
    List<String> ids);

/// Confirm a Media-library delete, saying first what it takes the picture off.
///
/// Deleting a picture also removes it from every product, logo, banner and
/// menu tile that uses it. On 2026-11-14 a shop tidying its Media page stripped
/// the photos off 49 products without knowing, because the old confirm only
/// said "permanently removed from your media library". So this checks usage
/// before the delete button can be pressed and names what will lose the
/// picture. When some of a selection is in use, the safe choice ("Delete only
/// the N unused") is the filled button and "Delete all" is the red one.
///
/// Returns the ids to delete (possibly fewer than [ids]), or null if cancelled.
/// A failed check never blocks a delete; it says it could not check instead
/// of implying the pictures are unused.
Future<List<String>?> confirmMediaDelete(
  BuildContext context, {
  required List<String> ids,
  required MediaUsageLoader loadUsage,
  String? singleName,
}) {
  return showDialog<List<String>>(
    context: context,
    builder: (_) => MediaDeleteDialog(
      ids: ids,
      loadUsage: loadUsage,
      singleName: singleName,
    ),
  );
}

class MediaDeleteDialog extends StatefulWidget {
  const MediaDeleteDialog({
    super.key,
    required this.ids,
    required this.loadUsage,
    this.singleName,
  });

  final List<String> ids;
  final MediaUsageLoader loadUsage;

  /// Set when deleting one picture from its detail sheet.
  final String? singleName;

  @override
  State<MediaDeleteDialog> createState() => _MediaDeleteDialogState();
}

class _MediaDeleteDialogState extends State<MediaDeleteDialog> {
  Map<String, List<MediaUsagePlace>>? _usage;
  bool _failed = false;

  bool get _single => widget.ids.length == 1;
  int get _n => widget.ids.length;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    setState(() {
      _usage = null;
      _failed = false;
    });
    try {
      final usage = await widget.loadUsage(widget.ids);
      if (mounted) setState(() => _usage = usage);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  List<String> get _inUse =>
      widget.ids.where((id) => (_usage?[id] ?? const []).isNotEmpty).toList();

  List<String> get _unused =>
      widget.ids.where((id) => (_usage?[id] ?? const []).isEmpty).toList();

  void _done(List<String> ids) => Navigator.pop(context, ids);

  @override
  Widget build(BuildContext context) {
    final title = widget.singleName != null
        ? 'Delete "${widget.singleName}"?'
        : 'Delete $_n ${_n == 1 ? 'image' : 'images'}?';
    return AlertDialog(
      title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(child: _body()),
      ),
      actions: _actions(),
    );
  }

  Widget _body() {
    const undo = 'This can’t be undone.';
    if (_failed) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Panel(
            color: AppColors.warning,
            headingColor: AppColors.cream900,
            heading: 'Couldn’t check where ${_single ? 'it is' : 'they are'} used',
            children: [
              Text(
                'If a product, logo or banner uses ${_single ? 'this picture' : 'one of these pictures'}, '
                'it will lose its picture.',
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Text(undo),
        ],
      );
    }
    final usage = _usage;
    if (usage == null) {
      return Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Checking where ${_single ? 'it is' : 'they are'} used…',
              style: const TextStyle(color: AppColors.charcoal500),
            ),
          ),
        ],
      );
    }
    final inUse = _inUse;
    if (inUse.isEmpty) {
      return Text(
        _single
            ? 'It isn’t used anywhere in your store. It will be removed from '
                'your media library and from storage. $undo'
            : 'None of them are used anywhere in your store. The selected '
                'images will be permanently removed from your media library and '
                'from storage. $undo',
      );
    }

    // Every place, listed once even when two selected pictures share it.
    final seen = <String>{};
    final places = <MediaUsagePlace>[];
    for (final id in inUse) {
      for (final p in usage[id]!) {
        if (seen.add(p.key)) places.add(p);
      }
    }
    final unused = _n - inUse.length;
    final losesPhoto =
        places.any((p) => p.kind == 'PRODUCT' || p.kind == 'GIFT_PACKAGE');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Panel(
          color: AppColors.danger,
          heading: _single
              ? 'This picture is in use'
              : '${inUse.length} of these $_n pictures ${inUse.length == 1 ? 'is' : 'are'} in use',
          children: [
            Text('Deleting ${inUse.length == 1 ? 'it' : 'them'} takes the picture off:'),
            const SizedBox(height: 6),
            for (final line in describeMediaUsage(places))
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('•  '),
                    Expanded(
                      child: Text(line,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                  ],
                ),
              ),
            if (losesPhoto) ...[
              const SizedBox(height: 8),
              const Text(
                'Products will show no photo until you choose a new one.',
                style: TextStyle(color: AppColors.charcoal600),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        Text(
          unused > 0
              ? 'The other $unused ${unused == 1 ? 'isn’t' : 'aren’t'} used anywhere. $undo'
              : undo,
        ),
      ],
    );
  }

  List<Widget> _actions() {
    final cancel = TextButton(
      onPressed: () => Navigator.pop(context),
      child: const Text('Cancel'),
    );
    final danger = FilledButton.styleFrom(backgroundColor: AppColors.danger);
    final all = List<String>.of(widget.ids);
    final deleteLabel = _single ? 'Delete' : 'Delete $_n';

    if (_failed) {
      return [
        cancel,
        TextButton(onPressed: _check, child: const Text('Check again')),
        FilledButton(
          style: danger,
          onPressed: () => _done(all),
          child: const Text('Delete anyway'),
        ),
      ];
    }
    if (_usage == null) {
      return [cancel, FilledButton(onPressed: null, child: Text(deleteLabel))];
    }
    final inUse = _inUse;
    if (inUse.isEmpty) {
      return [
        cancel,
        FilledButton(
          style: danger,
          onPressed: () => _done(all),
          child: Text(deleteLabel),
        ),
      ];
    }
    final unused = _unused;
    if (unused.isEmpty) {
      return [
        cancel,
        FilledButton(
          style: danger,
          onPressed: () => _done(all),
          child: Text(_single ? 'Delete anyway' : 'Delete all $_n anyway'),
        ),
      ];
    }
    return [
      cancel,
      TextButton(
        style: TextButton.styleFrom(foregroundColor: AppColors.danger),
        onPressed: () => _done(all),
        child: Text('Delete all $_n'),
      ),
      FilledButton(
        onPressed: () => _done(unused),
        child: Text('Delete only the ${unused.length} unused'),
      ),
    ];
  }
}

/// Human lines for a list of places, grouped by kind, shop-wide places first.
/// Long name lists are cut to [maxNames] with "and N more".
List<String> describeMediaUsage(List<MediaUsagePlace> places,
    {int maxNames = 5}) {
  String names(List<MediaUsagePlace> ps) {
    final shown = ps.take(maxNames).map((p) => p.name).join(', ');
    final more = ps.length - maxNames;
    return more > 0 ? '$shown and $more more' : shown;
  }

  List<MediaUsagePlace> of(String kind) =>
      places.where((p) => p.kind == kind).toList();

  final lines = <String>[];
  if (of('STORE_LOGO').isNotEmpty) lines.add('Your store logo');
  if (of('STOREFRONT_BACKGROUND').isNotEmpty) {
    lines.add('Your online store background');
  }
  if (of('SHOWCASE_BANNER').isNotEmpty) lines.add('Your Showcase banner');
  final tiles = of('MENU_TILE');
  if (tiles.isNotEmpty) {
    lines.add('${tiles.length == 1 ? 'Online menu tile' : '${tiles.length} online menu tiles'}: ${names(tiles)}');
  }
  final products = of('PRODUCT');
  if (products.isNotEmpty) {
    lines.add('${products.length} ${products.length == 1 ? 'product' : 'products'}: ${names(products)}');
  }
  final gifts = of('GIFT_PACKAGE');
  if (gifts.isNotEmpty) {
    lines.add('${gifts.length} ${gifts.length == 1 ? 'gift package' : 'gift packages'}: ${names(gifts)}');
  }
  final branches = of('BRANCH_LOGO');
  if (branches.isNotEmpty) {
    lines.add('${branches.length == 1 ? 'Branch logo' : '${branches.length} branch logos'}: ${names(branches)}');
  }
  return lines;
}

/// A tinted, bordered box with a bold heading.
class _Panel extends StatelessWidget {
  const _Panel({
    required this.color,
    required this.heading,
    required this.children,
    this.headingColor,
  });

  final Color color;
  final String heading;

  /// For a light [color] (amber) whose own shade is too pale to read as text.
  final Color? headingColor;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, size: 20, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  heading,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: headingColor ?? color,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }
}
