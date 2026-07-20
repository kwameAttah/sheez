import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/store_settings.dart';
import '../../auth/application/auth_controller.dart';
import '../../settings/data/settings_repository.dart';
import '../data/cache_store.dart';

/// Emits `true` when the device has a network link, `false` when fully offline.
///
/// `connectivity_plus` reports link state (not true server reachability); the
/// sync layer tolerates false-positives via try/catch + retry.
final connectivityProvider = StreamProvider<bool>((ref) async* {
  final connectivity = Connectivity();
  bool online(List<ConnectivityResult> results) =>
      results.any((r) => r != ConnectivityResult.none);

  yield online(await connectivity.checkConnectivity());
  yield* connectivity.onConnectivityChanged.map(online);
});

/// The tenant-scoped local cache + outbox. Re-created when the OPERATING tenant
/// changes — a normal login/logout, or a platform operator starting/ending an
/// acting session (currentTenantIdProvider prefers the acting tenant). During a
/// support session the operator's own outbox is therefore parked untouched, and
/// the acting tenant's box starts empty — no cross-tenant mutation replays.
/// `null` until a tenant is known (i.e. before login).
final cacheStoreProvider = FutureProvider<CacheStore>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) {
    throw StateError('No tenant — cache unavailable before login');
  }
  final store = CacheStore(tenantId);
  await store.open();
  return store;
});

/// Synchronous best-effort accessor used by repositories for cache fallback.
CacheStore? readCache(Ref ref) => ref.read(cacheStoreProvider).valueOrNull;

/// Admin master switch for offline mode (the `offlineModeEnabled` store
/// setting). Reads live settings when available, falling back to the cached
/// settings copy so the flag stays correct while offline. Defaults to `false`
/// (offline behaviour is opt-in per shop).
final offlineModeEnabledProvider = Provider<bool>((ref) {
  final live = ref.watch(storeSettingsProvider).valueOrNull;
  if (live != null) return live.offlineModeEnabled;
  final cached = readCache(ref)?.settings();
  if (cached != null) return StoreSettings.fromJson(cached).offlineModeEnabled;
  return false;
});
