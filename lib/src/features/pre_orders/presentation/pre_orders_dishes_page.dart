import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/skeletons.dart';
import '../../media/presentation/media_picker.dart';
import '../data/pre_orders_models.dart';
import '../data/pre_orders_repository.dart';

/// Pre-Orders → Dishes. Manages the daily-menu dish catalog: the `privateOnly`
/// products offered only through the link-only daily menus and kept out of the
/// POS + public storefront. Add dishes, edit their name/description/price, and
/// archive/restore them. Assigning dishes to specific days stays in Daily Menus.
class PreOrdersDishesPage extends ConsumerStatefulWidget {
  const PreOrdersDishesPage({super.key});

  @override
  ConsumerState<PreOrdersDishesPage> createState() => _PreOrdersDishesPageState();
}

class _PreOrdersDishesPageState extends ConsumerState<PreOrdersDishesPage> {
  final _search = TextEditingController();
  bool _showArchived = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// New dishes inherit the category of the existing dishes ("Daily Menu") so
  /// they group with them; null when there are none yet.
  String? _inheritCategoryId(List<DailyDish> dishes) {
    for (final d in dishes) {
      if (d.categoryId != null && d.categoryId!.isNotEmpty) return d.categoryId;
    }
    return null;
  }

  /// Human reading order (the wire order is SUN-first).
  static const _dayOrder = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];

  /// Which weekday(s) each dish is served on, derived from the links' Daily
  /// Menus (`availability.<DAY>.menuProductIds`).
  ///
  /// This is what makes two same-named dishes tell-apart-able: a rota can serve
  /// the same dish on two days (e.g. Waakye on Tue AND Sat), which are separate
  /// dish records and legitimately both appear in this catalog.
  ///
  /// A day whose `menuProductIds` is null offers the *whole* menu, so it says
  /// nothing about a specific dish — skip it rather than tag every dish with it.
  Map<String, List<String>> _daysByDish(List<PrivateLink>? links) {
    if (links == null) return const {};
    final acc = <String, Set<String>>{};
    for (final link in links) {
      link.availability.forEach((day, rule) {
        final ids = rule.menuProductIds;
        if (ids == null) return; // unrestricted day — not a per-dish assignment
        for (final id in ids) {
          (acc[id] ??= <String>{}).add(day);
        }
      });
    }
    return {
      for (final e in acc.entries)
        e.key: _dayOrder.where(e.value.contains).toList(),
    };
  }

  void _snack(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? AppColors.danger : null,
      ),
    );
  }

  Future<void> _openEditor({DailyDish? dish, required List<DailyDish> all}) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _DishEditorSheet(dish: dish, inheritCategoryId: _inheritCategoryId(all)),
    );
    if (saved == true && mounted) ref.invalidate(dailyDishesProvider);
  }

  Future<void> _toggleArchived(DailyDish d) async {
    try {
      await ref.read(preOrdersRepositoryProvider).setDishActive(d.id, !d.isActive);
      if (!mounted) return;
      ref.invalidate(dailyDishesProvider);
      _snack(d.isActive ? '"${d.name}" archived' : '"${d.name}" restored');
    } on ApiException catch (e) {
      _snack(e.message, error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dishesAsync = ref.watch(dailyDishesProvider);
    // Day badges come from the links' Daily Menus. Absent/failed is fine — the
    // list just renders without badges rather than blocking on it.
    final days = _daysByDish(ref.watch(preOrdersLinksProvider).valueOrNull);

    return Scaffold(
      body: dishesAsync.when(
        loading: () => const SkeletonList(),
        error: (err, _) => ErrorState(
          message: err is ApiException
              ? err.message
              : "We couldn't load your daily dishes.",
          onRetry: () => ref.invalidate(dailyDishesProvider),
        ),
        data: (dishes) => _body(dishes, days),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openEditor(all: dishesAsync.valueOrNull ?? const []),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Add dish'),
      ),
    );
  }

  Widget _body(List<DailyDish> dishes, Map<String, List<String>> daysByDish) {
    final q = _search.text.trim().toLowerCase();
    final archivedCount = dishes.where((d) => !d.isActive).length;
    var visible = dishes.where((d) {
      if (!_showArchived && !d.isActive) return false;
      if (q.isEmpty) return true;
      return d.name.toLowerCase().contains(q) ||
          (d.description?.toLowerCase().contains(q) ?? false) ||
          (d.sku?.toLowerCase().contains(q) ?? false);
    }).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
      children: [
        Text('Daily Dishes', style: AppTypography.display(size: 26)),
        const SizedBox(height: 4),
        const Text(
          'The dishes offered through your daily pre-order menus. These are kept '
          'separate from the POS and public storefront. Assign them to specific '
          'days under Daily Menus.',
          style: TextStyle(color: AppColors.charcoal500),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: 'Search dishes…',
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
            suffixIcon: q.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () => setState(_search.clear),
                  ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Text(
              '${visible.length} dish${visible.length == 1 ? '' : 'es'}',
              style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
            ),
            const Spacer(),
            if (archivedCount > 0)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Show archived ($archivedCount)',
                    style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
                  ),
                  Switch(
                    value: _showArchived,
                    onChanged: (v) => setState(() => _showArchived = v),
                  ),
                ],
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (visible.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 40),
            child: EmptyState(
              icon: Icons.ramen_dining_outlined,
              title: dishes.isEmpty ? 'No daily dishes yet' : 'No matching dishes',
              message: dishes.isEmpty
                  ? 'Add your first dish, then schedule it under Daily Menus.'
                  : 'Try a different search.',
            ),
          )
        else
          for (final dish in visible) ...[
            _DishCard(
              dish: dish,
              days: daysByDish[dish.id] ?? const [],
              onEdit: () => _openEditor(dish: dish, all: dishes),
              onToggleArchived: () => _toggleArchived(dish),
            ),
            const SizedBox(height: 10),
          ],
      ],
    );
  }
}

