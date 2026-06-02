import 'package:hive_ce/hive.dart';

import '../../../core/utils/json_utils.dart';
import 'offline_db.dart';
import 'sync_models.dart';

/// Tenant-scoped wrapper around the Hive boxes. Provides the master-data cache
/// (products / categories / tax rates / settings / session / customers), the
/// outbox queue, and sync metadata. All values are JSON-primitive maps.
class CacheStore {
  CacheStore(this.tenantId);

  final String tenantId;

  late Box<dynamic> _products;
  late Box<dynamic> _categories;
  late Box<dynamic> _taxRates;
  late Box<dynamic> _customers;
  late Box<dynamic> _settings;
  late Box<dynamic> _session;
  late Box<dynamic> _outbox;
  late Box<dynamic> _meta;
  bool _open = false;

  Future<void> open() async {
    if (_open) return;
    _products = await OfflineDb.openBox(tenantId, OfflineDb.products);
    _categories = await OfflineDb.openBox(tenantId, OfflineDb.categories);
    _taxRates = await OfflineDb.openBox(tenantId, OfflineDb.taxRates);
    _customers = await OfflineDb.openBox(tenantId, OfflineDb.customers);
    _settings = await OfflineDb.openBox(tenantId, OfflineDb.settings);
    _session = await OfflineDb.openBox(tenantId, OfflineDb.session);
    _outbox = await OfflineDb.openBox(tenantId, OfflineDb.outbox);
    _meta = await OfflineDb.openBox(tenantId, OfflineDb.meta);
    _open = true;
  }

  static Map<String, dynamic> _asMap(dynamic v) =>
      v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

  List<Map<String, dynamic>> _values(Box<dynamic> box) =>
      box.values.map(_asMap).toList();

  // ---- products ----
  List<Map<String, dynamic>> products() => _values(_products);
  Map<String, dynamic>? product(String id) =>
      _products.containsKey(id) ? _asMap(_products.get(id)) : null;

  Future<void> putProducts(List<Map<String, dynamic>> items) async {
    await _products.clear();
    await _products.putAll({for (final p in items) p['id'].toString(): p});
  }

  Future<void> upsertProducts(List<Map<String, dynamic>> items) =>
      _products.putAll({for (final p in items) p['id'].toString(): p});

  Future<void> deleteProducts(Iterable<String> ids) => _products.deleteAll(ids);

  /// Optimistic local stock decrement after an offline sale.
  Future<void> adjustProductQuantity(String id, double delta) async {
    final p = product(id);
    if (p == null) return;
    p['quantity'] = asDouble(p['quantity']) + delta;
    await _products.put(id, p);
  }

  // ---- categories ----
  List<Map<String, dynamic>> categories() => _values(_categories);
  Future<void> putCategories(List<Map<String, dynamic>> items) async {
    await _categories.clear();
    await _categories.putAll({for (final c in items) c['id'].toString(): c});
  }

  Future<void> upsertCategories(List<Map<String, dynamic>> items) =>
      _categories.putAll({for (final c in items) c['id'].toString(): c});
  Future<void> deleteCategories(Iterable<String> ids) =>
      _categories.deleteAll(ids);

  // ---- tax rates ----
  List<Map<String, dynamic>> taxRates() {
    final list = _values(_taxRates);
    list.sort((a, b) => asInt(a['computeOrder']).compareTo(asInt(b['computeOrder'])));
    return list;
  }

  Future<void> putTaxRates(List<Map<String, dynamic>> items) async {
    await _taxRates.clear();
    await _taxRates.putAll({for (final t in items) t['id'].toString(): t});
  }

  // ---- customers ----
  List<Map<String, dynamic>> customers() => _values(_customers);
  Future<void> putCustomers(List<Map<String, dynamic>> items) async {
    await _customers.clear();
    await _customers.putAll({for (final c in items) c['id'].toString(): c});
  }

  Future<void> upsertCustomers(List<Map<String, dynamic>> items) =>
      _customers.putAll({for (final c in items) c['id'].toString(): c});

  // ---- settings (single 'store' doc) ----
  Map<String, dynamic>? settings() =>
      _settings.containsKey('store') ? _asMap(_settings.get('store')) : null;
  Future<void> putSettings(Map<String, dynamic> store) =>
      _settings.put('store', store);

  // ---- current session ----
  Map<String, dynamic>? session() =>
      _session.containsKey('current') ? _asMap(_session.get('current')) : null;
  Future<void> putSession(Map<String, dynamic>? s) async {
    if (s == null) {
      await _session.delete('current');
    } else {
      await _session.put('current', s);
    }
  }

  // ---- outbox ----
  List<OutboxItem> outboxItems() =>
      _outbox.values.map((v) => OutboxItem.fromMap(v as Map)).toList()
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

  List<OutboxItem> pendingItems() =>
      outboxItems().where((i) => i.status == OutboxStatus.pending).toList();

  int pendingCount() => _outbox.values
      .map((v) => OutboxItem.fromMap(v as Map))
      .where((i) => i.status == OutboxStatus.pending || i.status == OutboxStatus.inProgress)
      .length;

  Future<void> putOutbox(OutboxItem item) =>
      _outbox.put(item.idempotencyKey, item.toMap());

  Future<void> deleteSynced() async {
    final keys = _outbox.keys.where((k) {
      final item = OutboxItem.fromMap(_outbox.get(k) as Map);
      return item.status == OutboxStatus.synced;
    }).toList();
    await _outbox.deleteAll(keys);
  }

  // ---- meta ----
  DateTime? lastSyncTime() => asDateOrNull(_meta.get('lastSyncTime'));
  Future<void> setLastSyncTime(DateTime t) =>
      _meta.put('lastSyncTime', t.toIso8601String());

  bool get hasBootstrapped => _products.isNotEmpty || lastSyncTime() != null;

  /// Daily offline receipt counter → `OFF-YYYYMMDD-NNNN`.
  Future<String> nextOfflineReceiptNumber(DateTime now) async {
    final dateStr = '${now.year.toString().padLeft(4, '0')}'
        '${now.month.toString().padLeft(2, '0')}'
        '${now.day.toString().padLeft(2, '0')}';
    final key = 'offlineReceiptCounter_$dateStr';
    final next = asInt(_meta.get(key)) + 1;
    await _meta.put(key, next);
    return 'OFF-$dateStr-${next.toString().padLeft(4, '0')}';
  }
}
