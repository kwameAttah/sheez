import 'package:flutter/material.dart';

import '../core/utils/json_utils.dart';

/// The data categories an admin can archive/clear. Wire values match the
/// backend `DataCategory` union in `data-management.service.ts`.
enum DataCategory {
  sales('sales', 'Sales', 'Sales, payments, sale items & POS sessions',
      Icons.receipt_long_rounded),
  customers('customers', 'Customers', 'Customers, addresses & segment members',
      Icons.people_rounded),
  deliveryOrders('delivery_orders', 'Delivery orders',
      'Delivery orders, items & status history', Icons.delivery_dining_rounded),
  analytics('analytics', 'Online store analytics',
      'Storefront visits, funnel & referrer stats', Icons.insights_rounded),
  inventory('inventory', 'Inventory', 'Stock adjustment history',
      Icons.warehouse_rounded),
  products('products', 'Products', 'Products, modifiers links & tax links',
      Icons.inventory_2_rounded),
  kitchen('kitchen', 'Kitchen', 'Kitchens, ingredients, recipes, prep & waste',
      Icons.soup_kitchen_rounded),
  finance('finance', 'Finance', 'Transactions, budgets, vendors & invoices',
      Icons.account_balance_rounded),
  sms('sms', 'SMS', 'Campaigns, messages, templates & logs',
      Icons.sms_rounded),
  feedback('feedback', 'Feedback', 'Feedback submissions & responses',
      Icons.rate_review_rounded),
  coupons('coupons', 'Coupons', 'Coupons & redemptions',
      Icons.local_offer_rounded),
  media('media', 'Media', 'Media library metadata', Icons.photo_library_rounded);

  const DataCategory(this.wire, this.label, this.description, this.icon);
  final String wire;
  final String label;
  final String description;
  final IconData icon;

  static DataCategory? fromWire(String? v) {
    for (final c in DataCategory.values) {
      if (c.wire == v) return c;
    }
    return null;
  }
}

/// A recoverable archive batch created by a soft-delete.
class ArchiveBatch {
  const ArchiveBatch({
    required this.id,
    required this.categories,
    required this.counts,
    required this.status,
    this.createdAt,
    this.restoredAt,
  });

  final String id;
  final List<DataCategory> categories;
  final Map<DataCategory, int> counts;
  final String status; // ARCHIVED | RESTORED
  final DateTime? createdAt;
  final DateTime? restoredAt;

  bool get isRestored => status == 'RESTORED';
  int get totalCount => counts.values.fold(0, (a, b) => a + b);

  factory ArchiveBatch.fromJson(Map<String, dynamic> json) {
    final cats = (json['categories'] as List? ?? const [])
        .map((e) => DataCategory.fromWire(e.toString()))
        .whereType<DataCategory>()
        .toList();
    final rawCounts = json['counts'] as Map? ?? const {};
    final counts = <DataCategory, int>{};
    rawCounts.forEach((k, v) {
      final c = DataCategory.fromWire(k.toString());
      if (c != null) counts[c] = asInt(v);
    });
    return ArchiveBatch(
      id: json['id'].toString(),
      categories: cats,
      counts: counts,
      status: (json['status'] ?? 'ARCHIVED').toString(),
      createdAt: asDateOrNull(json['createdAt']),
      restoredAt: asDateOrNull(json['restoredAt']),
    );
  }
}
