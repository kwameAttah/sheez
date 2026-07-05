import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:web/web.dart' as web;

import '../data/storefront_models.dart';
import '../data/storefront_repository.dart';
import '../presentation/storefront_theme.dart';

/// Stable per-browsing-session id for analytics (mirrors the web storefront's
/// sessionStorage `fb_session_id`).
final storeSessionIdProvider = Provider<String>((ref) {
  if (kIsWeb) {
    try {
      final storage = web.window.sessionStorage;
      var id = storage.getItem('fb_session_id');
      if (id == null || id.isEmpty) {
        id = const Uuid().v4();
        storage.setItem('fb_session_id', id);
      }
      return id;
    } catch (_) {
      // Storage blocked — fall through to an ephemeral id.
    }
  }
  return const Uuid().v4();
});

/// Resolved store features (which actions the welcome screen offers).
final storeFeaturesProvider =
    FutureProvider.autoDispose.family<PublicFeatures, String>(
  (ref, slug) => ref.watch(storefrontRepositoryProvider).features(slug),
);

/// Store branding (name, logo, currency symbol, online-pay flags).
final storeBrandingProvider =
    FutureProvider.autoDispose.family<StoreBranding, String>(
  (ref, slug) => ref.watch(storefrontRepositoryProvider).branding(slug),
);

/// The resolved brand palette for the storefront, derived from the tenant's
/// `primaryColor`. Synchronous and always non-null: it falls back to the default
/// terracotta while branding is still loading or when the tenant set no colour,
/// so every storefront widget can `ref.watch` a palette without a loading state.
final brandPaletteProvider =
    Provider.autoDispose.family<BrandPalette, String>((ref, slug) {
  final branding = ref.watch(storeBrandingProvider(slug)).valueOrNull;
  return BrandPalette.fromHex(branding?.primaryColor);
});

/// Full menu (categories + uncategorized).
final storeMenuProvider =
    FutureProvider.autoDispose.family<MenuResponse, String>(
  (ref, slug) => ref.watch(storefrontRepositoryProvider).menu(slug),
);

/// Active delivery zones (drives the checkout zone picker + delivery fee).
/// Empty list when the tenant has none.
final storeDeliveryZonesProvider =
    FutureProvider.autoDispose.family<List<DeliveryZone>, String>(
  (ref, slug) => ref.watch(storefrontRepositoryProvider).deliveryZones(slug),
);

/// Gift packages (full-parity gift flow).
final storeGiftPackagesProvider =
    FutureProvider.autoDispose.family<List<PublicGiftPackage>, String>(
  (ref, slug) => ref.watch(storefrontRepositoryProvider).giftPackages(slug),
);

/// Active feedback form, or null when none is published.
final storeFeedbackFormProvider =
    FutureProvider.autoDispose.family<FeedbackFormData?, String>(
  (ref, slug) => ref.watch(storefrontRepositoryProvider).feedbackForm(slug),
);
