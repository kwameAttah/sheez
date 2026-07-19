import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/providers.dart';
import '../../dashboard/data/dashboard_repository.dart';
import '../../pos/data/pos_repository.dart';
import '../../sales/data/sales_repository.dart';
import '../data/cache_store.dart';
import '../data/sync_models.dart';
import '../data/sync_repository.dart';
import 'offline_checkout.dart';
import 'offline_providers.dart';

/// Immutable snapshot of the offline/sync state — the analogue of the web
/// client's `connectivityStore` + `syncStore`.
class SyncStatus {
  const SyncStatus({
    this.isOnline = true,
    this.syncing = false,
    this.pendingCount = 0,
    this.lastSyncedAt,
    this.lastError,
  });

  final bool isOnline;
  final bool syncing;
  final int pendingCount;
  final DateTime? lastSyncedAt;
  final String? lastError;

  bool get hasPending => pendingCount > 0;

  SyncStatus copyWith({
    bool? isOnline,
    bool? syncing,
    int? pendingCount,
    DateTime? lastSyncedAt,
    Object? lastError = _noChange,
  }) =>
      SyncStatus(
        isOnline: isOnline ?? this.isOnline,
        syncing: syncing ?? this.syncing,
        pendingCount: pendingCount ?? this.pendingCount,
        lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
        lastError: identical(lastError, _noChange)
            ? this.lastError
            : lastError as String?,
      );

  static const _noChange = Object();
}

const _maxRetries = 5;

class SyncController extends Notifier<SyncStatus> {
  Timer? _timer;
  CacheStore? _cache;
  SyncRepository? _repo;
  bool _bootstrapped = false;

  @override
  SyncStatus build() {
    // React to connectivity flips without rebuilding this notifier.
    ref.listen(connectivityProvider, (prev, next) {
      final wasOnline = prev?.valueOrNull ?? false;
      final online = next.valueOrNull ?? false;
      state = state.copyWith(isOnline: online);
      if (online && !wasOnline) {
        unawaited(_bootstrapAndFlush());
      }
    });

    _timer ??= Timer.periodic(const Duration(minutes: 2), (_) {
      if (state.isOnline) unawaited(_bootstrapAndFlush());
    });
    ref.onDispose(() => _timer?.cancel());

    // Kick off the first load.
    unawaited(_bootstrapAndFlush());

    final initialOnline = ref.read(connectivityProvider).valueOrNull ?? true;
    return SyncStatus(isOnline: initialOnline);
  }

  Future<CacheStore?> _ensure() async {
    if (_cache != null) return _cache;
    try {
      final cache = await ref.read(cacheStoreProvider.future);
      _cache = cache;
      _repo = SyncRepository(ref.read(apiClientProvider), cache);
      _refreshPending();
      return cache;
    } catch (_) {
      return null; // not authenticated yet
    }
  }

  void _refreshPending() {
    final c = _cache;
    if (c != null) state = state.copyWith(pendingCount: c.pendingCount());
  }

  /// Refresh master data (initial bootstrap or delta) then flush the outbox.
  Future<void> _bootstrapAndFlush() async {
    final cache = await _ensure();
    if (cache == null || !state.isOnline) return;
    final repo = _repo!;
    try {
      if (!_bootstrapped && !cache.hasBootstrapped) {
        await repo.fetchInitial();
      } else {
        await repo.fetchDelta(cache.lastSyncTime() ?? DateTime.now().toUtc());
      }
      _bootstrapped = true;
    } on ApiException catch (e) {
      if (!e.isNetworkError) state = state.copyWith(lastError: e.message);
      // Network error → stay offline silently; try again later.
    }
    await flush();
  }

  /// Replay queued mutations FIFO. Safe to call repeatedly (idempotent server).
  Future<void> flush() async {
    final cache = await _ensure();
    if (cache == null || _repo == null) return;
    if (state.syncing || !state.isOnline) return;

    final pending = cache.pendingItems();
    if (pending.isEmpty) {
      _refreshPending();
      return;
    }

    state = state.copyWith(syncing: true, lastError: null);
    try {
      for (final item in pending) {
        item.status = OutboxStatus.inProgress;
        await cache.putOutbox(item);
        try {
          await _repo!.push(item);
          item.status = OutboxStatus.synced;
          item.syncedAt = DateTime.now();
          await cache.putOutbox(item);
        } on ApiException catch (e) {
          if (e.isNetworkError) {
            // Lost connectivity mid-flush — requeue and stop.
            item.status = OutboxStatus.pending;
            await cache.putOutbox(item);
            state = state.copyWith(isOnline: false);
            break;
          }
          // Server rejected it (4xx). Count a retry; give up after the cap.
          item.retries += 1;
          item.lastError = e.message;
          item.status =
              item.retries >= _maxRetries ? OutboxStatus.failed : OutboxStatus.pending;
          await cache.putOutbox(item);
        }
      }
      await cache.deleteSynced();
      state = state.copyWith(lastSyncedAt: DateTime.now());
      _invalidateServerState();
    } finally {
      state = state.copyWith(syncing: false);
      _refreshPending();
    }
  }

  /// Called by the checkout flow after enqueuing an offline mutation.
  Future<void> notifyEnqueued() async {
    _refreshPending();
    if (state.isOnline) await flush();
  }

  /// An [OfflineCheckout] bound to the (already-open) tenant cache, or null if
  /// the cache isn't ready yet.
  OfflineCheckout? checkout() =>
      _cache != null ? OfflineCheckout(_cache!) : null;

  void _invalidateServerState() {
    ref.invalidate(currentSessionProvider);
    ref.invalidate(posProductsProvider);
    // Refresh the category strip too so newly created/edited categories appear
    // on the register without needing an app restart or re-login.
    ref.invalidate(posCategoriesProvider);
    ref.invalidate(posCatalogProvider);
    ref.invalidate(salesListProvider);
    ref.invalidate(salesStatsProvider);
    ref.invalidate(dashboardStatsProvider);
  }
}

final syncControllerProvider =
    NotifierProvider<SyncController, SyncStatus>(SyncController.new);
