import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../auth/application/auth_controller.dart';
import '../../storefront/application/storefront_cart_controller.dart';
import '../../storefront/application/storefront_providers.dart';
import '../../storefront/data/storefront_models.dart';
import '../../storefront/presentation/storefront_menu_stage.dart';
import '../../storefront/presentation/storefront_theme.dart';
import '../data/storefront_design_repository.dart';

/// Unsaved storefront choices to preview. Every field is optional: null means
/// "what is saved".
class StorefrontPreviewDraft {
  const StorefrontPreviewDraft({
    this.layout,
    this.takeOrders,
    this.menuSource,
    this.itemStyle,
    this.categoryStyle,
    this.customMenu,
    this.showcase,
    this.featuredIds,
    this.primaryColor,
  });

  final StorefrontLayout? layout;
  final bool? takeOrders;
  final StoreMenuSource? menuSource;
  final StorefrontItemStyle? itemStyle;
  final StorefrontCategoryStyle? categoryStyle;
  final List<CustomMainMenu>? customMenu;
  final StoreShowcase? showcase;
  final List<String>? featuredIds;

  /// `#RRGGBB`; null keeps the saved colour.
  final String? primaryColor;
}

/// Full-screen preview of the REAL storefront menu (the same
/// [StorefrontMenuStage] customers get) with the shop's own products, logo and
/// colour, and the unsaved [draft] laid over what is saved. The cart works but
/// is isolated — it leaves nothing behind — and checkout is disabled.
Future<void> showStorefrontPreview(
  BuildContext context, {
  required StorefrontPreviewDraft draft,
}) {
  return Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => _PreviewPage(draft: draft),
    ),
  );
}

/// The resolved data a preview renders.
class _PreviewData {
  const _PreviewData({
    required this.branding,
    required this.menu,
    required this.saved,
  });
  final StoreBranding branding;
  final MenuResponse menu;
  final StorefrontDesign saved;
}

final _previewDataProvider = FutureProvider.autoDispose
    .family<_PreviewData, StorefrontPreviewDraft>((ref, draft) async {
      final results = await Future.wait([
        ref.watch(sellableBrandingProvider.future),
        ref.watch(sellableMenuProvider.future),
        ref.watch(storefrontDesignProvider.future),
      ]);
      final branding = results[0] as StoreBranding;
      final menu = results[1] as MenuResponse;
      final saved = results[2] as StorefrontDesign;

      final layout = draft.layout ?? saved.layout;
      final source = draft.menuSource ?? saved.menuSource;
      // The public /menu only carries the tree / featured list for the SAVED
      // layout, so fetch what the previewed layout needs when no draft supplies it.
      final List<CustomMainMenu> customMenu =
          draft.customMenu ??
          ((layout == StorefrontLayout.menu ||
                      layout == StorefrontLayout.list) &&
                  source == StoreMenuSource.custom
              ? await ref.watch(customMenuProvider.future)
              : const <CustomMainMenu>[]);
      final featured = draft.featuredIds ?? saved.featuredIds;

      return _PreviewData(
        saved: saved,
        branding:
            StoreBranding(
              name: branding.name,
              currencySymbol: branding.currencySymbol,
              phone: branding.phone,
              logo: branding.logo,
              primaryColor: draft.primaryColor ?? branding.primaryColor,
              storefrontBackgroundUrl: branding.storefrontBackgroundUrl,
              storefrontOrderTypes: branding.storefrontOrderTypes,
              address: branding.address,
            ).withDesign(
              layout: layout,
              takeOrders: draft.takeOrders ?? saved.takeOrders,
              menuSource: source,
              itemStyle: draft.itemStyle ?? saved.itemStyle,
              categoryStyle: draft.categoryStyle ?? saved.categoryStyle,
              showcase: draft.showcase ?? saved.showcase,
            ),
        menu: MenuResponse(
          categories: menu.categories,
          uncategorized: menu.uncategorized,
          featuredIds: featured,
          customMenu: customMenu,
        ),
      );
    });

class _PreviewPage extends ConsumerStatefulWidget {
  const _PreviewPage({required this.draft});
  final StorefrontPreviewDraft draft;

