import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../roles/data/roles_repository.dart';
import '../../settings/data/settings_repository.dart';
import '../../settings/presentation/settings_fields.dart'
    show kStorefrontColorPresets;
import '../../storefront/data/storefront_models.dart';
import '../../storefront/presentation/storefront_theme.dart';
import '../data/storefront_design_repository.dart';
import 'storefront_preview.dart';

/// "Storefront design" on the Online store page: take orders online or not,
/// which of the three designs customers get, its colour, and — for Menu
/// sections — where the menus come from. One Save for all of it; Preview shows
/// the real store with the unsaved choices first.
class StorefrontDesignCard extends ConsumerWidget {
  const StorefrontDesignCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final design = ref.watch(storefrontDesignProvider);
    final settings = ref.watch(storeSettingsProvider);
    if (design.hasValue && settings.hasValue) {
      return _DesignEditor(
        // Re-seed the form when the saved design changes (e.g. "Use this
        // design" from a preview).
        key: ValueKey(design.value),
        design: design.value!,
        color: settings.value!.primaryColor,
      );
    }
    if (design.hasError || settings.hasError) {
      return AppCard(
        child: Row(
          children: [
            const Icon(Icons.error_outline_rounded, color: AppColors.danger),
            const SizedBox(width: 12),
            const Expanded(
              child: Text("Couldn't load your storefront design."),
            ),
            TextButton(
              onPressed: () {
                ref.invalidate(storefrontDesignProvider);
                ref.invalidate(storeSettingsProvider);
              },
              child: const Text('Retry'),
            ),
          ],
        ),
      );
    }
    return const AppCard(
      child: SizedBox(
        height: 220,
        child: Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
      ),
    );
  }
}

class _DesignEditor extends ConsumerStatefulWidget {
  const _DesignEditor({super.key, required this.design, required this.color});

  final StorefrontDesign design;
  final String? color;

  @override
  ConsumerState<_DesignEditor> createState() => _DesignEditorState();
}

class _DesignEditorState extends ConsumerState<_DesignEditor> {
  late StorefrontLayout _layout = widget.design.layout;
  late bool _takeOrders = widget.design.takeOrders;
  late StoreMenuSource _source = widget.design.menuSource;
  late StorefrontItemStyle _itemStyle = widget.design.itemStyle;
  late StorefrontCategoryStyle _categoryStyle = widget.design.categoryStyle;
  late String? _color = _norm(widget.color);
  bool _saving = false;

  static String? _norm(String? hex) {
    final h = hex?.trim().toUpperCase();
    return h != null && RegExp(r'^#[0-9A-F]{6}$').hasMatch(h) ? h : null;
  }

  bool get _designDirty =>
      _layout != widget.design.layout ||
      _takeOrders != widget.design.takeOrders ||
      _source != widget.design.menuSource ||
      _itemStyle != widget.design.itemStyle ||
      _categoryStyle != widget.design.categoryStyle;
  bool get _colorDirty => _color != _norm(widget.color);
  bool get _dirty => _designDirty || _colorDirty;

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      if (_designDirty) {
        await ref.read(storefrontDesignRepositoryProvider).update({
          'layout': _layout.wire,
          'takeOrders': _takeOrders,
          'menuSource': _source.wire,
          'itemStyle': _itemStyle.wire,
          'categoryStyle': _categoryStyle.wire,
        });
      }
      if (_colorDirty) {
        await ref.read(settingsRepositoryProvider).update({
          'primaryColor': _color,
        });
        ref.invalidate(storeSettingsProvider);
      }
      ref.invalidate(storefrontDesignProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Storefront design saved.')),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _preview(StorefrontLayout layout) => showStorefrontPreview(
    context,
    draft: StorefrontPreviewDraft(
      layout: layout,
      takeOrders: _takeOrders,
      menuSource: _source,
      itemStyle: _itemStyle,
      categoryStyle: _categoryStyle,
      primaryColor: _color ?? '#2F8F4E',
    ),
  );