class _DishCard extends StatelessWidget {
  const _DishCard({
    required this.dish,
    required this.days,
    required this.onEdit,
    required this.onToggleArchived,
  });

  final DailyDish dish;

  /// Weekdays this dish is served on (from Daily Menus). Empty when no day
  /// restricts its menu — then every dish is offered every day and a badge
  /// would be noise.
  final List<String> days;

  final VoidCallback onEdit;
  final VoidCallback onToggleArchived;

  @override
  Widget build(BuildContext context) {
    final dimmed = !dish.isActive;
    return AppCard(
      padding: const EdgeInsets.all(12),
      onTap: onEdit,
      child: Opacity(
        opacity: dimmed ? 0.55 : 1,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Thumb(image: dish.image),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          dish.name,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                            color: AppColors.charcoal900,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        Formatters.money(dish.sellingPrice),
                        style: AppTypography.mono(size: 15, weight: FontWeight.w700)
                            .copyWith(color: AppColors.brand700),
                      ),
                    ],
                  ),
                  if (dish.description != null && dish.description!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      dish.description!,
                      style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (!dish.isActive)
                              const _Pill(
                                label: 'Archived',
                                bg: AppColors.charcoal100,
                                fg: AppColors.charcoal600,
                              ),
                            // The day(s) this dish is served. On a weekly rota the
                            // same dish can legitimately exist twice (e.g. Waakye
                            // on Tue AND Sat) — the day is what tells them apart.
                            for (final day in days)
                              _Pill(
                                label: day,
                                bg: AppColors.brand50,
                                fg: AppColors.brand700,
                                mono: true,
                              ),
                          ],
                        ),
                      ),
                      if (dish.sku != null && dish.sku!.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          dish.sku!,
                          style: AppTypography.mono(size: 11)
                              .copyWith(color: AppColors.charcoal400),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            _DishMenu(dish: dish, onEdit: onEdit, onToggleArchived: onToggleArchived),
          ],
        ),
      ),
    );
  }
}

/// Small rounded label used for the "Archived" state and the weekday badges.
class _Pill extends StatelessWidget {
  const _Pill({
    required this.label,
    required this.bg,
    required this.fg,
    this.mono = false,
  });

  final String label;
  final Color bg;
  final Color fg;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: mono
            ? AppTypography.mono(size: 10, weight: FontWeight.w700)
                .copyWith(color: fg)
            : TextStyle(fontSize: 11, color: fg),
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.image});
  final String? image;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        width: 52,
        height: 52,
        child: (image == null || image!.isEmpty)
            ? Container(
                color: AppColors.cream200,
                child: const Icon(Icons.ramen_dining_rounded,
                    color: AppColors.charcoal300, size: 24),
              )
            : CachedNetworkImage(
                imageUrl: image!,
                fit: BoxFit.cover,
                placeholder: (_, __) => Container(color: AppColors.cream200),
                errorWidget: (_, __, ___) => Container(
                  color: AppColors.cream200,
                  child: const Icon(Icons.ramen_dining_rounded,
                      color: AppColors.charcoal300, size: 24),
                ),
              ),
      ),
    );
  }
}

class _DishMenu extends StatelessWidget {
  const _DishMenu({
    required this.dish,
    required this.onEdit,
    required this.onToggleArchived,
  });