  @override
  ConsumerState<_PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends ConsumerState<_PreviewPage> {
  /// Most customers order on a phone, so the phone frame is the default.
  bool _phoneFrame = true;
  bool _applying = false;

  Future<void> _useDesign(StorefrontLayout layout) async {
    setState(() => _applying = true);
    try {
      await ref.read(storefrontDesignRepositoryProvider).update({
        'layout': layout.wire,
      });
      ref.invalidate(storefrontDesignProvider);
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Your store now uses ${layout.label}.')),
      );
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(_previewDataProvider(widget.draft));
    final wide = MediaQuery.sizeOf(context).width >= 700;
    final d = data.valueOrNull;
    final layout =
        d?.branding.layout ?? widget.draft.layout ?? StorefrontLayout.classic;
    final canSwitch = d != null && d.saved.layout != layout;

    return Scaffold(
      backgroundColor: const Color(0xFF221C17),
      body: SafeArea(
        child: Column(
          children: [
            _TopBar(
              layoutLabel: layout.label,
              wide: wide,
              phoneFrame: _phoneFrame,
              onFrame: (v) => setState(() => _phoneFrame = v),
              onClose: () => Navigator.of(context).pop(),
              useDesign: canSwitch && !_applying
                  ? () => _useDesign(layout)
                  : null,
              showUseDesign: canSwitch,
            ),
            Expanded(
              child: data.when(
                loading: () => const Center(
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: Colors.white70,
                  ),
                ),
                error: (e, _) => _PreviewError(
                  message: e is ApiException
                      ? e.message
                      : "Couldn't load your store.",
                  onRetry: () =>
                      ref.invalidate(_previewDataProvider(widget.draft)),
                ),
                data: (d) {
                  final store = _PreviewStore(
                    data: d,
                    slug: ref.watch(currentTenantSlugProvider),
                  );
                  if (!wide || !_phoneFrame) {
                    return ClipRRect(
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(18),
                      ),
                      child: store,
                    );
                  }
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                      child: AspectRatio(
                        aspectRatio: 410 / 864,
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0F0C0A),
                            borderRadius: BorderRadius.circular(46),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x66000000),
                                blurRadius: 40,
                                offset: Offset(0, 18),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(36),
                            child: store,
                          ),
                        ),
                      ),
                    ),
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

/// The storefront itself, in its own provider scope: branding and menu come
/// from the preview data, and the cart is a fresh one that dies with the page.
class _PreviewStore extends StatelessWidget {
  const _PreviewStore({required this.data, required this.slug});

  final _PreviewData data;
  final String slug;

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      overrides: [
        storeBrandingProvider.overrideWith((ref, _) async => data.branding),
        storeMenuProvider.overrideWith((ref, _) async => data.menu),
        storeCartProvider.overrideWith(StoreCartController.new),
      ],
      child: BrandScope(
        palette: BrandPalette.fromHex(data.branding.primaryColor),
        child: Builder(
          builder: (context) => MediaQuery.removePadding(
            context: context,
            removeTop: true,
            removeBottom: true,
            child: ScaffoldMessenger(
              child: Scaffold(
                backgroundColor: Sf.cream50,
                body: Builder(
                  builder: (context) => StorefrontMenuStage(
                    slug: slug.isEmpty ? 'preview' : slug,
                    onViewCart: () =>
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'This is a preview. Customers check out here.',
                            ),
                          ),
                        ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.layoutLabel,
    required this.wide,
    required this.phoneFrame,
    required this.onFrame,
    required this.onClose,
    required this.useDesign,
    required this.showUseDesign,
  });

  final String layoutLabel;
  final bool wide;
  final bool phoneFrame;
  final ValueChanged<bool> onFrame;
  final VoidCallback onClose;
  final VoidCallback? useDesign;
  final bool showUseDesign;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 12, 8),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Close preview',
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded, color: Colors.white),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: AppColors.brand500,
              borderRadius: BorderRadius.circular(6),
            ),
            child: const Text(
              'Preview',
              style: TextStyle(
                color: Colors.white,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              layoutLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (wide) ...[
            SegmentedButton<bool>(
              showSelectedIcon: false,
              style: SegmentedButton.styleFrom(
                foregroundColor: Colors.white70,
                selectedForegroundColor: Colors.black87,
                selectedBackgroundColor: Colors.white,
                side: const BorderSide(color: Colors.white24),
                visualDensity: VisualDensity.compact,
              ),
              segments: const [
                ButtonSegment(
                  value: true,
                  icon: Icon(Icons.smartphone_rounded, size: 18),
                  label: Text('Phone'),
                ),
                ButtonSegment(
                  value: false,
                  icon: Icon(Icons.desktop_windows_outlined, size: 18),
                  label: Text('Full width'),
                ),
              ],
              selected: {phoneFrame},
              onSelectionChanged: (s) => onFrame(s.first),
            ),
            const SizedBox(width: 10),
          ],
          if (showUseDesign)
            FilledButton(
              onPressed: useDesign,
              child: const Text('Use this design'),
            ),
        ],
      ),
    );
  }
}

class _PreviewError extends StatelessWidget {
  const _PreviewError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.cloud_off_rounded,
              color: Colors.white54,
              size: 40,
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: onRetry,
              style: OutlinedButton.styleFrom(foregroundColor: Colors.white),
              child: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}
