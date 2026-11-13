import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/pos/presentation/receipt_document.dart';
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
    test('thermal80: 80mm @page, scoped to root, hides the rest under print', () {
      final css =
          buildReceiptPrintCss(ReceiptConfig.defaultFor(ReceiptCopy.customer));
      expect(css, contains('@page { size: 80mm auto; margin: 0; }'));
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

    test('thermal58 drives a 58mm @page (true paper width, no scale-to-fit)', () {
      final cfg = ReceiptConfig.defaultFor(ReceiptCopy.customer)
          .copyWith(paperType: ReceiptPaperType.thermal58);
      final css = buildReceiptPrintCss(cfg);
      expect(css, contains('@page { size: 58mm auto; margin: 0; }'));
    });

    test('A4 paper type drives @page size', () {
      final cfg = ReceiptConfig.defaultFor(ReceiptCopy.customer)
          .copyWith(paperType: ReceiptPaperType.a4);
      final css = buildReceiptPrintCss(cfg);
      expect(css, contains('@page { size: A4; margin: 0; }'));
    });

    test('tear-off line is heavier than the section rules, in print and preview', () {
      final css =
          buildReceiptPrintCss(ReceiptConfig.defaultFor(ReceiptCopy.customer));
      expect(css, contains('.tear { border-top: 2px dashed #000; margin-top: 5mm; }'));
      expect(css, contains('hr { border: 0; border-top: 1px dashed #000;'));
      expect(buildReceiptScreenCss(), contains('.tear { border-top: 2px dashed'));
    });
  });

  group('wrapReceiptCopy', () {
    test('insets the copy to paper width minus side margins, centered', () {
      // Kitchen copy: large font (1.2) on 80mm paper, default 10mm side margin
      // → content width 80 − 2*10 = 60mm, centered within the full-width @page.
      final wrapped = wrapReceiptCopy(
          '<div>x</div>', ReceiptConfig.defaultFor(ReceiptCopy.kitchen));
      expect(wrapped, startsWith('<div class="copy"'));
      expect(wrapped, contains('width:60.0mm'));
      expect(wrapped, contains('margin:0 auto'));
      expect(wrapped, contains('font-size:15.60px')); // 13 * 1.2
      expect(wrapped, contains('<div>x</div>'));
    });

    test('side margin widens/narrows the content; thermal58 + clamp', () {
      final cfg58 = ReceiptConfig.defaultFor(ReceiptCopy.customer)
          .copyWith(paperType: ReceiptPaperType.thermal58, sideMarginMm: 5.0);
      expect(wrapReceiptCopy('<i></i>', cfg58), contains('width:48.0mm')); // 58−10

      final cfg80 = ReceiptConfig.defaultFor(ReceiptCopy.customer)
          .copyWith(sideMarginMm: 5.0);
      expect(wrapReceiptCopy('<i></i>', cfg80), contains('width:70.0mm')); // 80−10

      // Clamped to kMaxSideMarginMm (15) → 80 − 2*15 = 50mm; never narrower.
      final cfgClamp = ReceiptConfig.defaultFor(ReceiptCopy.customer)
          .copyWith(sideMarginMm: 99.0);
      expect(wrapReceiptCopy('<i></i>', cfgClamp), contains('width:50.0mm'));
    });

    test('A4 uses max-width, not a mm paper width', () {
      final a4 = ReceiptConfig.defaultFor(ReceiptCopy.customer)
          .copyWith(paperType: ReceiptPaperType.a4);
      final wrapped = wrapReceiptCopy('<div>x</div>', a4);
      expect(wrapped, contains('max-width:100%'));
      expect(wrapped, isNot(contains('mm')));
    });

    test('a thermal copy ends on the tear-off line; an A4 sheet gets none', () {
      for (final paper in [ReceiptPaperType.thermal80, ReceiptPaperType.thermal58]) {
        final cfg = ReceiptConfig.defaultFor(ReceiptCopy.customer)
            .copyWith(paperType: paper);
        expect(wrapReceiptCopy('<div>x</div>', cfg),
            endsWith('<div>x</div><div class="tear"></div></div>'));
      }
      final a4 = ReceiptConfig.defaultFor(ReceiptCopy.customer)
          .copyWith(paperType: ReceiptPaperType.a4);
      expect(wrapReceiptCopy('<div>x</div>', a4), isNot(contains('tear')));
    });
  });

  group('ReceiptConfig.sideMarginMm', () {
    test('legacy doc (no field) falls back to the safe per-paper default', () {
      expect(
        ReceiptConfig.fromJson({'paperType': 'THERMAL_80'}, ReceiptCopy.customer)
            .sideMarginMm,
        10.0,
      );
      expect(
        ReceiptConfig.fromJson({'paperType': 'THERMAL_58'}, ReceiptCopy.customer)
            .sideMarginMm,
        9.0,
      );
    });

    test('clamps an out-of-range stored value and round-trips via toJson', () {
      final cfg = ReceiptConfig.fromJson(
          {'paperType': 'THERMAL_80', 'sideMarginMm': 99}, ReceiptCopy.customer);
      expect(cfg.sideMarginMm, 15.0); // clamped to kMaxSideMarginMm
      expect(cfg.toJson()['sideMarginMm'], 15.0);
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

    test('each copy tears off on its own line, after its footer', () {
      final html = buildReceiptsInnerHtml(
          _sale(), _settings(), [ReceiptCopy.customer, ReceiptCopy.kitchen]);
      expect('class="tear"'.allMatches(html).length, 2);
      // Nothing of the customer copy prints below its tear line.
      final firstTear = html.indexOf('class="tear"');
      expect(html.indexOf('Come again!'), lessThan(firstTear));
      expect(html.indexOf('Kitchen ticket'), greaterThan(firstTear));
    });
  });

  // Customers could not read receipts even on Large (×1.2): there are now two
  // bigger sizes, and secondary lines no longer shrink to 78-85% of the body.
  group('receipt text size', () {
    test('the bigger sizes round-trip; an unknown value is Medium', () {
      expect(ReceiptFontScale.fromWire('XLARGE'), ReceiptFontScale.xlarge);
      expect(ReceiptFontScale.fromWire('XXLARGE'), ReceiptFontScale.largest);
      expect(ReceiptFontScale.fromWire('HUGE'), ReceiptFontScale.medium);
      expect(ReceiptFontScale.fromWire(null), ReceiptFontScale.medium);

      final cfg = ReceiptConfig.defaultFor(ReceiptCopy.customer)
          .copyWith(fontScale: ReceiptFontScale.largest);
      final back = ReceiptConfig.fromJson(cfg.toJson(), ReceiptCopy.customer);
      expect(back.fontScale, ReceiptFontScale.largest);
    });

    test('each step is bigger than the last, Largest well past Large', () {
      final f = [for (final s in ReceiptFontScale.values) s.factor];
      for (var i = 1; i < f.length; i++) {
        expect(f[i], greaterThan(f[i - 1]));
      }
      expect(ReceiptFontScale.largest.factor,
          greaterThanOrEqualTo(ReceiptFontScale.large.factor * 1.4));
    });

    test('Extra large and Largest reach the printed copy', () {
      String px(ReceiptFontScale s) => wrapReceiptCopy(
          '<div>x</div>',
          ReceiptConfig.defaultFor(ReceiptCopy.customer).copyWith(fontScale: s));
      expect(px(ReceiptFontScale.xlarge), contains('font-size:18.85px'));
      expect(px(ReceiptFontScale.largest), contains('font-size:22.75px'));
    });

    test('secondary lines stay close to the body size, print and preview', () {
      final css = buildReceiptPrintCss(
          ReceiptConfig.defaultFor(ReceiptCopy.customer));
      expect(css, contains('.muted { font-size: 0.92em; }'));
      expect(css, contains('.sub { font-size: 0.9em; }'));
      expect(css, isNot(contains('0.78em')));
      expect(css, isNot(contains('0.85em')));
    });

    test('the PDF receipt builds at every size on the narrowest roll', () async {
      for (final s in ReceiptFontScale.values) {
        final cfg = ReceiptConfig.defaultFor(ReceiptCopy.customer).copyWith(
            paperType: ReceiptPaperType.thermal58, fontScale: s);
        final bytes = await buildReceiptPdf(_sale(), _settings(), cfg);
        expect(bytes, isNotEmpty, reason: s.wire);
      }
    });
  });

  group('big sizes stack, and nothing is clipped', () {
    ReceiptConfig cfg(ReceiptFontScale s) =>
        ReceiptConfig.defaultFor(ReceiptCopy.customer).copyWith(fontScale: s);

    test('Extra large and Largest stack; Large and below keep their layout', () {
      for (final s in ReceiptFontScale.values) {
        final big = s == ReceiptFontScale.xlarge || s == ReceiptFontScale.largest;
        expect(wrapReceiptCopy('<div>x</div>', cfg(s)),
            startsWith(big ? '<div class="copy big"' : '<div class="copy"'),
            reason: s.wire);
        if (!big) {
          expect(wrapReceiptCopy('<div>x</div>', cfg(s)), isNot(contains('big')));
        }
      }
    });

    test('a stacked copy puts the price under the name and lets totals wrap', () {
      for (final css in [
        buildReceiptPrintCss(cfg(ReceiptFontScale.largest)),
        buildReceiptScreenCss(),
      ]) {
        expect(css, contains('.big .item { display: block; }'));
        expect(css, contains('.big .item-price { text-align: right;'));
        expect(css, contains('.big .row { flex-wrap: wrap; }'));
        expect(css, contains('.big .row > span:last-child { margin-left: auto; }'));
      }
    });

    test('a long word in an item name wraps instead of being clipped', () {
      for (final css in [
        buildReceiptPrintCss(cfg(ReceiptFontScale.large)),
        buildReceiptScreenCss(),
      ]) {
        expect(
            RegExp(r'\.item-name \{[^}]*overflow-wrap: anywhere').hasMatch(css),
            isTrue);
      }
    });
  });
}
