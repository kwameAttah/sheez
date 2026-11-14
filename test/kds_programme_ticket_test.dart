import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/models/enums.dart';
import 'package:foodbase_mobile/src/models/kds.dart';

/// A meal programme's ticket on the Kitchen Display (PRD change CR-3): the
/// shape the server sends must read as a programme, with its cook-for count.
void main() {
  Map<String, dynamic> wire(String source) => {
        'id': 'mpk__p1__2027-01-11__s1',
        'source': source,
        'orderNumber': 'Bright Future School',
        'orderType': 'DINE_IN',
        'kitchenStatus': 'NEW',
        'createdAt': '2027-01-11T00:00:00.000Z',
        'kitchenSentAt': '2027-01-11T00:00:00.000Z',
        'customerName': 'Term 1',
        'kitchenNotes': 'Forecast only, not a sale. A meal is charged when it is served.',
        'table': null,
        'items': [
          {
            'id': 'x',
            'quantity': 320,
            'productName': 'Lunch',
            'notes': '280 paid ahead · 12 served so far',
            'modifiers': null,
          }
        ],
      };

  test('a programme ticket is read as a programme', () {
    final o = KdsOrder.fromJson(wire('programme'));
    expect(o.isProgramme, isTrue);
    expect(o.orderNumber, 'Bright Future School');
    expect(o.customerName, 'Term 1');
    expect(o.items.single.quantity, 320);
    expect(o.items.single.notes, contains('paid ahead'));
    expect(o.kitchenStatus, KitchenStatus.newOrder);
  });

  test('an ordinary ticket is not', () {
    expect(KdsOrder.fromJson(wire('pos')).isProgramme, isFalse);
    expect(KdsOrder.fromJson(wire('online')).isProgramme, isFalse);
    expect(KdsOrder.fromJson(wire('pos')..remove('source')).isProgramme, isFalse);
  });
}
