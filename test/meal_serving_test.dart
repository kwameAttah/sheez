import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/network/api_exception.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_programmes_models.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_programmes_repository.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_serving.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/presentation/serving_page.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/shell/presentation/nav_destinations.dart';
import 'package:foodbase_mobile/src/models/enums.dart';
import 'package:go_router/go_router.dart';

// Meal programmes, step 3: the serving list and the queue that keeps a
// check-in through an internet drop. The promise under test: a tap on Serve is
// never lost, never counted twice, and a refusal is never hidden.

final _now = DateTime(2027, 1, 13, 12, 0);
const _date = '2027-01-13';

Map<String, dynamic> _programme({String status = 'ACTIVE', List<int>? weekdays}) => {
      if (weekdays != null) 'weekdays': weekdays,
      'id': 'p1',
      'institutionId': 'i1',
      'institutionName': 'Bright Future School',
      'institutionType': 'SCHOOL',
      'name': 'Term 1 lunch',
      'status': status,
      'startDate': '2027-01-11',
      'slots': [
        {'id': 's1', 'name': 'Lunch', 'prices': [{'effectiveFrom': '2027-01-11', 'priceCents': 2500}], 'currentPriceCents': 2500},
        {'id': 's2', 'name': 'Snack', 'prices': [{'effectiveFrom': '2027-01-11', 'priceCents': 800}], 'currentPriceCents': 800},
      ],
      'payer': 'GUARDIAN',
      'checklist': {'ready': true, 'activeMembers': 3, 'items': []},
    };

ServeRegister _register() => ServeRegister.fromJson({
      'date': _date,
      'slot': {'id': 's1', 'name': 'Lunch', 'priceCents': 2500},
      'guardianPays': true,
      'groups': ['Class 2', 'Class 4'],
      'rows': [
        {'memberId': 'kojo', 'name': 'Kojo Owusu', 'group': 'Class 2', 'advanceCents': 0, 'arrearsCents': 2500, 'funding': 'NO_FUNDS', 'served': null},
        {'memberId': 'ama', 'name': 'Ama Owusu', 'group': 'Class 4', 'advanceCents': 5000, 'arrearsCents': 0, 'funding': 'COVERED', 'served': null},
        {
          'memberId': 'efua',
          'name': 'Efua Mensah',
          'group': 'Class 4',
          'advanceCents': 0,
          'arrearsCents': 1500,
          'funding': 'NO_FUNDS',
          'served': {'id': 'p1__efua__2027-01-13__s1', 'at': '2027-01-13T12:05:00.000Z', 'by': 'Akosua', 'appliedAdvanceCents': 1000, 'arrearsCents': 1500},
        },
      ],
      'totals': {'eligible': 3, 'served': 1, 'paidAndAte': 0, 'unpaidAndAte': 1, 'paidAndAbsent': 1, 'noPaymentNoMeal': 1},
    });

class _FakeServing implements MealServingRepository {
  final batches = <List<ServeEvent>>[];
  final reversed = <String, String>{};

  /// What the server says next time: 'ok', 'offline', 'refuse', 'forbidden'.
  String mode = 'ok';

  @override
  Future<Map<String, ({String outcome, String? message})>> serveBatch(String programmeId, List<ServeEvent> events) async {
    batches.add(events);
    if (mode == 'offline') throw ApiException('No connection', isNetworkError: true);
    if (mode == 'forbidden') throw ApiException('Insufficient permissions', statusCode: 403);
    return {
      for (final e in events)
        e.clientEventId: mode == 'refuse'
            ? (outcome: 'REFUSED', message: '${e.memberName} is marked as left. Bring them back before serving.')
            : (outcome: 'SERVED', message: null),
    };
  }

  @override
  Future<void> reverse(String servingId, String reason) async => reversed[servingId] = reason;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProviderContainer _container(_FakeServing repo, MemoryServeQueueStore store) {
  final c = ProviderContainer(overrides: [
    mealServingRepositoryProvider.overrideWithValue(repo),
    serveQueueStoreProvider.overrideWithValue(store),
  ]);
  addTearDown(c.dispose);
  return c;
}

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 20));

Future<void> _add(ProviderContainer c, {String member = 'ama', String name = 'Ama Owusu', String slot = 's1'}) =>
    c.read(serveQueueProvider.notifier).add(programmeId: 'p1', memberId: member, memberName: name, date: _date, slotId: slot);