  @override
  Widget build(BuildContext context) {
    final canEdit =
        ref.watch(permissionsProvider).can('settings.edit') && !_saving;
    final palette = BrandPalette.fromHex(_color);

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.brand50,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.palette_outlined,
                  color: AppColors.brand600,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Storefront design',
                      style: AppTypography.display(size: 18),
                    ),
                    const Text(
                      'How your menu looks to customers. Cart and checkout work the same in every design.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppColors.charcoal500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // ListTiles need a Material of their own inside a decorated card.
          Material(
            type: MaterialType.transparency,
            child: SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Take orders online',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                _takeOrders
                    ? 'Customers add to a cart and check out.'
                    : 'Menu only. Customers browse and call you to order.',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.charcoal500,
                ),
              ),
              value: _takeOrders,
              activeThumbColor: AppColors.brand500,
              onChanged: canEdit
                  ? (v) => setState(() => _takeOrders = v)
                  : null,
            ),
          ),
          const SizedBox(height: 4),
          _ColorRow(
            value: _color,
            enabled: canEdit,
            onChanged: (v) => setState(() => _color = v),
          ),
          const SizedBox(height: 6),
          for (final l in StorefrontLayout.values)
            _LayoutOption(
              layout: l,
              selected: _layout == l,
              palette: palette,
              enabled: canEdit,
              onTap: () => setState(() => _layout = l),
              onPreview: () => _preview(l),
            ),
          // Menu sections and List read the same menu tree, so both choose
          // where it comes from.
          if (_layout == StorefrontLayout.menu ||
              _layout == StorefrontLayout.list) ...[
            const SizedBox(height: 14),
            const Divider(height: 1, color: AppColors.cream200),
            const SizedBox(height: 12),
            const Text(
              'Where the menu comes from',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<StoreMenuSource>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: StoreMenuSource.pos,
                    label: Text('Same as POS'),
                  ),
                  ButtonSegment(
                    value: StoreMenuSource.custom,
                    label: Text('Custom menu'),
                  ),
                ],
                selected: {_source},
                onSelectionChanged: canEdit
                    ? (s) => setState(() => _source = s.first)
                    : null,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _source == StoreMenuSource.pos
                  ? 'Uses your POS main menus and categories. Changes on the till show here automatically.'
                  : 'Your own main menus, sub-menus and items, in your order. Prices and photos still come from your products.',
              style: const TextStyle(
                fontSize: 12.5,
                color: AppColors.charcoal500,
              ),
            ),
            if (_source == StoreMenuSource.custom) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () => context.push('/public-links/menu'),
                icon: const Icon(Icons.edit_note_rounded, size: 18),
                label: const Text('Edit custom menu'),
              ),
            ],
          ],
          if (_layout == StorefrontLayout.list) ...[
            const SizedBox(height: 12),
            _HintRow(
              icon: Icons.local_fire_department_outlined,
              text:
                  'Products you feature in Marketing › Storefront showcase get a "Popular" badge.',
              onOpen: () => context.push('/marketing/showcase'),
            ),
          ],
          if (_layout == StorefrontLayout.menu) ...[
            const SizedBox(height: 16),
            const Text(
              'Show categories as',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<StorefrontCategoryStyle>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: StorefrontCategoryStyle.chips,
                    icon: Icon(Icons.more_horiz_rounded, size: 18),
                    label: Text('Chips'),
                  ),
                  ButtonSegment(
                    value: StorefrontCategoryStyle.cards,
                    icon: Icon(Icons.dashboard_outlined, size: 18),
                    label: Text('Cards'),
                  ),
                ],
                selected: {_categoryStyle},
                onSelectionChanged: canEdit
                    ? (s) => setState(() => _categoryStyle = s.first)
                    : null,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _categoryStyle == StorefrontCategoryStyle.chips
                  ? 'Inside a menu, a row of category chips over all its items.'
                  : 'Inside a menu, a card per category first. Customers tap one to see its items.',
              style: const TextStyle(
                fontSize: 12.5,
                color: AppColors.charcoal500,
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Show items as',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<StorefrontItemStyle>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: StorefrontItemStyle.tiles,
                    icon: Icon(Icons.view_agenda_outlined, size: 18),
                    label: Text('Tiles'),
                  ),
                  ButtonSegment(
                    value: StorefrontItemStyle.cards,
                    icon: Icon(Icons.grid_view_rounded, size: 18),
                    label: Text('Cards'),
                  ),
                ],
                selected: {_itemStyle},
                onSelectionChanged: canEdit
                    ? (s) => setState(() => _itemStyle = s.first)
                    : null,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _itemStyle == StorefrontItemStyle.tiles
                  ? 'A row per item: photo, name, description and price.'
                  : 'A grid of cards with a big photo on top: 2 across on phones, up to 4 on wide screens.',
              style: const TextStyle(
                fontSize: 12.5,
                color: AppColors.charcoal500,
              ),
            ),
          ],
          if (_layout == StorefrontLayout.showcase) ...[
            const SizedBox(height: 12),
            _HintRow(
              icon: Icons.photo_outlined,
              text:
                  'Set the banner and featured products in Marketing › Storefront showcase.',
              onOpen: () => context.push('/marketing/showcase'),
            ),
          ],
          const SizedBox(height: 14),
          if (!ref.watch(permissionsProvider).can('settings.edit'))
            const Text(
              'Only people who can edit settings can change the storefront design.',
              style: TextStyle(fontSize: 12, color: AppColors.charcoal400),
            )
          else
            SizedBox(
              width: double.infinity,
              height: 48,
              child: FilledButton.icon(
                onPressed: _dirty && !_saving ? _save : null,
                icon: _saving
                    ? const SizedBox(
                        height: 18,
                        width: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.save_rounded, size: 18),
                label: Text(
                  _saving
                      ? 'Saving…'
                      : _dirty
                      ? 'Save changes'
                      : 'Saved',
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The shop's brand colour, right where the design is chosen: every design is
/// painted from it. Same presets as Settings › Store information.
class _ColorRow extends StatelessWidget {
  const _ColorRow({
    required this.value,
    required this.enabled,
    required this.onChanged,
  });

  final String? value;
  final bool enabled;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final presets = kStorefrontColorPresets;
    final custom = value != null && !presets.contains(value);
    Widget swatch(String? hex) {
      final selected = hex == value || (hex == presets.first && value == null);
      final color = Color(
        int.parse('FF${(hex ?? presets.first).substring(1)}', radix: 16),
      );
      return Semantics(
        button: true,
        selected: selected,
        label: hex == null || hex == presets.first
            ? 'Default colour'
            : 'Colour $hex',
        child: GestureDetector(
          onTap: enabled
              ? () => onChanged(hex == presets.first ? null : hex)
              : null,
          child: Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
              boxShadow: [
                BoxShadow(
                  color: selected ? AppColors.charcoal900 : Colors.black12,
                  spreadRadius: selected ? 2 : 1,
                ),
              ],
            ),
            child: selected
                ? const Icon(Icons.check_rounded, color: Colors.white, size: 16)
                : null,
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Colour', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final hex in presets) swatch(hex),
            if (custom) swatch(value),
          ],
        ),
        const SizedBox(height: 6),
        const Text(
          'Any other colour can be typed in Settings › Store information.',
          style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
        ),
      ],
    );
  }
}

