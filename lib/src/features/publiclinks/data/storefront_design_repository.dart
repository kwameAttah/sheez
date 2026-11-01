import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';
import '../../auth/application/auth_controller.dart';
import '../../storefront/data/storefront_models.dart';
import '../../storefront/data/storefront_repository.dart';

/// The shop's storefront design as the admin edits it
/// (`GET /api/storefront-design`): layout, take-orders switch, menu source and
/// the Showcase banner + featured products. Unknown values read as the
/// defaults, so an untouched store is Classic, takes orders, mirrors the POS.
class StorefrontDesign {
  const StorefrontDesign({
    this.layout = StorefrontLayout.classic,
    this.takeOrders = true,
    this.menuSource = StoreMenuSource.pos,
    this.itemStyle = StorefrontItemStyle.tiles,
    this.categoryStyle = StorefrontCategoryStyle.chips,
    this.bannerUrl,
    this.headline,
    this.subline,
    this.featuredIds = const [],
  });

  final StorefrontLayout layout;
  final bool takeOrders;
  final StoreMenuSource menuSource;
  final StorefrontItemStyle itemStyle;
  final StorefrontCategoryStyle categoryStyle;
  final String? bannerUrl;
  final String? headline;
  final String? subline;
  final List<String> featuredIds;

  StoreShowcase get showcase =>
      StoreShowcase(bannerUrl: bannerUrl, headline: headline, subline: subline);

  factory StorefrontDesign.fromJson(Map<String, dynamic> j) {
    final sc = j['showcase'] is Map<String, dynamic>
        ? j['showcase'] as Map<String, dynamic>
        : const <String, dynamic>{};
    return StorefrontDesign(
      layout: StorefrontLayout.fromWire(j['layout']),
      takeOrders: j['takeOrders'] != false,
      menuSource: StoreMenuSource.fromWire(j['menuSource']),
      itemStyle: StorefrontItemStyle.fromWire(j['itemStyle']),
      categoryStyle: StorefrontCategoryStyle.fromWire(j['categoryStyle']),
      bannerUrl: asStringOrNull(sc['bannerUrl']),
      headline: asStringOrNull(sc['headline']),
      subline: asStringOrNull(sc['subline']),
      featuredIds: asStringList(sc['featuredIds']),
    );
  }
}

/// Server caps, mirrored so the editors can say so before a save is refused.
class StorefrontDesignLimits {
  static const headline = 80;
  static const subline = 160;
  static const featured = 24;
  static const mains = 60;
  static const subs = 40;
  static const name = 60;
}

class StorefrontDesignRepository {
  StorefrontDesignRepository(this._api);
  final ApiClient _api;

  Future<StorefrontDesign> get() => _api.get(
    '/storefront-design',
    parse: (d) => StorefrontDesign.fromJson(d as Map<String, dynamic>),
  );

  /// Partial update — an omitted key is left alone on the server.
  Future<StorefrontDesign> update(Map<String, dynamic> patch) => _api.put(
    '/storefront-design',
    body: patch,
    parse: (d) => StorefrontDesign.fromJson(d as Map<String, dynamic>),
  );

  Future<List<CustomMainMenu>> getMenu() => _api.get(
    '/storefront-design/menu',
    parse: (d) => asMapList(
      (d as Map<String, dynamic>)['mains'],
    ).map(CustomMainMenu.fromJson).toList(),
  );

  Future<List<CustomMainMenu>> saveMenu(List<CustomMainMenu> mains) => _api.put(
    '/storefront-design/menu',
    body: {'mains': mains.map((m) => m.toJson()).toList()},
    parse: (d) => asMapList(
      (d as Map<String, dynamic>)['mains'],
    ).map(CustomMainMenu.fromJson).toList(),
  );

  /// Puts one product at the end of a main menu's own items ([subId] null) or
  /// of one of its sub-menus, without replacing the rest of the tree.
  Future<List<CustomMainMenu>> addMenuItem({
    required String productId,
    required String mainId,
    String? subId,
  }) => _api.post(
    '/storefront-design/menu/items',
    body: {'productId': productId, 'mainId': mainId, 'subId': subId},
    parse: (d) => asMapList(
      (d as Map<String, dynamic>)['mains'],
    ).map(CustomMainMenu.fromJson).toList(),
  );
}

final storefrontDesignRepositoryProvider = Provider<StorefrontDesignRepository>(
  (ref) => StorefrontDesignRepository(ref.watch(apiClientProvider)),
);

final storefrontDesignProvider = FutureProvider.autoDispose<StorefrontDesign>((
  ref,
) {
  ref.watch(currentTenantSlugProvider); // refetch when the acting store changes
  return ref.watch(storefrontDesignRepositoryProvider).get();
});

final customMenuProvider = FutureProvider.autoDispose<List<CustomMainMenu>>((
  ref,
) {
  ref.watch(currentTenantSlugProvider);
  return ref.watch(storefrontDesignRepositoryProvider).getMenu();
});

/// The store's own public menu — exactly the products a customer can buy
/// (active, online, not private), with photos and prices. The design editors
/// pick from this list, so they can never offer an item the store won't show.
final sellableMenuProvider = FutureProvider.autoDispose<MenuResponse>((ref) {
  final slug = ref.watch(currentTenantSlugProvider);
  return ref.watch(storefrontRepositoryProvider).menu(slug);
});

/// The store's public branding (name, logo, phone, colour), for previews.
final sellableBrandingProvider = FutureProvider.autoDispose<StoreBranding>((
  ref,
) {
  final slug = ref.watch(currentTenantSlugProvider);
  return ref.watch(storefrontRepositoryProvider).branding(slug);
});