class _FakeProgrammes implements MealProgrammesRepository {
  final saved = <Map<String, dynamic>>[];

  @override
  Future<MpProgramme> updateProgramme(String id, Map<String, dynamic> body) async {
    saved.add(body);
    return MpProgramme.fromJson({..._programme(), ...body});
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _app(_FakeServing repo, MemoryServeQueueStore store,
    {required Set<String> keys, String status = 'ACTIVE', List<int>? weekdays, _FakeProgrammes? programmes}) {
  final router = GoRouter(
    initialLocation: '/meal-serving/p1',
    routes: [
      GoRoute(path: '/meal-serving', builder: (_, __) => const ServeHomePage()),
      GoRoute(path: '/meal-serving/:id', builder: (_, s) => ServingPage(programmeId: s.pathParameters['id']!, now: _now)),
    ],
  );
  return ProviderScope(
    overrides: [
      permissionsProvider.overrideWithValue(Permissions(isAdmin: false, keys: keys)),
      mealServingRepositoryProvider.overrideWithValue(repo),
      serveQueueStoreProvider.overrideWithValue(store),
      if (programmes != null) mealProgrammesRepositoryProvider.overrideWithValue(programmes),
      mpProgrammeProvider('p1').overrideWith((ref) async => MpProgramme.fromJson(_programme(status: status, weekdays: weekdays))),
      mpInstitutionsProvider.overrideWith((ref) async => [
            MpInstitution.fromJson({
              'id': 'i1',
              'name': 'Bright Future School',
              'type': 'SCHOOL',
              'programmes': [_programme(), {..._programme(status: 'DRAFT'), 'id': 'p2', 'name': 'Term 2 draft'}],
            }),
          ]),
      serveRegisterProvider('p1|$_date|s1').overrideWith((ref) async => _register()),
    ],
    child: MaterialApp.router(routerConfig: router),
  );
}

Future<void> _size(WidgetTester t, double w, double h) async {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

const _serve = {'meal_programmes.serve'};

void main() {
  group('servingDayProblem (the server\'s day rules, in words)', () {
    MpProgramme prog({List<int> weekdays = const [1, 2, 3, 4, 5], String start = '2027-01-11', String? end}) =>
        MpProgramme.fromJson({..._programme(weekdays: weekdays), 'startDate': start, if (end != null) 'endDate': end});
    test('a weekday it serves is fine', () => expect(servingDayProblem(prog(), '2027-01-13', today: '2027-01-13'), isNull));
    test('a Sunday is not a serving day', () {
      expect(servingDayProblem(prog(), '2027-01-17', today: '2027-01-17'), startsWith('Sunday is not a serving day'));
    });
    test('a day not yet come is refused', () {
      expect(servingDayProblem(prog(), '2027-01-14', today: '2027-01-13'), contains('not come yet'));
    });
    test('before the start and after the end are refused', () {
      expect(servingDayProblem(prog(start: '2027-01-12'), '2027-01-11', today: '2027-01-13'), contains('starts on 2027-01-12'));
      expect(servingDayProblem(prog(end: '2027-01-12'), '2027-01-13', today: '2027-01-13'), contains('ended on 2027-01-12'));
    });
    test('a Saturday programme serves on a Saturday', () {
      expect(servingDayProblem(prog(weekdays: const [6]), '2027-01-16', today: '2027-01-16'), isNull);
    });
  });


  group('the check-in queue', () {
    test('a check-in is saved to the device first, then sent and cleared', () async {
      final repo = _FakeServing();
      final store = MemoryServeQueueStore();
      final c = _container(repo, store);
      c.read(serveQueueProvider);
      await _settle();
      await _add(c);
      expect(store.events.length, 1, reason: 'on the device before any network call finishes');
      await _settle();
      expect(repo.batches.single.single.memberId, 'ama');
      expect(c.read(serveQueueProvider), isEmpty);
      expect(store.events, isEmpty);
    });

    test('offline: it waits, survives a restart, and is sent once the network is back', () async {
      final repo = _FakeServing()..mode = 'offline';
      final store = MemoryServeQueueStore();
      final c = _container(repo, store);
      c.read(serveQueueProvider);
      await _settle();
      await _add(c);
      await _settle();
      expect(c.read(serveQueueProvider).single.failed, isFalse);
      expect(store.events.length, 1);
      final firstId = store.events.single.clientEventId;

      // The tablet is reloaded: a new app, the same storage.
      final c2 = _container(repo, store);
      c2.read(serveQueueProvider);
      await _settle();
      expect(c2.read(serveQueueProvider).single.clientEventId, firstId, reason: 'the same event, same id');

      repo.mode = 'ok';
      expect(await c2.read(serveQueueProvider.notifier).flush(), isTrue);
      expect(c2.read(serveQueueProvider), isEmpty);
      expect(repo.batches.last.single.clientEventId, firstId, reason: 'resent under its original id, so the server can spot a repeat');
    });

    test('tapping twice makes one check-in', () async {
      final repo = _FakeServing()..mode = 'offline';
      final c = _container(repo, MemoryServeQueueStore());
      c.read(serveQueueProvider);
      await _settle();
      await _add(c);
      await _add(c);
      expect(c.read(serveQueueProvider).length, 1);
      await _add(c, slot: 's2');
      expect(c.read(serveQueueProvider).length, 2, reason: 'a different meal slot is a different meal');
    });

    test('a refusal is kept, with its reason, until dismissed', () async {
      final repo = _FakeServing()..mode = 'refuse';
      final store = MemoryServeQueueStore();
      final c = _container(repo, store);
      c.read(serveQueueProvider);
      await _settle();
      await _add(c, member: 'yaw', name: 'Yaw Boateng');
      await _settle();
      final e = c.read(serveQueueProvider).single;
      expect(e.failed, isTrue);
      expect(e.message, contains('marked as left'));
      expect(store.events.single.failed, isTrue, reason: 'still there after a reload');
      final sent = repo.batches.length;
      await c.read(serveQueueProvider.notifier).flush();
      expect(repo.batches.length, sent, reason: 'a refused check-in is not resent for ever');
      await c.read(serveQueueProvider.notifier).dismiss(e.clientEventId);
      expect(c.read(serveQueueProvider), isEmpty);
    });

    test('losing access marks them, rather than retrying in silence', () async {
      final repo = _FakeServing()..mode = 'forbidden';
      final c = _container(repo, MemoryServeQueueStore());
      c.read(serveQueueProvider);
      await _settle();
      await _add(c);
      await _settle();
      expect(c.read(serveQueueProvider).single.failed, isTrue);
      expect(c.read(serveQueueProvider).single.message, 'Insufficient permissions');
    });
  });

  group('the serving list', () {
    for (final width in [360.0, 1024.0]) {
      testWidgets('shows everyone, how they stand, and who is served, at ${width.toInt()} px', (t) async {
        await _size(t, width, 800);
        await t.pumpWidget(_app(_FakeServing(), MemoryServeQueueStore(), keys: _serve));
        await t.pumpAndSettle();

        // The header holds what serving needs; the rest opens under the day button.
        expect(find.text('To serve (2)'), findsOneWidget);
        expect(find.textContaining('Today'), findsOneWidget);
        expect(find.text('1 of 3 served'), findsNothing);
        expect(find.byKey(const Key('serve-search')), findsNothing);
        await t.tap(find.byKey(const Key('serve-more')));
        await t.pumpAndSettle();
        expect(find.byKey(const Key('serve-day')), findsOneWidget);
        expect(find.text('1 of 3 served'), findsOneWidget);
        expect(find.text('1 ate unpaid'), findsOneWidget);
        expect(find.byKey(const Key('serve-search')), findsOneWidget);
        expect(find.text('Owes GH₵ 25.00'), findsOneWidget);
        expect(find.text('Credit GH₵ 50.00'), findsOneWidget);
        expect(find.byKey(const Key('serve-btn-ama')), findsOneWidget);
        expect(find.byKey(const Key('serve-btn-efua')), findsNothing, reason: 'already served');
        expect(find.textContaining('unpaid'), findsWidgets);
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('pressing Serve records the meal and shows it at once', (t) async {
      await _size(t, 1024, 800);
      final repo = _FakeServing();
      await t.pumpWidget(_app(repo, MemoryServeQueueStore(), keys: _serve));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-btn-kojo')));
      await t.pumpAndSettle();
      expect(repo.batches.single.single.memberId, 'kojo');
      expect(repo.batches.single.single.date, _date);
      expect(repo.batches.single.single.slotId, 's1');
    });

    testWidgets('offline: the meal is kept on the device and the screen says so', (t) async {
      await _size(t, 1024, 800);
      final repo = _FakeServing()..mode = 'offline';
      final store = MemoryServeQueueStore();
      await t.pumpWidget(_app(repo, store, keys: _serve));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-btn-ama')));
      await t.pumpAndSettle();
      expect(find.text('1 meal saved on this device, waiting to send'), findsOneWidget);
      expect(find.text('Served (2)'), findsOneWidget, reason: 'the count includes the one still waiting');
      await t.tap(find.byKey(const Key('serve-filter-served')));
      await t.pumpAndSettle();
      expect(find.text('Saved'), findsOneWidget);
      expect(store.events.length, 1);

      repo.mode = 'ok';
      await t.tap(find.text('Send now'));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-sync-strip')), findsNothing);
      expect(store.events, isEmpty);
    });

    testWidgets('a refused meal is shown with its reason until acknowledged', (t) async {
      await _size(t, 1024, 800);
      final repo = _FakeServing()..mode = 'refuse';
      await t.pumpWidget(_app(repo, MemoryServeQueueStore(), keys: _serve));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-btn-ama')));
      await t.pumpAndSettle();
      expect(find.textContaining('Ama Owusu ($_date) was not recorded: Ama Owusu is marked as left'), findsOneWidget);
      expect(find.byKey(const Key('serve-btn-ama')), findsOneWidget, reason: 'not shown as served');
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-sync-strip')), findsNothing);
    });

    testWidgets('someone who can only look cannot serve or undo', (t) async {
      await _size(t, 1024, 800);
      final repo = _FakeServing();
      await t.pumpWidget(_app(repo, MemoryServeQueueStore(), keys: {'meal_programmes.view'}));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-btn-ama')), findsNothing);
      expect(find.text('Not served'), findsNWidgets(2));
      await t.tap(find.byKey(const Key('serve-filter-served')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-done-efua')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-reverse-reason')), findsNothing);
    });

    testWidgets('the person serving cannot undo a meal', (t) async {
      await _size(t, 1024, 800);
      await t.pumpWidget(_app(_FakeServing(), MemoryServeQueueStore(), keys: _serve));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-filter-served')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-done-efua')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-reverse-reason')), findsNothing);
    });

    testWidgets('a manager can undo a meal, with a reason', (t) async {
      await _size(t, 1024, 800);
      final repo = _FakeServing();
      await t.pumpWidget(_app(repo, MemoryServeQueueStore(), keys: {'meal_programmes.serve', 'meal_programmes.manage'}));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-filter-served')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-done-efua')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-reverse-confirm')));
      await t.pumpAndSettle();
      expect(repo.reversed, isEmpty, reason: 'no reason, no reversal');
      await t.enterText(find.byKey(const Key('serve-reverse-reason')), 'Tapped the wrong child');
      await t.tap(find.byKey(const Key('serve-reverse-confirm')));
      await t.pumpAndSettle();
      expect(repo.reversed['p1__efua__2027-01-13__s1'], 'Tapped the wrong child');
    });

    testWidgets('a person served leaves the list of people to serve', (t) async {
      await _size(t, 1024, 800);
      await t.pumpWidget(_app(_FakeServing(), MemoryServeQueueStore(), keys: _serve));
      await t.pumpAndSettle();
      expect(find.text('To serve (2)'), findsOneWidget);
      expect(find.text('Served (1)'), findsOneWidget);
      expect(find.byKey(const Key('serve-row-efua')), findsNothing, reason: 'already served: not in the queue');
      await t.tap(find.byKey(const Key('serve-btn-kojo')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-row-kojo')), findsNothing);
      expect(find.text('To serve (1)'), findsOneWidget);
      expect(find.text('Served (2)'), findsOneWidget);
      await t.tap(find.byKey(const Key('serve-filter-served')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-row-kojo')), findsOneWidget);
      expect(find.byKey(const Key('serve-row-efua')), findsOneWidget);
      expect(find.byKey(const Key('serve-btn-ama')), findsNothing, reason: 'Ama is still to serve');
    });

    testWidgets('everyone served says so', (t) async {
      await _size(t, 1024, 800);
      await t.pumpWidget(_app(_FakeServing(), MemoryServeQueueStore(), keys: _serve));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-btn-kojo')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-btn-ama')));
      await t.pumpAndSettle();
      expect(find.text('Everyone has been served.'), findsOneWidget);
    });

    testWidgets('a day the programme does not serve greys out Serve and says why', (t) async {
      await _size(t, 1024, 800);
      final repo = _FakeServing();
      // The programme serves Mondays and Tuesdays; "today" in this test is a Wednesday.
      await t.pumpWidget(_app(repo, MemoryServeQueueStore(), keys: _serve, weekdays: const [1, 2]));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-not-a-day')), findsOneWidget);
      expect(find.textContaining('Wednesday is not a serving day'), findsOneWidget);
      expect(find.byKey(const Key('serve-pick-day')), findsOneWidget);
      expect(find.byKey(const Key('serve-change-days')), findsNothing, reason: 'the person serving cannot change the rules');
      final serve = find.byKey(const Key('serve-btn-ama'));
      expect(serve, findsOneWidget, reason: 'the list looks the same every day');
      expect(t.widget<FilledButton>(serve).onPressed, isNull);
      await t.tap(serve, warnIfMissed: false);
      await t.pumpAndSettle();
      expect(repo.batches, isEmpty);
      expect(find.text('Not served'), findsNothing);
    });

    testWidgets('a manager adds the day from the serving list', (t) async {
      await _size(t, 1024, 800);
      final programmes = _FakeProgrammes();
      await t.pumpWidget(_app(_FakeServing(), MemoryServeQueueStore(),
          keys: {'meal_programmes.serve', 'meal_programmes.manage'}, weekdays: const [1, 2], programmes: programmes));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-change-days')));
      await t.pumpAndSettle();
      expect(find.text('Meals and rules'), findsOneWidget);
      await t.tap(find.widgetWithText(FilterChip, 'Wed'));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Save'));
      await t.pumpAndSettle();
      expect(programmes.saved.single['weekdays'], [1, 2, 3]);
    });

    testWidgets('a search in use stays in view when the section closes', (t) async {
      await _size(t, 360, 800);
      await t.pumpWidget(_app(_FakeServing(), MemoryServeQueueStore(), keys: _serve));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-more')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('serve-search')), 'kojo');
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-more')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-more-panel')), findsNothing);
      expect(find.byKey(const Key('serve-search')), findsOneWidget);
      expect(find.byKey(const Key('serve-row-ama')), findsNothing);
      await t.tap(find.byKey(const Key('serve-search-clear')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-search')), findsNothing);
      expect(find.byKey(const Key('serve-row-ama')), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('the header button names the day and the meal', (t) async {
      await _size(t, 360, 800);
      await t.pumpWidget(_app(_FakeServing(), MemoryServeQueueStore(), keys: _serve));
      await t.pumpAndSettle();
      // Two meals in this programme: even a phone names the meal.
      expect(find.text('Today · Lunch'), findsOneWidget);
    });

    testWidgets('a programme that is not live cannot be served', (t) async {
      await _size(t, 1024, 800);
      await t.pumpWidget(_app(_FakeServing(), MemoryServeQueueStore(), keys: _serve, status: 'DRAFT'));
      await t.pumpAndSettle();
      expect(find.text('This programme is not live yet'), findsOneWidget);
    });

    testWidgets('the entry page lists live programmes only', (t) async {
      await _size(t, 1024, 800);
      await t.pumpWidget(_app(_FakeServing(), MemoryServeQueueStore(), keys: _serve));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Back to programmes'));
      await t.pumpAndSettle();
      expect(find.text('Term 1 lunch'), findsOneWidget);
      expect(find.text('Term 2 draft'), findsNothing);
    });
  });

  test('"Serve meals" shows for the serve permission alone, and only with the feature', () {
    bool shown(String path, Set<String> keys, Set<String> hidden) =>
        allDestinationsFor(UserRole.cashier, keys, hiddenPaths: hidden).any((d) => d.path == path);
    expect(shown('/meal-serving', _serve, const {}), isTrue);
    expect(shown('/meal-programmes', _serve, const {}), isFalse, reason: 'the register stays hidden from the serving line');
    expect(shown('/meal-serving', _serve, kMealProgrammesPaths), isFalse, reason: 'feature off');
  });
}
