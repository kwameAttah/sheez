import 'dart:convert';

import '../../../core/network/api_client.dart';
import '../../../core/utils/json_utils.dart';
import 'cache_store.dart';
import 'sync_models.dart';

/// Talks to the backend sync API (`server/src/routes/sync.routes.ts`):
///   GET  /sync/initial          — full offline bootstrap
///   GET  /sync/changes?since=   — delta upserts/deletions
///   POST /sync/push             — replay one queued mutation (idempotent)
///
/// Writes results through to [CacheStore]. No backend changes are required —
/// this mirrors the contract the React web client already uses.
class SyncRepository {
  SyncRepository(this._api, this._cache);

  final ApiClient _api;
  final CacheStore _cache;

  List<Map<String, dynamic>> _maps(dynamic v) =>
      v is List ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];

  List<String> _ids(dynamic v) =>
      v is List ? v.map((e) => e.toString()).toList() : const [];

  Map<String, dynamic>? _parseSettings(dynamic settingsField) {
    // Shape: [{ key: 'store', value: '<json string>' }]
    final list = _maps(settingsField);
    if (list.isEmpty) return null;
    final store = list.firstWhere(
      (e) => e['key'] == 'store',
      orElse: () => const {},
    );
    final value = store['value'];
    if (value is String && value.isNotEmpty) {
      final decoded = jsonDecode(value);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    }
    return null;
  }

  /// Full bootstrap. Returns the server time to persist as the sync cursor.
  Future<DateTime> fetchInitial() async {
    final data = await _api.get<Map<String, dynamic>>(
      '/sync/initial',
      parse: (d) => Map<String, dynamic>.from(d as Map),
    );
    await _cache.putProducts(_maps(data['products']));
    await _cache.putCategories(_maps(data['categories']));
    await _cache.putTaxRates(_maps(data['taxRates']));
    await _cache.putCustomers(_maps(data['customers']));
    final store = _parseSettings(data['settings']);
    if (store != null) await _cache.putSettings(store);

    final serverTime = asDate(data['serverTime']);
    await _cache.setLastSyncTime(serverTime);
    return serverTime;
  }

  /// Incremental refresh since the last cursor.
  Future<DateTime> fetchDelta(DateTime since) async {
    final data = await _api.get<Map<String, dynamic>>(
      '/sync/changes',
      query: {'since': since.toUtc().toIso8601String()},
      parse: (d) => Map<String, dynamic>.from(d as Map),
    );

    final products = data['products'] as Map?;
    if (products != null) {
      await _cache.upsertProducts(_maps(products['upserts']));
      await _cache.deleteProducts(_ids(products['deletions']));
    }
    final categories = data['categories'] as Map?;
    if (categories != null) {
      await _cache.upsertCategories(_maps(categories['upserts']));
      await _cache.deleteCategories(_ids(categories['deletions']));
    }
    final customers = data['customers'] as Map?;
    if (customers != null) {
      await _cache.upsertCustomers(_maps(customers['upserts']));
      await _cache.deleteCustomers(_ids(customers['deletions']));
    }
    // Tax rates are returned as a full current set.
    final tax = _maps(data['taxRates']);
    if (tax.isNotEmpty) await _cache.putTaxRates(tax);

    final store = _parseSettings(data['settings']);
    if (store != null) await _cache.putSettings(store);

    final serverTime = asDate(data['serverTime']);
    await _cache.setLastSyncTime(serverTime);
    return serverTime;
  }

  /// Replay one queued mutation. The idempotency key rides in both the body and
  /// the `x-idempotency-key` header; the server dedups so retries are safe.
  Future<Map<String, dynamic>> push(OutboxItem item) => _api.post<Map<String, dynamic>>(
        '/sync/push',
        body: {
          'idempotencyKey': item.idempotencyKey,
          'type': item.type.wire,
          'payload': item.payload,
        },
        headers: {'x-idempotency-key': item.idempotencyKey},
        parse: (d) => d is Map ? Map<String, dynamic>.from(d) : <String, dynamic>{},
      );
}
