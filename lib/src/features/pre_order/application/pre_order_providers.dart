import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../storefront/application/storefront_cart_controller.dart';
import '../../storefront/data/public_api_client.dart';
import '../../storefront/presentation/storefront_theme.dart';
import '../data/pre_order_models.dart';
import '../data/pre_order_repository.dart';

/// The `/p/:slug/:token` credentials that scope every pre-order request.
/// Value-equal so it works as a Riverpod family key (and inside the record keys
/// below): two `PreOrderCreds` with the same slug + token resolve the same
/// providers instead of leaking a new instance per rebuild.
class PreOrderCreds {
  const PreOrderCreds({required this.slug, required this.token});

  final String slug;
  final String token;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is PreOrderCreds && other.slug == slug && other.token == token);

  @override
  int get hashCode => Object.hash(slug, token);
}

/// Repository bound to one link. `autoDispose` so it (and its downstream data)
/// is torn down when the customer leaves the page.
final preOrderRepositoryProvider =
    Provider.autoDispose.family<PreOrderRepository, PreOrderCreds>(
  (ref, c) =>
      PreOrderRepository(ref.watch(publicApiClientProvider), c.slug, c.token),
);

/// The link's public config (store branding, payment methods, zones, form).
final preOrderConfigProvider =
    FutureProvider.autoDispose.family<PreOrderConfig, PreOrderCreds>(
  (ref, c) => ref.watch(preOrderRepositoryProvider(c)).getConfig(),
);

/// A month's day-by-day availability, keyed by creds + `YYYY-MM`.
final preOrderAvailabilityProvider = FutureProvider.autoDispose
    .family<List<DayAvailability>, ({PreOrderCreds creds, String month})>(
  (ref, key) =>
      ref.watch(preOrderRepositoryProvider(key.creds)).getAvailability(key.month),
);

/// The menu offered for a specific day, keyed by creds + `YYYY-MM-DD`.
final preOrderMenuProvider = FutureProvider.autoDispose
    .family<PreOrderDayMenu, ({PreOrderCreds creds, String date})>(
  (ref, key) =>
      ref.watch(preOrderRepositoryProvider(key.creds)).getMenu(key.date),
);

/// Resolved tenant brand palette for the link. Derives from the config's
/// `store.primaryColor`; falls back to the default terracotta until the config
/// loads (or when the tenant set no colour) via [BrandPalette.fromHex]'s null
/// handling.
final preOrderBrandPaletteProvider =
    Provider.autoDispose.family<BrandPalette, PreOrderCreds>(
  (ref, c) => BrandPalette.fromHex(
    ref.watch(preOrderConfigProvider(c)).valueOrNull?.store.primaryColor,
  ),
);

/// The pre-order cart — a **separate** [StoreCartController] instance from the
/// storefront's `storeCartProvider` (its own provider object → its own state),
/// so a pre-order in progress never mixes with a live storefront basket.
final preOrderCartProvider =
    NotifierProvider<StoreCartController, StoreCartState>(
        StoreCartController.new);
