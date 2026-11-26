import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/providers.dart';
import '../../../models/pos_design.dart';
import '../../../models/store_settings.dart';
import '../../auth/application/auth_controller.dart';
import '../../offline/application/offline_providers.dart';
import '../../offline/data/cache_store.dart';

/// Port of `../client/src/api/settings.ts` (store + POS settings), with an
/// offline cache fallback so the POS keeps currency/tax config without network.
class SettingsRepository {
  SettingsRepository(this._api, this._cache);
  final ApiClient _api;
  final CacheStore? Function() _cache;

  Future<StoreSettings> get() async {
    try {
      return await _api.get<StoreSettings>(
        '/settings',
        parse: (d) => StoreSettings.fromJson(d as Map<String, dynamic>),
      );
    } on ApiException catch (e) {
      final cached = _cache()?.settings();
      if (!e.isNetworkError || cached == null) rethrow;
      return StoreSettings.fromJson(cached);
    }
  }

  Future<StoreSettings> update(Map<String, dynamic> patch) =>
      _api.put<StoreSettings>(
        '/settings',
        body: patch,
        parse: (d) => StoreSettings.fromJson(d as Map<String, dynamic>),
      );

  /// Save POS settings for the ACTIVE branch only (a multi-branch store). The
  /// store's own values are untouched; the branch keeps what differs.
  Future<StoreSettings> updateBranchPos(Map<String, dynamic> patch) =>
      _api.put<StoreSettings>(
        '/settings/branch-pos',
        body: patch,
        parse: (d) => StoreSettings.fromJson(d as Map<String, dynamic>),
      );

  /// The active branch follows the store's POS settings again.
  Future<StoreSettings> resetBranchPos() => _api.post<StoreSettings>(
        '/settings/branch-pos/reset',
        body: const <String, dynamic>{},
        parse: (d) => StoreSettings.fromJson(d as Map<String, dynamic>),
      );

  /// Upload a new store logo. [logo] is a data URL (or bare base64); the
  /// server stores the image in the media library and saves only its URL, so
  /// the logo also shows up on the Media page and counts toward the store's
  /// media allowance. Returns the saved settings (logo = the new URL).
  Future<StoreSettings> uploadLogo(String logo) => _api.post<StoreSettings>(
        '/settings/logo',
        body: {'logo': logo},
        parse: (d) => StoreSettings.fromJson(d as Map<String, dynamic>),
      );
}

final settingsRepositoryProvider = Provider<SettingsRepository>(
  (ref) => SettingsRepository(ref.watch(apiClientProvider), () => readCache(ref)),
);

/// Shared store settings — used by the settings screen and (later) the POS for
/// currency symbol, tax config, and feature toggles.
final storeSettingsProvider = FutureProvider<StoreSettings>((ref) {
  ref.watch(currentTenantIdProvider); // rebuild on tenant switch (logout → login)
  return ref.watch(settingsRepositoryProvider).get();
});

/// Tenant-wide stock-tracking master switch (the `stockTrackingEnabled` store
/// setting). Reads live settings, falling back to the cached copy so POS/inventory
/// behaviour stays correct offline. Defaults to `true` (tracking on unless a shop
/// turns it off). Combine with each product's flag via [Product.tracksStock].
final stockTrackingEnabledProvider = Provider<bool>((ref) {
  final live = ref.watch(storeSettingsProvider).valueOrNull;
  if (live != null) return live.stockTrackingEnabled;
  final cached = readCache(ref)?.settings();
  if (cached != null) return StoreSettings.fromJson(cached).stockTrackingEnabled;
  return true;
});

/// How the till's selling screen looks (Settings → POS design): item style,
/// category style, text size and photo size. Reads live settings, falling back
/// to the cached copy so an offline till keeps the look the shop chose. Defaults
/// to the original look.
final posDesignProvider = Provider<PosDesign>((ref) {
  final live = ref.watch(storeSettingsProvider).valueOrNull;
  if (live != null) return live.posDesign;
  final cached = readCache(ref)?.settings();
  if (cached != null) return PosDesign.fromJson(cached);
  return const PosDesign();
});

/// Tenant-wide Expenses-module switch (the `financeModuleEnabled` store
/// setting). When off, the Expenses / Daily Cash / Budgets / Vendors menu
/// items are hidden and their pages show an "enable it in Settings" gate.
/// Reads live settings, falling back to the cached copy. Defaults to `false`
/// (the module is opt-in per shop).
final financeModuleEnabledProvider = Provider<bool>((ref) {
  final live = ref.watch(storeSettingsProvider).valueOrNull;
  if (live != null) return live.financeModuleEnabled;
  final cached = readCache(ref)?.settings();
  if (cached != null) return StoreSettings.fromJson(cached).financeModuleEnabled;
  return false;
});
