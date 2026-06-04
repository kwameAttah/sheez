import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/models/data_management.dart';

void main() {
  test('DataCategory maps to/from wire', () {
    expect(DataCategory.deliveryOrders.wire, 'delivery_orders');
    expect(DataCategory.fromWire('sales'), DataCategory.sales);
    expect(DataCategory.fromWire('nope'), isNull);
    // every category has a non-empty label + description.
    for (final c in DataCategory.values) {
      expect(c.label, isNotEmpty);
      expect(c.description, isNotEmpty);
    }
  });

  test('ArchiveBatch parses categories + counts', () {
    final b = ArchiveBatch.fromJson({
      'id': 'batch1',
      'categories': ['sales', 'products', 'bogus'],
      'counts': {'sales': 12, 'products': 3},
      'status': 'ARCHIVED',
      'createdAt': '2026-06-03T10:00:00.000Z',
    });
    expect(b.id, 'batch1');
    // bogus category is dropped.
    expect(b.categories, [DataCategory.sales, DataCategory.products]);
    expect(b.counts[DataCategory.sales], 12);
    expect(b.totalCount, 15);
    expect(b.isRestored, isFalse);
    expect(b.createdAt, isNotNull);
  });
}
