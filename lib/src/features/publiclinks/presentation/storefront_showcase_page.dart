import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../media/presentation/media_picker.dart';
import '../../storefront/application/storefront_menu_tree.dart';
import '../../storefront/data/storefront_models.dart';
import '../../storefront/presentation/showcase_view.dart' show ShowcaseBanner;
import '../../storefront/presentation/storefront_theme.dart';
import '../../storefront/presentation/storefront_widgets.dart';
import '../data/storefront_design_repository.dart';
import 'storefront_preview.dart';
import 'storefront_product_picker.dart';
import 'storefront_save_bar.dart';

/// Marketing › Storefront showcase: the banner, headline and featured products
/// the Showcase design opens with. Edited here, not on the product form —
/// it is a merchandising decision, not a property of a product.
class StorefrontShowcasePage extends ConsumerWidget {
  const StorefrontShowcasePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final design = ref.watch(storefrontDesignProvider);
    final menu = ref.watch(sellableMenuProvider);
    final branding = ref.watch(sellableBrandingProvider);
    if (design.hasValue && menu.hasValue && branding.hasValue) {
      return _Editor(
        key: ValueKey(design.value),
        design: design.value!,
        menu: menu.value!,
        branding: branding.value!,
      );
    }
    final error = design.error ?? menu.error ?? branding.error;
    return Scaffold(
      appBar: AppBar(title: const Text('Storefront showcase')),
      body: Center(
        child: error == null
            ? const CircularProgressIndicator(strokeWidth: 2.4)
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    error is ApiException
                        ? error.message
                        : "Couldn't load your storefront.",
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () {
                      ref.invalidate(storefrontDesignProvider);
                      ref.invalidate(sellableMenuProvider);
                      ref.invalidate(sellableBrandingProvider);
                    },
                    child: const Text('Try again'),
                  ),
                ],
              ),
      ),
    );
  }
}

class _Editor extends ConsumerStatefulWidget {
  const _Editor({
    super.key,
    required this.design,
    required this.menu,
    required this.branding,
  });

  final StorefrontDesign design;
  final MenuResponse menu;
  final StoreBranding branding;

  @override
  ConsumerState<_Editor> createState() => _EditorState();
}

class _EditorState extends ConsumerState<_Editor> {
  late String? _banner = widget.design.bannerUrl;
  late final _headline = TextEditingController(
    text: widget.design.headline ?? '',
  );
  late final _subline = TextEditingController(
    text: widget.design.subline ?? '',
  );
  late final Map<String, MenuProduct> _byId = {
    for (final p in regularMenuProducts(widget.menu)) p.id: p,
  };
  // Featured ids that are still on sale; a dead one silently drops out here
  // exactly as it does on the store.
  late List<String> _featured = widget.design.featuredIds
      .where(_byId.containsKey)
      .toList();
  bool _saving = false;
  bool _switching = false;

  @override
  void initState() {
    super.initState();
    _headline.addListener(_touch);
    _subline.addListener(_touch);
  }

  void _touch() => setState(() {});

  @override
  void dispose() {
    _headline.dispose();
    _subline.dispose();
    super.dispose();
  }

  String? _clean(String v) => v.trim().isEmpty ? null : v.trim();

  bool get _dirty =>
      _banner != widget.design.bannerUrl ||
      _clean(_headline.text) != widget.design.headline ||
      _clean(_subline.text) != widget.design.subline ||
      _featured.join(',') !=
          widget.design.featuredIds.where(_byId.containsKey).join(',');

  StoreShowcase get _draftShowcase => StoreShowcase(
    bannerUrl: _banner,
    headline: _clean(_headline.text),
    subline: _clean(_subline.text),
  );

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await ref.read(storefrontDesignRepositoryProvider).update({
        'showcase': {
          'bannerUrl': _banner,
          'headline': _clean(_headline.text),
          'subline': _clean(_subline.text),
          'featuredIds': _featured,
        },
      });
      ref.invalidate(storefrontDesignProvider);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Showcase saved.')));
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

