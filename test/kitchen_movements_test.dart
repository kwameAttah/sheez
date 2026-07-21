// Kitchen → Movements ledger rendering.
//
// Regression guard for a real bug shipped in 1.0.78: the movement card used a
// Row with CrossAxisAlignment.stretch to draw its left status stripe. Inside a
// ListView the cross axis is unbounded, so stretch had no height to stretch to
// and every card collapsed to nothing — the tab showed its summary pills and a
// day header above a blank space. `dart analyze` cannot catch that; only
// rendering the card inside an unbounded ListView does.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:foodbase_mobile/src/features/kitchen/data/kitchen_repository.dart';
import 'package:foodbase_mobile/src/features/kitchen/presentation/tabs/movements_tab.dart';
import 'package:foodbase_mobile/src/models/kitchen.dart';

final _used = KitchenMovement(
  id: 'used-1',
  type: MovementType.used,
  at: DateTime(2026, 7, 20, 21, 16, 41),
  reference: '#468096',
  source: 'ONLINE',
  title: 'Assorted Fried Rice (Medium) x1',
  lines: const [
    MovementLine(name: 'Chicken', needed: 1, taken: 0, short: 1),
    MovementLine(name: 'Sausage', needed: 2, taken: 2, short: 0),
  ],
  shortCount: 1,
  reversed: false,
);

final _received = KitchenMovement(
  id: 'recv-1',
  type: MovementType.received,
  at: DateTime(2026, 7, 4, 9, 34, 33),
  reference: 'Opening stock (demo)',
  source: null,
  title: '2 ingredients received',
  lines: const [
    MovementLine(name: 'Chicken', quantity: 20, unit: 'PCS'),
    MovementLine(name: 'Rice', quantity: 25, unit: 'KG'),
  ],
  shortCount: 0,
  reversed: false,
);

class _StubMovements extends MovementsNotifier {
  _StubMovements(this.feed);
  final MovementsFeed feed;
  int loadMoreCalls = 0;

  @override
  Future<MovementsFeed> build() async => feed;

  @override
  Future<void> loadMore() async => loadMoreCalls++;
}

Widget _harness(List<KitchenMovement> rows, {bool hasMore = false, _StubMovements? stub}) {
  final notifier =
      stub ?? _StubMovements(MovementsFeed(items: rows, hasMore: hasMore));
  return ProviderScope(
    overrides: [kitchenMovementsProvider.overrideWith(() => notifier)],
    child: const MaterialApp(home: Scaffold(body: MovementsTab())),
  );
}

void main() {
  group('MovementsTab', () {
    testWidgets('renders each movement card inside the unbounded ListView',
        (tester) async {
      await tester.pumpWidget(_harness([_used, _received]));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);

      // The cards themselves — the part that silently collapsed.
      expect(find.text('Assorted Fried Rice (Medium) x1'), findsOneWidget);
      expect(find.text('2 ingredients received'), findsOneWidget);

      // and they occupy real space rather than zero height.
      expect(
        tester.getSize(find.text('Assorted Fried Rice (Medium) x1')).height,
        greaterThan(0),
      );

      // Day headers, summary pills and the shortfall badge.
      expect(find.text('Monday, 20 July 2026'), findsOneWidget);
      expect(find.text('1 sold'), findsOneWidget);
      expect(find.text('1 received'), findsOneWidget);
      expect(find.textContaining('came up short'), findsOneWidget);
      expect(find.textContaining('1 short'), findsOneWidget);
    });

    testWidgets('expanding a sale shows its needed/taken/short breakdown',
        (tester) async {
      await tester.pumpWidget(_harness([_used]));
      await tester.pumpAndSettle();

      // Collapsed: the per-ingredient lines are not built yet.
      expect(find.text('Chicken'), findsNothing);

      await tester.tap(find.text('Assorted Fried Rice (Medium) x1'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Chicken'), findsOneWidget);
      expect(find.text('Sausage'), findsOneWidget);
      expect(find.text('NEEDED'), findsOneWidget);
      expect(find.text('SHORT'), findsOneWidget);
      // The sale still completed — that reassurance matters on this screen.
      expect(find.textContaining('still went through'), findsOneWidget);
    });

    testWidgets('opens on Today', (tester) async {
      await tester.pumpWidget(_harness([_used]));
      await tester.pumpAndSettle();

      final today =
          tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Today'));
      expect(today.selected, isTrue);
      for (final other in ['7 days', '30 days', '3 months']) {
        expect(
          tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, other)).selected,
          isFalse,
          reason: '$other must not also be selected',
        );
      }
    });

    testWidgets('empty Today offers the wider range instead of a dead end',
        (tester) async {
      await tester.pumpWidget(_harness(const []));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Nothing moved today yet'), findsOneWidget);
      expect(find.text('Show the last 7 days'), findsOneWidget);
    });

    testWidgets('a full page offers Load older movements', (tester) async {
      final stub = _StubMovements(
        MovementsFeed(items: [_used, _received], hasMore: true),
      );
      await tester.pumpWidget(_harness(const [], stub: stub));
      await tester.pumpAndSettle();

      // Counts describe only what is loaded — say so while more is pending.
      expect(find.textContaining('loaded so far'), findsOneWidget);

      await tester.tap(find.text('Load older movements'));
      await tester.pumpAndSettle();

      expect(stub.loadMoreCalls, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a final page has no Load more control', (tester) async {
      await tester.pumpWidget(_harness([_used]));
      await tester.pumpAndSettle();

      expect(find.text('Load older movements'), findsNothing);
      expect(find.textContaining('loaded so far'), findsNothing);
    });
  });

  group('MovementRange', () {
    test('today starts at local midnight, not 24 hours ago', () {
      final now = DateTime(2026, 7, 21, 3, 7);
      expect(
        MovementRange.today.startFrom(now),
        DateTime(2026, 7, 21),
      );
    });

    test('the other ranges look back from now', () {
      final now = DateTime(2026, 7, 21, 3, 7);
      expect(MovementRange.week.startFrom(now), DateTime(2026, 7, 14, 3, 7));
      expect(MovementRange.month.startFrom(now), DateTime(2026, 6, 21, 3, 7));
      expect(MovementRange.quarter.startFrom(now), DateTime(2026, 4, 22, 3, 7));
    });
  });
}