/// A quiet pointer to where a layout's extra content is edited.
class _HintRow extends StatelessWidget {
  const _HintRow({
    required this.icon,
    required this.text,
    required this.onOpen,
  });

  final IconData icon;
  final String text;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
    decoration: BoxDecoration(
      color: AppColors.cream100,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Row(
      children: [
        Icon(icon, size: 18, color: AppColors.charcoal500),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              fontSize: 12.5,
              color: AppColors.charcoal700,
            ),
          ),
        ),
        TextButton(onPressed: onOpen, child: const Text('Open')),
      ],
    ),
  );
}

class _LayoutOption extends StatelessWidget {
  const _LayoutOption({
    required this.layout,
    required this.selected,
    required this.palette,
    required this.enabled,
    required this.onTap,
    required this.onPreview,
  });

  final StorefrontLayout layout;
  final bool selected;
  final BrandPalette palette;
  final bool enabled;
  final VoidCallback onTap;
  final VoidCallback onPreview;

  String get _description => switch (layout) {
    StorefrontLayout.classic => 'Photo grid with search and category chips.',
    StorefrontLayout.menu =>
      'Main menus first, then sub-menus and items, like your till.',
    StorefrontLayout.showcase =>
      'A big banner, a featured row customers swipe, then large photos.',
    StorefrontLayout.list =>
      'The whole menu on one page: category tabs on top, a row per item with its photo on the right.',
  };

