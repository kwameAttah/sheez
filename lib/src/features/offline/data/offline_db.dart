import 'package:hive_ce_flutter/hive_flutter.dart';

/// Hive bootstrap + box-name helpers for the offline cache + outbox.
///
/// Boxes store plain JSON-primitive maps (the same documents the `/sync`
/// endpoints return), mirroring the web client's Dexie document model — so no
/// type adapters / codegen are needed. Every box is **namespaced per tenant**
/// so data never bleeds across tenants on a shared device.
class OfflineDb {
  const OfflineDb._();

  static bool _initialized = false;

  /// Call once before `runApp`.
  static Future<void> init() async {
    if (_initialized) return;
    await Hive.initFlutter();
    _initialized = true;
  }

  // Logical box names (suffixed with the tenant id at open time).
  static const products = 'products';
  static const categories = 'categories';
  static const taxRates = 'taxRates';
  static const customers = 'customers';
  static const settings = 'settings';
  static const session = 'session';
  static const sales = 'sales';
  static const outbox = 'outbox';
  static const meta = 'meta';

  static const all = [
    products,
    categories,
    taxRates,
    customers,
    settings,
    session,
    sales,
    outbox,
    meta,
  ];

  static String boxName(String tenantId, String logical) =>
      'fb_${tenantId}_$logical';

  /// Open (or get) a dynamic box for [logical] scoped to [tenantId].
  static Future<Box<dynamic>> openBox(String tenantId, String logical) {
    final name = boxName(tenantId, logical);
    if (Hive.isBoxOpen(name)) return Future.value(Hive.box<dynamic>(name));
    return Hive.openBox<dynamic>(name);
  }

  /// Delete every box for a tenant (logout / tenant switch).
  static Future<void> wipeTenant(String tenantId) async {
    for (final logical in all) {
      final name = boxName(tenantId, logical);
      if (Hive.isBoxOpen(name)) {
        await Hive.box<dynamic>(name).clear();
      }
      await Hive.deleteBoxFromDisk(name);
    }
  }
}
