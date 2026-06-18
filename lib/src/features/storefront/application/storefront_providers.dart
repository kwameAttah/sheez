import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:web/web.dart' as web;

import '../data/storefront_models.dart';
import '../data/storefront_repository.dart';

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

/// Full menu (categories + uncategorized).
final storeMenuProvider =
    FutureProvider.autoDispose.family<MenuResponse, String>(
  (ref, slug) => ref.watch(storefrontRepositoryProvider).menu(slug),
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