  String get _goodFor => switch (layout) {
    StorefrontLayout.classic => 'Good for most shops.',
    StorefrontLayout.menu => 'Good for restaurants and big menus.',
    StorefrontLayout.showcase => 'Good for shops with great photos.',
    StorefrontLayout.list =>
      'Good for delivery menus with descriptions and extras.',
  };

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Semantics(
        selected: selected,
        inMutuallyExclusiveGroup: true,
        child: Material(
          color: selected
              ? AppColors.brand50.withValues(alpha: .5)
              : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: selected ? AppColors.brand500 : AppColors.cream300,
              width: selected ? 1.6 : 1,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: enabled ? onTap : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
              child: Row(
                children: [
                  _LayoutThumb(layout: layout, palette: palette),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                layout.label,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14.5,
                                ),
                              ),
                            ),
                            if (layout == StorefrontLayout.classic) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.sage50,
                                  borderRadius: BorderRadius.circular(99),
                                ),
                                child: const Text(
                                  'Default',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.sage700,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$_description $_goodFor',
                          style: const TextStyle(
                            fontSize: 12,
                            height: 1.35,
                            color: AppColors.charcoal500,
                          ),
                        ),
                        const SizedBox(height: 4),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            minimumSize: const Size(0, 32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: onPreview,
                          icon: const Icon(Icons.visibility_outlined, size: 17),
                          label: const Text('Preview'),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 150),
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: selected
                              ? AppColors.brand500
                              : AppColors.charcoal300,
                          width: selected ? 6 : 2,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A drawn, ~60×86 miniature of each design — blocks, not screenshots, so it
/// takes the shop's colour and never goes stale.
class _LayoutThumb extends StatelessWidget {
  const _LayoutThumb({required this.layout, required this.palette});

  final StorefrontLayout layout;
  final BrandPalette palette;

  @override
  Widget build(BuildContext context) {
    Widget block({
      double? h,
      double? w,
      Color color = Colors.white,
      double r = 4,
      Widget? child,
    }) => Container(
      height: h,
      width: w,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(r),
        border: color == Colors.white ? Border.all(color: Sf.cream200) : null,
      ),
      child: child,
    );

    final body = switch (layout) {
      StorefrontLayout.classic => Column(
        children: [
          Container(height: 22, color: palette.brand500),
          Padding(
            padding: const EdgeInsets.all(5),
            child: GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 4,
              crossAxisSpacing: 4,
              childAspectRatio: 1,
              children: List.generate(4, (_) => block()),
            ),
          ),
        ],
      ),
      StorefrontLayout.menu => Padding(
        padding: const EdgeInsets.all(5),
        child: Column(
          children: [
            block(h: 10, r: 3),
            const SizedBox(height: 5),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 4,
              crossAxisSpacing: 4,
              childAspectRatio: .95,
              children: [
                for (final c in const [
                  Color(0xFFB07A1E),
                  Color(0xFFA8475A),
                  Color(0xFF3F6F7E),
                  Color(0xFF683FA1),
                ])
                  block(
                    color: Color.alphaBlend(
                      c.withValues(alpha: .16),
                      Colors.white,
                    ),
                    child: Align(
                      alignment: Alignment.bottomRight,
                      child: Text(
                        'A',
                        style: TextStyle(
                          fontSize: 15,
                          height: 1,
                          fontWeight: FontWeight.w800,
                          color: c.withValues(alpha: .4),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
      StorefrontLayout.showcase => Column(
        children: [
          SizedBox(
            height: 34,
            child: Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                Container(color: const Color(0xFF3A2E24)),
                Positioned(
                  right: -8,
                  top: -10,
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: palette.brand500,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(5),
            child: Row(
              children: [
                Expanded(
                  child: block(h: 40, color: const Color(0xFFC9B79E), r: 5),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: block(h: 40, color: const Color(0xFFB49C7E), r: 5),
                ),
              ],
            ),
          ),
        ],
      ),
      StorefrontLayout.list => Padding(
        padding: const EdgeInsets.fromLTRB(5, 4, 5, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // The tab strip, first tab underlined.
            Row(
              children: [
                Container(width: 14, height: 3, color: palette.brand500),
                const SizedBox(width: 4),
                Container(width: 12, height: 3, color: Sf.cream300),
                const SizedBox(width: 4),
                Container(width: 12, height: 3, color: Sf.cream300),
              ],
            ),
            const SizedBox(height: 5),
            for (var i = 0; i < 3; i++) ...[
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(height: 4, width: 24, color: Sf.ink400),
                        const SizedBox(height: 3),
                        Container(height: 3, width: 30, color: Sf.cream300),
                        const SizedBox(height: 3),
                        Container(height: 3, width: 14, color: Sf.cream300),
                      ],
                    ),
                  ),
                  block(
                    h: 18,
                    w: 18,
                    r: 4,
                    color: const [
                      Color(0xFFC9B79E),
                      Color(0xFFB49C7E),
                      Color(0xFFD6C3A5),
                    ][i],
                  ),
                ],
              ),
              const SizedBox(height: 5),
            ],
          ],
        ),
      ),
    };

    return ExcludeSemantics(
      child: Container(
        width: 60,
        height: 86,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Sf.cream50,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: Sf.cream200),
        ),
        child: body,
      ),
    );
  }
}
