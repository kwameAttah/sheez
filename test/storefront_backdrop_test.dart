// Tenant landing background (SfBackdrop) + branding-model parsing.
//
// SfBackdrop is a pure presentational widget (no providers), so it can be
// pumped directly like widget_test.dart does. In tests Image.network always
// fails (the test HttpClient 400s every request) which conveniently also
// exercises the graceful-degradation path: a broken image must never surface
// an error box on the customer's landing page.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:foodbase_mobile/src/features/pre_order/data/pre_order_models.dart';
import 'package:foodbase_mobile/src/features/storefront/data/storefront_models.dart';
import 'package:foodbase_mobile/src/features/storefront/presentation/storefront_theme.dart';

void main() {
  group('SfBackdrop', () {
    testWidgets('no imageUrl → returns the child unchanged (no Stack/Image)',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SfBackdrop(imageUrl: null, child: Text('welcome')),
          ),
        ),
      );

      expect(find.text('welcome'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(
        find.descendant(
            of: find.byType(SfBackdrop), matching: find.byType(Stack)),
        findsNothing,
      );
    });

    testWidgets('empty imageUrl behaves like null', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SfBackdrop(imageUrl: '', child: Text('welcome')),
          ),
        ),
      );
      expect(find.text('welcome'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('with imageUrl → image + scrim under the child', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SfBackdrop(
              imageUrl: 'https://example.com/bg.jpg',
              child: Text('welcome'),
            ),
          ),
        ),
      );
      // Let the (failing) image load settle; errorBuilder swaps in a SizedBox
      // instead of an error widget, so the page still renders normally.
      await tester.pumpAndSettle();

      expect(find.text('welcome'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      expect(tester.takeException(), isNull);

      final scrims = tester
          .widgetList<ColoredBox>(find.byType(ColoredBox))
          .where((b) => b.color == const Color(0xCCFBF6EE));
      expect(scrims.length, 1);
    });
  });

  group('storefrontBackgroundUrl parsing', () {
    test('StoreBranding reads the field and defaults to null', () {
      final withBg = StoreBranding.fromJson({
        'name': 'Mama Put',
        'currencySymbol': '₵',
        'storefrontBackgroundUrl': 'https://cdn.example.com/bg.jpg',
      });
      expect(withBg.storefrontBackgroundUrl, 'https://cdn.example.com/bg.jpg');

      final without = StoreBranding.fromJson({
        'name': 'Mama Put',
        'currencySymbol': '₵',
      });
      expect(without.storefrontBackgroundUrl, isNull);
    });

    test('PreOrderStore reads the field and defaults to null', () {
      final withBg = PreOrderStore.fromJson({
        'name': 'Mama Put',
        'currencySymbol': 'GH₵',
        'storefrontBackgroundUrl': 'https://cdn.example.com/bg.jpg',
      });
      expect(withBg.storefrontBackgroundUrl, 'https://cdn.example.com/bg.jpg');

      final without = PreOrderStore.fromJson({
        'name': 'Mama Put',
        'currencySymbol': 'GH₵',
      });
      expect(without.storefrontBackgroundUrl, isNull);
    });
  });
}
