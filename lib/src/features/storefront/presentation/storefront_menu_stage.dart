import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../application/storefront_providers.dart';
import '../data/storefront_models.dart';
import 'list_menu_view.dart';
import 'menu_sections_view.dart';
import 'menu_view.dart';
import 'showcase_view.dart';
import 'storefront_theme.dart';

/// The menu screen in whichever design the shop picked. The one place a layout
/// is chosen — the live storefront and the admin preview both mount this, so
/// what the owner previews is exactly what customers get.
///
/// Unknown / missing layout → Classic ([MenuView], unchanged), and a branding
/// load that FAILED also falls back to Classic rather than blocking the menu.
class StorefrontMenuStage extends ConsumerWidget {
  const StorefrontMenuStage({
    super.key,
    required this.slug,
    required this.onViewCart,
    this.onBack,
  });

  final String slug;
  final VoidCallback onViewCart;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final branding = ref.watch(storeBrandingProvider(slug));
    // Still loading: a quiet cream page, never a flash of the wrong layout.
    if (branding.isLoading && !branding.hasValue) {
      return const ColoredBox(color: Sf.cream50, child: SizedBox.expand());
    }
    final layout = branding.valueOrNull?.layout ?? StorefrontLayout.classic;
    return switch (layout) {
      StorefrontLayout.menu => MenuSectionsView(
        slug: slug,
        onViewCart: onViewCart,
        onBack: onBack,
      ),
      StorefrontLayout.showcase => ShowcaseView(
        slug: slug,
        onViewCart: onViewCart,
        onBack: onBack,
      ),
      StorefrontLayout.list => ListMenuView(
        slug: slug,
        onViewCart: onViewCart,
        onBack: onBack,
      ),
      StorefrontLayout.classic => MenuView(
        slug: slug,
        onViewCart: onViewCart,
        onBack: onBack,
      ),
    };
  }
}
