import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/pos/presentation/receipt_html.dart';
import 'package:foodbase_mobile/src/models/models.dart';
import 'package:foodbase_mobile/src/models/receipt_config.dart';

Sale _sale() => Sale.fromJson({
      'id': 's1',
      'receiptNumber': 'RCP-20260605-0007',
      'subtotal': 47.5,
      'discount': 2.5,
      'tax': 3.6,
      'total': 48.6,
      'paymentMethod': 'CASH',
      'amountPaid': 50.0,
      'change': 1.4,
      'createdAt': '2026-06-05T10:30:00.000Z',
      'user': {'id': 'u1', 'name': 'Ama <Boss>'}, // intentionally contains markup
      'customer': {'id': 'c1', 'name': 'Kojo', 'phone': '0244000000'},
      'items': [
        {
          'id': 'i1',
          'quantity': 2,
          'unitPrice': 15.0,
          'total': 30.0,
          'productId': 'p1',
          'productName': 'Jollof & Chicken',
          'productSku': 'SKU-001',
          'modifiers': [
            {'groupName': 'Extras', 'modifierName': 'Extra sauce', 'priceAdjustment': 0}
          ],
        },
        {
          'id': 'i2',
          'quantity': 1,
          'unitPrice': 17.5,
          'total': 17.5,
          'productId': 'p2',
          'productName': 'Fruit Juice',
        },
      ],
    });

StoreSettings _settings({String? logo}) => StoreSettings.fromJson({
      'name': 'Mama K Kitchen',
      'currencySymbol': '₵',
      'address': '12 Oxford St',
      'phone': '0302000000',
      'receiptFooter': 'Come again!',
      if (logo != null) 'logo': logo,
    });

void main() {
  group('buildReceiptInnerHtml', () {
    test('customer copy renders core content and prices', () {
      final html = buildReceiptInnerHtml(
        _sale(),
        _settings(),
        ReceiptConfig.defaultFor(ReceiptCopy.customer),
      );

      expect(html, contains('Mama K Kitchen'));
      expect(html, contains('RCP-20260605-0007'));
      expect(html, contains('Jollof &amp; Chicken')); // name HTML-escaped
      expect(html, contains('+ Extra sauce'));
      expect(html, contains('₵48.60')); // total with currency
      expect(html, contains('Come again!'));
      expect(html, contains('class="item-sep"')); // divider between the 2 items
    });

    test('escapes tenant-entered markup (no raw < >)', () {
      final cfg = ReceiptConfig.defaultFor(ReceiptCopy.cashier); // shows cashier
      final html = buildReceiptInnerHtml(_sale(), _settings(), cfg);
      expect(html, contains('Ama &lt;Boss&gt;'));
      expect(html, isNot(contains('Served by Ama <Boss>')));
    });

    test('kitchen ticket hides money (no currency symbol)', () {
      final html = buildReceiptInnerHtml(
        _sale(),
        _settings(),
        ReceiptConfig.defaultFor(ReceiptCopy.kitchen),
      );
      expect(html, contains('Jollof &amp; Chicken')); // items still present
      expect(html, isNot(contains('₵'))); // totals/payment/line prices dropped
    });

    test('QR section renders inline SVG when enabled', () {
      final base = ReceiptConfig.defaultFor(ReceiptCopy.customer);
      final withQr = base.copyWith(
        sections: [
          ...base.sections.where((s) => s.section != ReceiptSection.qr),
          const ReceiptSectionSetting(ReceiptSection.qr, true),
        ],
      );
      final html = buildReceiptInnerHtml(_sale(), _settings(), withQr);
      expect(html, contains('<svg'));
      expect(html, contains('class="center qr"'));
    });

    test('logo: bare base64 is wrapped as a data URI; absent logo omits img', () {
      final withLogo = buildReceiptInnerHtml(
        _sale(),
        _settings(logo: 'AAAABBBBCCCC'),
        ReceiptConfig.defaultFor(ReceiptCopy.customer),
      );
      expect(withLogo, contains('src="data:image/png;base64,AAAABBBBCCCC"'));

      final noLogo = buildReceiptInnerHtml(
        _sale(),
        _settings(),
        ReceiptConfig.defaultFor(ReceiptCopy.customer),
      );
      expect(noLogo, isNot(contains('<img')));
    });
  });

  group('buildReceiptPrintCss', () {
    test('thermal80: 70mm @page (matched to printable width), scoped to root, hides the rest under print', () {
      final css =
          buildReceiptPrintCss(ReceiptConfig.defaultFor(ReceiptCopy.customer));
      // @page is matched to the laid-out copy width (70mm), not the 80mm paper —
      // see the comment in buildReceiptPrintCss.
      expect(css, contains('@page { size: 70mm auto; margin: 0; }'));
      expect(css, contains('@media print'));
      expect(css, contains('#fb-receipt-print-root'));
      expect(
        css,
        contains('body > :not(#fb-receipt-print-root) { display: none !important; }'),
      );
      // Multiple copies are split by a dotted divider + labelled.
      expect(css, contains('.copy-sep { border-top: 2px dotted #000;'));
      expect(css, contains('.copy-label {'));
    });

    test('A4 paper type drives @page size', () {
      final cfg = ReceiptConfig.defaultFor(ReceiptCopy.customer)
          .copyWith(paperType: ReceiptPaperType.a4);
      final css = buildReceiptPrintCss(cfg);
      expect(css, contains('@page { size: A4; margin: 0; }'));
    });
  });

  group('wrapReceiptCopy', () {
    test('wraps inner HTML in a .copy block with printable width + font', () {
      // Kitchen copy: large font scale (1.2) on 80mm paper. Width is held ~2mm
      // inside the printable head (70mm) so the amount column isn't clipped —
      // see the comment in wrapReceiptCopy.
      final wrapped = wrapReceiptCopy(
          '<div>x</div>', ReceiptConfig.defaultFor(ReceiptCopy.kitchen));
      expect(wrapped, startsWith('<div class="copy"'));
      expect(wrapped, contains('width:70mm'));
      expect(wrapped, contains('font-size:15.60px')); // 13 * 1.2
      expect(wrapped, contains('<div>x</div>'));
    });
  });

  group('buildReceiptsInnerHtml', () {
    test('single copy has no divider or label', () {
      final html =
          buildReceiptsInnerHtml(_sale(), _settings(), [ReceiptCopy.customer]);
      expect(html, isNot(contains('copy-sep')));
      expect(html, isNot(contains('copy-label')));
    });

    test('multiple copies are labelled and divided', () {
      final html = buildReceiptsInnerHtml(
          _sale(), _settings(), [ReceiptCopy.customer, ReceiptCopy.kitchen]);
      expect(html, contains('class="copy-sep"'));
      expect(html, contains('class="copy-label"'));
      expect(html, contains('Customer copy')); // first copy label
      expect(html, contains('Kitchen ticket')); // second copy label
    });
  });
}