  final DailyDish dish;
  final VoidCallback onEdit;
  final VoidCallback onToggleArchived;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_vert_rounded, color: AppColors.charcoal400),
      onSelected: (v) {
        if (v == 'edit') onEdit();
        if (v == 'archive') onToggleArchived();
      },
      itemBuilder: (_) => [
        const PopupMenuItem(
          value: 'edit',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.edit_outlined, size: 20),
            title: Text('Edit'),
          ),
        ),
        PopupMenuItem(
          value: 'archive',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              dish.isActive ? Icons.archive_outlined : Icons.unarchive_outlined,
              size: 20,
            ),
            title: Text(dish.isActive ? 'Archive' : 'Restore'),
          ),
        ),
      ],
    );
  }
}

// ==================== Add / edit sheet ====================

class _DishEditorSheet extends ConsumerStatefulWidget {
  const _DishEditorSheet({required this.dish, required this.inheritCategoryId});
  final DailyDish? dish;
  final String? inheritCategoryId;

  @override
  ConsumerState<_DishEditorSheet> createState() => _DishEditorSheetState();
}

class _DishEditorSheetState extends ConsumerState<_DishEditorSheet> {
  late final TextEditingController _name =
      TextEditingController(text: widget.dish?.name ?? '');
  late final TextEditingController _desc =
      TextEditingController(text: widget.dish?.description ?? '');
  late final TextEditingController _price =
      TextEditingController(text: _fmtPrice(widget.dish?.sellingPrice));
  late String? _imageUrl = widget.dish?.image;
  bool _saving = false;
  String? _error;

  static String _fmtPrice(double? p) {
    if (p == null || p == 0) return '';
    return p % 1 == 0 ? p.toInt().toString() : p.toString();
  }

  @override
  void dispose() {
    _name.dispose();
    _desc.dispose();
    _price.dispose();
    super.dispose();
  }

  /// Dish photo — chosen from the media library, same as the Products editor
  /// (new files are uploaded under Media, not inline here).
  Future<void> _pickImage() async {
    final url = await pickMediaUrl(context);
    if (url != null && mounted) setState(() => _imageUrl = url);
  }

  Future<void> _save() async {
    if (_saving) return;
    final name = _name.text.trim();
    final price = double.tryParse(_price.text.trim());
    if (name.isEmpty) {
      setState(() => _error = 'Give the dish a name.');
      return;
    }
    if (price == null || price < 0) {
      setState(() => _error = 'Enter a valid price.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final repo = ref.read(preOrdersRepositoryProvider);
    try {
      if (widget.dish == null) {
        await repo.createDish(
          name: name,
          description: _desc.text,
          sellingPrice: price,
          categoryId: widget.inheritCategoryId,
          image: _imageUrl,
        );
      } else {
        await repo.updateDish(widget.dish!.id, {
          'name': name,
          'description': _desc.text.trim(),
          'sellingPrice': price,
          // null clears the photo (the server's update schema is nullable).
          'image': (_imageUrl != null && _imageUrl!.isNotEmpty) ? _imageUrl : null,
        });
      }
      if (!mounted) return;
      Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.dish != null;
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 18,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    isEdit ? 'Edit dish' : 'Add dish',
                    style: AppTypography.display(size: 20),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
            const SizedBox(height: 8),
            // Dish photo — chosen from the media library (no inline upload).
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    width: 56,
                    height: 56,
                    color: AppColors.cream100,
                    child: (_imageUrl != null && _imageUrl!.isNotEmpty)
                        ? CachedNetworkImage(
                            imageUrl: _imageUrl!,
                            fit: BoxFit.cover,
                            errorWidget: (_, __, ___) => const Icon(
                                Icons.broken_image_rounded,
                                color: AppColors.cream700),
                          )
                        : const Icon(Icons.ramen_dining_outlined,
                            color: AppColors.cream700),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    (_imageUrl != null && _imageUrl!.isNotEmpty)
                        ? 'Photo selected'
                        : 'No photo',
                    style: const TextStyle(color: AppColors.charcoal500),
                  ),
                ),
                TextButton(
                  onPressed: _pickImage,
                  child: Text((_imageUrl != null && _imageUrl!.isNotEmpty)
                      ? 'Change'
                      : 'Choose from media'),
                ),
                if (_imageUrl != null && _imageUrl!.isNotEmpty)
                  IconButton(
                    tooltip: 'Remove photo',
                    onPressed: () => setState(() => _imageUrl = null),
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Dish name',
                hintText: 'e.g. Fufu and Light Soup',
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _desc,
              textCapitalization: TextCapitalization.sentences,
              maxLines: 2,
              minLines: 1,
              decoration: const InputDecoration(
                labelText: 'Description (optional)',
                hintText: 'e.g. Goat or chicken, with salmon or dry fish',
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _price,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              ],
              decoration: const InputDecoration(
                labelText: 'Price',
                prefixText: '₵ ',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
            ],
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        height: 18,
                        width: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.2, color: Colors.white),
                      )
                    : const Icon(Icons.save_rounded, size: 18),
                label: Text(_saving ? 'Saving…' : (isEdit ? 'Save changes' : 'Add dish')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
