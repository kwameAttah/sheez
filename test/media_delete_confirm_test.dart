// The Media delete confirm: it must say what a delete takes the picture off
// BEFORE the delete can happen (2026-11-14: a shop tidying its Media page
// stripped the photos off 49 products without knowing), and offer to delete
// only the unused ones.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/media/presentation/media_delete_confirm.dart';
import 'package:foodbase_mobile/src/models/media.dart';

MediaUsagePlace product(String name, [String? id]) =>
    MediaUsagePlace(kind: 'PRODUCT', id: id ?? 'p-$name', name: name);

/// Pumps a button that opens the confirm and records what it returned.
class _Harness {
  List<String>? result;
  bool closed = false;

  Future<void> open(
    WidgetTester tester, {
    required List<String> ids,
    required MediaUsageLoader loadUsage,
    String? singleName,
    Size size = const Size(1280, 800),
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () async {
                result = await confirmMediaDelete(
                  context,
                  ids: ids,
                  loadUsage: loadUsage,
                  singleName: singleName,
                );
                closed = true;
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }
}

Future<Map<String, List<MediaUsagePlace>>> Function(List<String>) fixed(
        Map<String, List<MediaUsagePlace>> usage) =>
    (_) async => usage;

void main() {
  group('parseMediaUsage', () {
    test('decodes places per media id', () {
      final u = parseMediaUsage({
        'a': [
          {'kind': 'PRODUCT', 'id': 'p1', 'name': 'Guinness'},
          {'kind': 'STORE_LOGO', 'id': null, 'name': 'Store logo'},
        ],
        'b': <dynamic>[],
      });
      expect(u['a']!.map((p) => p.kind), ['PRODUCT', 'STORE_LOGO']);
      expect(u['a']!.first.name, 'Guinness');
      expect(u['a']![1].id, isNull);
      expect(u['b'], isEmpty);
    });

    test('tolerates a malformed body', () {
      expect(parseMediaUsage(null), isEmpty);
      expect(parseMediaUsage({'a': 'nope'})['a'], isEmpty);
    });
  });

  group('describeMediaUsage', () {
    test('groups by kind, shop-wide places first', () {
      final lines = describeMediaUsage([
        product('Guinness'),
        const MediaUsagePlace(kind: 'STORE_LOGO', name: 'Store logo'),
        const MediaUsagePlace(kind: 'MENU_TILE', id: 'm1', name: 'Hampers'),
        product('Malt'),
        const MediaUsagePlace(kind: 'SHOWCASE_BANNER', name: 'Showcase banner'),
      ]);
      expect(lines, [
        'Your store logo',
        'Your Showcase banner',
        'Online menu tile: Hampers',
        '2 products: Guinness, Malt',
      ]);
    });

    test('cuts a long list with "and N more"', () {
      final lines =
          describeMediaUsage([for (var i = 1; i <= 8; i++) product('P$i')]);
      expect(lines.single, '8 products: P1, P2, P3, P4, P5 and 3 more');
    });
  });

  group('confirm dialog', () {
    testWidgets('nothing in use: plain confirm, deletes everything',
        (tester) async {
      final h = _Harness();
      await h.open(tester,
          ids: ['a', 'b'], loadUsage: fixed({'a': [], 'b': []}));
      expect(find.text('Delete 2 images?'), findsOneWidget);
      expect(find.textContaining('None of them are used anywhere'),
          findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete 2'));
      await tester.pumpAndSettle();
      expect(h.result, ['a', 'b']);
    });

    testWidgets('some in use: names the products and offers unused only',
        (tester) async {
      final usage = {
        'a': [product('Guinness'), product('Malt')],
        'b': [const MediaUsagePlace(kind: 'STORE_LOGO', name: 'Store logo')],
        'c': <MediaUsagePlace>[],
      };
      final h = _Harness();
      await h.open(tester, ids: ['a', 'b', 'c'], loadUsage: fixed(usage));
      expect(find.text('2 of these 3 pictures are in use'), findsOneWidget);
      expect(find.text('2 products: Guinness, Malt'), findsOneWidget);
      expect(find.text('Your store logo'), findsOneWidget);
      expect(
          find.text('Products will show no photo until you choose a new one.'),
          findsOneWidget);
      expect(find.textContaining('The other 1 isn’t used anywhere'),
          findsOneWidget);

      await tester.tap(find.text('Delete only the 1 unused'));
      await tester.pumpAndSettle();
      expect(h.result, ['c']);
    });

    testWidgets('some in use: "Delete all" still deletes everything',
        (tester) async {
      final h = _Harness();
      await h.open(tester,
          ids: ['a', 'c'],
          loadUsage: fixed({
            'a': [product('Guinness')],
            'c': [],
          }));
      await tester.tap(find.text('Delete all 2'));
      await tester.pumpAndSettle();
      expect(h.result, ['a', 'c']);
    });

    testWidgets('a place shared by two pictures is listed once',
        (tester) async {
      final h = _Harness();
      await h.open(tester,
          ids: ['a', 'b'],
          loadUsage: fixed({
            'a': [product('Guinness', 'p1')],
            'b': [product('Guinness', 'p1')],
          }));
      expect(find.text('1 product: Guinness'), findsOneWidget);
      expect(find.text('Delete all 2 anyway'), findsOneWidget);
    });

    testWidgets('single picture in use: says so and needs "Delete anyway"',
        (tester) async {
      final h = _Harness();
      await h.open(tester,
          ids: ['a'],
          singleName: 'guinness.jpg',
          loadUsage: fixed({
            'a': [product('Guinness')],
          }));
      expect(find.text('Delete "guinness.jpg"?'), findsOneWidget);
      expect(find.text('This picture is in use'), findsOneWidget);
      expect(find.text('1 product: Guinness'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Delete'), findsNothing);
      await tester.tap(find.text('Delete anyway'));
      await tester.pumpAndSettle();
      expect(h.result, ['a']);
    });

    testWidgets('delete is disabled while the check is running',
        (tester) async {
      final pending = Completer<Map<String, List<MediaUsagePlace>>>();
      final h = _Harness();
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                h.result = await confirmMediaDelete(context,
                    ids: ['a'], loadUsage: (_) => pending.future);
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Checking where it is used…'), findsOneWidget);
      final btn =
          tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Delete'));
      expect(btn.onPressed, isNull);

      pending.complete({'a': []});
      await tester.pumpAndSettle();
      expect(find.textContaining('isn’t used anywhere'), findsOneWidget);
    });

    testWidgets('a failed check says so, can retry, and never blocks a delete',
        (tester) async {
      var calls = 0;
      Future<Map<String, List<MediaUsagePlace>>> flaky(List<String> _) async {
        calls++;
        if (calls == 1) throw Exception('offline');
        return {
          'a': [product('Guinness')],
        };
      }

      final h = _Harness();
      await h.open(tester, ids: ['a'], loadUsage: flaky);
      expect(find.text('Couldn’t check where it is used'), findsOneWidget);
      expect(find.text('Delete anyway'), findsOneWidget);

      await tester.tap(find.text('Check again'));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('1 product: Guinness'), findsOneWidget);
    });

    testWidgets('a failed check: "Delete anyway" deletes everything',
        (tester) async {
      final h = _Harness();
      await h.open(tester,
          ids: ['a', 'b'], loadUsage: (_) async => throw Exception('500'));
      await tester.tap(find.text('Delete anyway'));
      await tester.pumpAndSettle();
      expect(h.result, ['a', 'b']);
    });

    testWidgets('cancel returns null', (tester) async {
      final h = _Harness();
      await h.open(tester,
          ids: ['a'], loadUsage: fixed({
            'a': [product('Guinness')],
          }));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.closed, isTrue);
      expect(h.result, isNull);
    });

    for (final size in const [Size(360, 640), Size(1280, 800)]) {
      testWidgets('a long warning fits at ${size.width.toInt()} px',
          (tester) async {
        final everything = [
          const MediaUsagePlace(kind: 'STORE_LOGO', name: 'Store logo'),
          const MediaUsagePlace(
              kind: 'STOREFRONT_BACKGROUND', name: 'Online store background'),
          const MediaUsagePlace(kind: 'SHOWCASE_BANNER', name: 'Showcase banner'),
          for (var i = 0; i < 4; i++)
            MediaUsagePlace(kind: 'MENU_TILE', id: 'm$i', name: 'Main menu $i'),
          for (var i = 0; i < 40; i++)
            product('Kokonte & Groundnut / Palmnut Soup $i'),
          const MediaUsagePlace(
              kind: 'GIFT_PACKAGE', id: 'g1', name: 'Christmas hamper'),
          const MediaUsagePlace(kind: 'BRANCH_LOGO', id: 'b1', name: 'Osu'),
        ];
        final usage = <String, List<MediaUsagePlace>>{
          for (var i = 0; i < 55; i++) 'm$i': i < 51 ? everything : [],
        };
        final h = _Harness();
        await h.open(tester,
            ids: usage.keys.toList(), loadUsage: fixed(usage), size: size);
        expect(tester.takeException(), isNull);
        expect(find.text('51 of these 55 pictures are in use'), findsOneWidget);
        expect(find.text('Delete only the 4 unused'), findsOneWidget);
        await tester.tap(find.text('Delete only the 4 unused'));
        await tester.pumpAndSettle();
        expect(h.result, ['m51', 'm52', 'm53', 'm54']);
      });
    }
  });
}