  Future<void> _switchToShowcase() async {
    setState(() => _switching = true);
    try {
      await ref.read(storefrontDesignRepositoryProvider).update({
        'layout': StorefrontLayout.showcase.wire,
      });
      ref.invalidate(storefrontDesignProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Your store now uses Showcase.')),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  Future<void> _pickFeatured() async {
    final ids = await pickStorefrontProducts(
      context,
      products: _byId.values.toList(),
      selected: _featured,
      title: 'Featured products',
      symbol: widget.branding.currencySymbol,
      max: StorefrontDesignLimits.featured,
    );
    if (ids != null) setState(() => _featured = ids);
  }

  @override
  Widget build(BuildContext context) {
    final onShowcase = widget.design.layout == StorefrontLayout.showcase;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Storefront showcase'),
        actions: [
          TextButton.icon(
            onPressed: () => showStorefrontPreview(
              context,
              draft: StorefrontPreviewDraft(
                layout: StorefrontLayout.showcase,
                showcase: _draftShowcase,
                featuredIds: _featured,
              ),
            ),
            icon: const Icon(Icons.visibility_outlined, size: 18),
            label: const Text('Preview store'),
          ),
          const SizedBox(width: 6),
        ],
      ),
      bottomNavigationBar: StorefrontSaveBar(
        dirty: _dirty,
        saving: _saving,
        onSave: _save,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
            children: [
              if (!onShowcase) _notOnShowcase(),
              _bannerCard(),
              const SizedBox(height: 12),
              _featuredCard(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _notOnShowcase() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      decoration: BoxDecoration(
        color: AppColors.brand50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.brand100),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Your store uses the ${widget.design.layout.label} design. The banner and featured row show on the Showcase design.',
            style: const TextStyle(
              fontSize: 13,
              height: 1.4,
              color: AppColors.brand800,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            children: [
              TextButton(
                onPressed: _switching ? null : _switchToShowcase,
                child: const Text('Switch to Showcase'),
              ),
              TextButton(
                onPressed: () => context.push('/public-links'),
                child: const Text('Online store settings'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _bannerCard() {
    final has = _banner != null && _banner!.isNotEmpty;
    final headline = _clean(_headline.text) ?? widget.branding.name;
    final subline = _clean(_subline.text);
    return AppCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Banner', style: AppTypography.display(size: 17)),
          const SizedBox(height: 10),
          // A live mock of the banner: what customers will see, as typed.
          Semantics(
            button: true,
            label: has ? 'Change banner photo' : 'Add banner photo',
            child: GestureDetector(
              onTap: () async {
                final url = await pickMediaUrl(context);
                if (url != null) setState(() => _banner = url);
              },
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ShowcaseBanner(
                        imageUrl: _banner,
                        brand: BrandPalette.fromHex(
                          widget.branding.primaryColor,
                        ),
                      ),
                      Positioned(
                        left: 14,
                        right: 14,
                        bottom: 12,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              headline,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Sf.display(
                                24,
                                color: Colors.white,
                                height: 1.05,
                              ),
                            ),
                            if (subline != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  subline,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Sf.body(
                                    12.5,
                                    weight: FontWeight.w400,
                                    color: Colors.white.withValues(alpha: .9),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Positioned(
                        top: 10,
                        left: 10,
                        child: _Pill(
                          icon: Icons.photo_camera_outlined,
                          label: has ? 'Change photo' : 'Add photo',
                        ),
                      ),
                      if (has)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: IconButton(
                            tooltip: 'Remove photo',
                            style: IconButton.styleFrom(
                              backgroundColor: Colors.black38,
                            ),
                            onPressed: () => setState(() => _banner = null),
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              color: Colors.white,
                              size: 19,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (!has)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'With no photo, the banner is drawn in your store colour.',
                style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
            ),
          const SizedBox(height: 14),
          TextField(
            controller: _headline,
            maxLength: StorefrontDesignLimits.headline,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Headline',
              helperText: 'Leave empty to show your store name.',
            ),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _subline,
            maxLength: StorefrontDesignLimits.subline,
            maxLines: 2,
            minLines: 1,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Line under the headline (optional)',
            ),
          ),
        ],
      ),
    );
  }

  Widget _featuredCard() {
    return AppCard(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Featured products',
                  style: AppTypography.display(size: 17),
                ),
              ),
              Text(
                '${_featured.length} / ${StorefrontDesignLimits.featured}',
                style: const TextStyle(color: AppColors.charcoal500),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'Shown in a row customers swipe through, in this order. Drag to reorder. With none picked, '
            'the row shows products that have a photo.',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: AppColors.charcoal500,
            ),
          ),
          const SizedBox(height: 6),
          if (_featured.isNotEmpty)
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: _featured.length,
              onReorder: (from, to) => setState(() {
                final id = _featured.removeAt(from);
                _featured.insert(to > from ? to - 1 : to, id);
              }),
              itemBuilder: (_, i) {
                final p = _byId[_featured[i]]!;
                // A Material of its own inside the decorated card.
                return Material(
                  key: ValueKey(p.id),
                  type: MaterialType.transparency,
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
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
                        const SizedBox(width: 4),
                        SizedBox(
                          width: 42,
                          height: 42,
                          child: SfProductImage(
                            url: p.image,
                            seed: p.name,
                            height: 42,
                            borderRadius: 10,
                          ),
                        ),
                      ],
                    ),
                    title: Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      Formatters.money(
                        p.sellingPrice,
                        symbol: widget.branding.currencySymbol,
                      ),
                    ),
                    trailing: IconButton(
                      tooltip: 'Remove from featured',
                      onPressed: () => setState(() => _featured.removeAt(i)),
                      icon: const Icon(
                        Icons.close_rounded,
                        size: 19,
                        color: AppColors.charcoal400,
                      ),
                    ),
                  ),
                );
              },
            ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _byId.isEmpty ? null : _pickFeatured,
            icon: const Icon(Icons.checklist_rounded, size: 18),
            label: Text(
              _featured.isEmpty
                  ? 'Pick featured products'
                  : 'Change featured products',
            ),
          ),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: .38),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: Colors.white24),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: Colors.white),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
