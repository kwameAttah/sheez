import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheez_app/src/core/network/api_exception.dart';
import 'package:sheez_app/src/features/meal_programmes/data/meal_checkin.dart';
import 'package:sheez_app/src/features/meal_programmes/data/meal_programmes_models.dart';
import 'package:sheez_app/src/features/meal_programmes/data/meal_programmes_repository.dart';
import 'package:sheez_app/src/features/meal_programmes/data/meal_serving.dart';
import 'package:sheez_app/src/features/meal_programmes/presentation/check_in_pages.dart';
import 'package:sheez_app/src/features/meal_programmes/presentation/qr_cards_page.dart';
import 'package:sheez_app/src/features/meal_programmes/presentation/serving_page.dart';
import 'package:sheez_app/src/features/roles/data/roles_repository.dart';
import 'package:sheez_app/src/features/shell/presentation/nav_destinations.dart';

// Meal check-in methods in the app: the store's choice, and what the serving
// screen does under each. The promises under test: a scan is matched on the
// device and goes through the same queue as a tap (so it works offline and is
// never a second meal); an unrecognised scan is said in words and the name list
// is still there; and nobody is refused a meal for want of a photo.

final _now = DateTime(2027, 1, 13, 12, 0);
const _date = '2027-01-13';

Map<String, dynamic> _programme() => {
      'id': 'p1',
      'institutionId': 'i1',
      'institutionName': 'Bright Future School',
      'institutionType': 'SCHOOL',
      'name': 'Term 1 lunch',
      'status': 'ACTIVE',
      'startDate': '2027-01-11',
      'slots': [
        {'id': 's1', 'name': 'Lunch', 'prices': [{'effectiveFrom': '2027-01-11', 'priceCents': 2500}], 'currentPriceCents': 2500},
      ],
      'payer': 'GUARDIAN',
      'checklist': {'ready': true, 'activeMembers': 3, 'items': []},
    };

Map<String, dynamic> _registerJson() => {
      'date': _date,
      'slot': {'id': 's1', 'name': 'Lunch', 'priceCents': 2500},
      'guardianPays': true,
      'groups': ['Class 4'],
      'rows': [
        {'memberId': 'ama', 'name': 'Ama Owusu', 'group': 'Class 4', 'advanceCents': 5000, 'funding': 'COVERED', 'served': null, 'codes': ['FBMAMA2345', '00492231'], 'hasPhoto': true},
        {'memberId': 'kojo', 'name': 'Kojo Owusu', 'group': 'Class 4', 'funding': 'NO_FUNDS', 'served': null, 'codes': ['FBMKOJO678'], 'hasPhoto': false},
        {
          'memberId': 'efua',
          'name': 'Efua Mensah',
          'group': 'Class 4',
          'funding': 'NO_FUNDS',
          'codes': ['FBMEFUA999'],
          'served': {'id': 'x', 'at': '2027-01-13T12:05:00.000Z', 'by': 'Akosua', 'appliedAdvanceCents': 0, 'arrearsCents': 2500},
        },
      ],
      'totals': {'eligible': 3, 'served': 1},
    };

ServeRegister _register() => ServeRegister.fromJson(_registerJson());

class _FakeServing implements MealServingRepository {
  final served = <String>[];
  bool offline = false;

  @override
  Future<Map<String, ({String outcome, String? message})>> serveBatch(String programmeId, List<ServeEvent> events) async {
    if (offline) throw ApiException('No connection', isNetworkError: true);
    served.addAll(events.map((e) => e.memberId));
    return {for (final e in events) e.clientEventId: (outcome: 'SERVED', message: null)};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCheckIn implements MealCheckInRepository {
  CheckInMethod current = CheckInMethod.list;
  final added = <String>[];

  @override
  Future<CheckInMethod> method() async => current;
  @override
  Future<void> setMethod(CheckInMethod m) async => current = m;
  @override
  Future<Uint8List> photo(String memberId) async => Uint8List(0);
  @override
  Future<List<CheckInDevice>> devices() async => const [CheckInDevice(id: 'd1', name: 'Canteen door', programmeName: 'Term 1 lunch')];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _size(WidgetTester t, double w) async {
  t.view.physicalSize = Size(w, 1400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
}

Widget _serving(_FakeServing repo, MemoryServeQueueStore store, CheckInMethod method, {bool motion = false}) => ProviderScope(
      overrides: [
        permissionsProvider.overrideWithValue(const Permissions(isAdmin: false, keys: {'meal_programmes.serve'})),
        mealServingRepositoryProvider.overrideWithValue(repo),
        serveQueueStoreProvider.overrideWithValue(store),
        mealCheckInRepositoryProvider.overrideWithValue(_FakeCheckIn()..current = method),
        mpProgrammeProvider('p1').overrideWith((ref) async => MpProgramme.fromJson(_programme())),
        serveRegisterProvider('p1|$_date|s1').overrideWith((ref) async => _register()),
      ],
      child: MaterialApp(
        // The card station's rings never stop while it listens, so the tests
        // run with reduced motion unless they are about the rings.
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: !motion), child: child!),
        home: ServingPage(programmeId: 'p1', now: _now),
      ),
    );

Widget _settings(_FakeCheckIn repo, {required Set<String> keys}) => ProviderScope(
      overrides: [
        permissionsProvider.overrideWithValue(Permissions(isAdmin: false, keys: keys)),
        mealCheckInRepositoryProvider.overrideWithValue(repo),
        mpInstitutionsProvider.overrideWith((ref) async => const <MpInstitution>[]),
      ],
      child: const MaterialApp(home: CheckInSettingsPage()),
    );

Future<void> _scan(WidgetTester t, String code) async {
  await t.enterText(find.byKey(const Key('serve-scan')), code);
  await t.testTextInput.receiveAction(TextInputAction.done);
  await t.pumpAndSettle();
}

void main() {
  group('reading a code', () {
    test('spaces, dashes and case do not matter', () => expect(checkInCodeKey(' 0049-2231\n'), '00492231'));
    test('a code inside a link is its last part', () => expect(checkInCodeKey('https://x.example/c/fbmama2345'), 'FBMAMA2345'));
    test('an unknown method reads as the name list', () {
      expect(CheckInMethod.fromWire('TELEPATHY'), CheckInMethod.list);
      expect(CheckInMethod.fromWire(null), CheckInMethod.list);
      expect(CheckInMethod.fromWire('CARD'), CheckInMethod.card);
    });
  });

  group('the name list (the default)', () {
    testWidgets('has no scan field and serves on a tap', (t) async {
      final repo = _FakeServing();
      await t.pumpWidget(_serving(repo, MemoryServeQueueStore(), CheckInMethod.list));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-scan')), findsNothing);
      expect(find.byKey(const Key('serve-terminal-note')), findsNothing);
      expect(find.text('Ama Owusu'), findsOneWidget);
    });
  });

  for (final method in [CheckInMethod.qr, CheckInMethod.card]) {
    group('scanning (${method.label})', () {
      for (final width in [360.0, 1024.0]) {
        testWidgets('lays out at $width px with the list still there', (t) async {
          await _size(t, width);
          await t.pumpWidget(_serving(_FakeServing(), MemoryServeQueueStore(), method));
          await t.pumpAndSettle();
          expect(find.byKey(const Key('serve-scan')), findsOneWidget);
          expect(find.byKey(const Key('serve-scan-camera')), method == CheckInMethod.qr ? findsOneWidget : findsNothing);
          expect(find.text('Ama Owusu'), findsOneWidget, reason: 'the name list is always the fallback');
          await t.tap(find.byKey(const Key('serve-more')));
          await t.pumpAndSettle();
          expect(find.byKey(const Key('serve-search')), findsOneWidget);
          expect(t.takeException(), isNull);
        });
      }

      testWidgets('a scan serves that person and says who', (t) async {
        final repo = _FakeServing();
        await t.pumpWidget(_serving(repo, MemoryServeQueueStore(), method));
        await t.pumpAndSettle();
        await _scan(t, method == CheckInMethod.card ? '0049 2231' : 'fbmama2345');
        expect(repo.served, ['ama']);
        expect(find.text('Served: Ama Owusu · Class 4'), findsOneWidget);
        expect(t.widget<TextField>(find.byKey(const Key('serve-scan'))).controller!.text, isEmpty, reason: 'ready for the next one');
      });

      testWidgets('a scan with no connection is kept, not lost', (t) async {
        final repo = _FakeServing()..offline = true;
        final store = MemoryServeQueueStore();
        await t.pumpWidget(_serving(repo, store, method));
        await t.pumpAndSettle();
        await _scan(t, 'FBMKOJO678');
        expect(repo.served, isEmpty);
        expect((await store.load()).map((e) => e.memberId), ['kojo']);
        // Scanned again while still waiting: not a second meal.
        await _scan(t, 'FBMKOJO678');
        expect((await store.load()).length, 1);
        expect(find.text('Kojo Owusu has already had this meal.'), findsOneWidget);
      });

      testWidgets('someone already served is not served again', (t) async {
        final repo = _FakeServing();
        await t.pumpWidget(_serving(repo, MemoryServeQueueStore(), method));
        await t.pumpAndSettle();
        await _scan(t, 'FBMEFUA999');
        expect(repo.served, isEmpty);
        expect(find.text('Efua Mensah has already had this meal.'), findsOneWidget);
      });

      testWidgets('an unknown code is said in words and serves nobody', (t) async {
        final repo = _FakeServing();
        await t.pumpWidget(_serving(repo, MemoryServeQueueStore(), method));
        await t.pumpAndSettle();
        await _scan(t, 'NOT-A-CODE');
        expect(repo.served, isEmpty);
        expect(find.text('Not recognised. Find the name on the list below.'), findsOneWidget);
      });
    });
  }

  group('the QR scan station', () {
    testWidgets('shows a viewfinder that answers each scan, and settles again', (t) async {
      await t.pumpWidget(_serving(_FakeServing(), MemoryServeQueueStore(), CheckInMethod.qr));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-qr-station')), findsOneWidget);
      expect(find.byKey(const Key('serve-scan-viewfinder')), findsOneWidget);
      expect(find.text('Ready to scan'), findsOneWidget);
      final finder = find.descendant(of: find.byKey(const Key('serve-scan-viewfinder')), matching: find.byIcon(Icons.check_rounded));
      expect(finder, findsNothing);

      await t.enterText(find.byKey(const Key('serve-scan')), 'FBMAMA2345');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(finder, findsOneWidget, reason: 'the tick shows inside the viewfinder while the answer plays');
      await t.pumpAndSettle();
      expect(finder, findsNothing, reason: 'ready for the next person');
      expect(find.text('Served: Ama Owusu · Class 4'), findsOneWidget, reason: 'the answer stays in words');

      // The same answer twice still plays (a second person already served).
      for (var i = 0; i < 2; i++) {
        await t.enterText(find.byKey(const Key('serve-scan')), 'FBMEFUA999');
        await t.testTextInput.receiveAction(TextInputAction.done);
        await t.pump();
        await t.pump(const Duration(milliseconds: 300));
        expect(
          find.descendant(of: find.byKey(const Key('serve-scan-viewfinder')), matching: find.byIcon(Icons.close_rounded)),
          findsOneWidget,
        );
        await t.pumpAndSettle();
      }
    });


    for (final width in [360.0, 1024.0]) {
      testWidgets('on a day not served it stays on screen, switched off ($width px)', (t) async {
        await _size(t, width);
        await t.pumpWidget(ProviderScope(
          overrides: [
            permissionsProvider.overrideWithValue(const Permissions(isAdmin: false, keys: {'meal_programmes.serve'})),
            mealServingRepositoryProvider.overrideWithValue(_FakeServing()),
            serveQueueStoreProvider.overrideWithValue(MemoryServeQueueStore()),
            mealCheckInRepositoryProvider.overrideWithValue(_FakeCheckIn()..current = CheckInMethod.qr),
            mpProgrammeProvider('p1').overrideWith((ref) async => MpProgramme.fromJson(_programme())),
            serveRegisterProvider.overrideWith((ref, key) async => _register()),
          ],
          // A Sunday.
          child: MaterialApp(home: ServingPage(programmeId: 'p1', now: DateTime.utc(2027, 1, 17, 12))),
        ));
        await t.pumpAndSettle();
        expect(find.byKey(const Key('serve-qr-station')), findsOneWidget);
        expect(find.text('Scanning is off'), findsOneWidget);
        expect(find.byKey(const Key('serve-scan')), findsNothing);
        expect(find.byKey(const Key('serve-scan-camera')), findsNothing);
        expect(t.takeException(), isNull);
      });
    }
  });

  group('the card tap station', () {
    testWidgets('is its own station, not the QR viewfinder', (t) async {
      await t.pumpWidget(_serving(_FakeServing(), MemoryServeQueueStore(), CheckInMethod.card));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-card-station')), findsOneWidget);
      expect(find.byKey(const Key('serve-qr-station')), findsNothing);
      expect(find.text('Waiting for a card'), findsOneWidget);
    });

    testWidgets('says when the reader would not be heard, and one touch starts it again', (t) async {
      await t.pumpWidget(_serving(_FakeServing(), MemoryServeQueueStore(), CheckInMethod.card));
      await t.pumpAndSettle();
      // Someone uses the name search: the reader now types into the search.
      await t.tap(find.byKey(const Key('serve-more')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-search')));
      await t.pumpAndSettle();
      expect(find.text('Reader paused'), findsOneWidget);
      await t.tap(find.byKey(const Key('serve-card-panel')));
      await t.pumpAndSettle();
      expect(find.text('Waiting for a card'), findsOneWidget);
    });

    testWidgets('a tap answers inside the panel, and the rings keep going', (t) async {
      final repo = _FakeServing();
      await t.pumpWidget(_serving(repo, MemoryServeQueueStore(), CheckInMethod.card, motion: true));
      // The rings never settle: pump by hand.
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 200));
      }
      expect(find.text('Waiting for a card'), findsOneWidget);
      await t.enterText(find.byKey(const Key('serve-scan')), '0049 2231');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      final tick = find.descendant(of: find.byKey(const Key('serve-card-panel')), matching: find.byIcon(Icons.check_rounded));
      expect(tick, findsOneWidget);
      await t.pump(const Duration(milliseconds: 1200));
      await t.pump(const Duration(milliseconds: 200));
      expect(tick, findsNothing);
      expect(repo.served, ['ama']);
      expect(find.text('Served: Ama Owusu · Class 4'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('on a day not served it stays on screen, switched off', (t) async {
      await _size(t, 360);
      await t.pumpWidget(ProviderScope(
        overrides: [
          permissionsProvider.overrideWithValue(const Permissions(isAdmin: false, keys: {'meal_programmes.serve'})),
          mealServingRepositoryProvider.overrideWithValue(_FakeServing()),
          serveQueueStoreProvider.overrideWithValue(MemoryServeQueueStore()),
          mealCheckInRepositoryProvider.overrideWithValue(_FakeCheckIn()..current = CheckInMethod.card),
          mpProgrammeProvider('p1').overrideWith((ref) async => MpProgramme.fromJson(_programme())),
          serveRegisterProvider.overrideWith((ref, key) async => _register()),
        ],
        child: MaterialApp(home: ServingPage(programmeId: 'p1', now: DateTime.utc(2027, 1, 17, 12))),
      ));
      await t.pumpAndSettle();
      expect(find.text('Card reader is off'), findsOneWidget);
      expect(find.byKey(const Key('serve-scan')), findsNothing);
      expect(t.takeException(), isNull);
    });
  });

  group('photo check', () {
    testWidgets('asks before serving someone who has a photo', (t) async {
      final repo = _FakeServing();
      await t.pumpWidget(_serving(repo, MemoryServeQueueStore(), CheckInMethod.photo));
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byKey(const Key('serve-row-ama')), matching: find.byType(FilledButton)));
      await t.pumpAndSettle();
      expect(find.text('Is this Ama Owusu?'), findsOneWidget);
      expect(repo.served, isEmpty);
      await t.tap(find.byKey(const Key('serve-photo-yes')));
      await t.pumpAndSettle();
      expect(repo.served, ['ama']);
    });

    testWidgets('saying No serves nobody', (t) async {
      final repo = _FakeServing();
      await t.pumpWidget(_serving(repo, MemoryServeQueueStore(), CheckInMethod.photo));
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byKey(const Key('serve-row-ama')), matching: find.byType(FilledButton)));
      await t.pumpAndSettle();
      await t.tap(find.text('No'));
      await t.pumpAndSettle();
      expect(repo.served, isEmpty);
    });

    testWidgets('nobody is refused a meal for want of a photo', (t) async {
      final repo = _FakeServing();
      await t.pumpWidget(_serving(repo, MemoryServeQueueStore(), CheckInMethod.photo));
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byKey(const Key('serve-row-kojo')), matching: find.byType(FilledButton)));
      await t.pumpAndSettle();
      expect(find.textContaining('Is this'), findsNothing);
      expect(repo.served, ['kojo']);
    });

    // Card view (the default in photo check): the face is the biggest thing.
    testWidgets('shows people as cards with large photos by default', (t) async {
      await t.binding.setSurfaceSize(const Size(1280, 800)); // a landscape tablet
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_serving(_FakeServing(), MemoryServeQueueStore(), CheckInMethod.photo));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-cards')), findsOneWidget);
      expect(find.byKey(const Key('serve-view-cards')), findsNothing, reason: 'under the day button');
      final photo = t.getSize(find.descendant(of: find.byKey(const Key('serve-row-kojo')), matching: find.byType(MemberAvatar)));
      expect(photo.width, greaterThan(120), reason: 'large enough to recognise a face');
      await t.tap(find.byKey(const Key('serve-filter-served')));
      await t.pumpAndSettle();
      expect(find.descendant(of: find.byKey(const Key('serve-row-efua')), matching: find.text('Served')), findsOneWidget);
    });

    testWidgets('the switch goes back to the list', (t) async {
      await t.pumpWidget(_serving(_FakeServing(), MemoryServeQueueStore(), CheckInMethod.photo));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-more')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-view-list')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-cards')), findsNothing);
      expect(find.byKey(const Key('serve-btn-kojo')), findsOneWidget);
      final photo = t.getSize(find.descendant(of: find.byKey(const Key('serve-row-kojo')), matching: find.byType(MemberAvatar)));
      expect(photo.width, lessThan(60));
    });

    testWidgets('other methods keep the list and offer no switch', (t) async {
      await t.pumpWidget(_serving(_FakeServing(), MemoryServeQueueStore(), CheckInMethod.list));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('serve-more')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-cards')), findsNothing);
      expect(find.byKey(const Key('serve-view-cards')), findsNothing);
    });

    for (final size in const [Size(360, 740), Size(800, 600), Size(1280, 800)]) {
      testWidgets('a full queue of cards fits at ${size.width.toInt()}x${size.height.toInt()}', (t) async {
        await t.binding.setSurfaceSize(size);
        addTearDown(() => t.binding.setSurfaceSize(null));
        final many = ServeRegister.fromJson({
          'date': _date,
          'slot': {'id': 's1', 'name': 'Lunch', 'priceCents': 2500},
          'guardianPays': true,
          'groups': ['Class 4'],
          'rows': [
            for (var i = 0; i < 24; i++)
              {
                'memberId': 'm$i',
                'name': i.isEven ? 'Nana Yaw Mensah-Bonsu Agyemang $i' : 'Ama $i',
                'group': 'Class 4',
                'advanceCents': i % 3 == 0 ? 125000 : 0,
                'arrearsCents': i % 3 == 1 ? 250000 : 0,
                'funding': 'COVERED',
                'orderedDish': i.isEven ? 'Fish and Egg Garden Eggs Stew with Boiled Yam and Plantain' : null,
                'served': i % 5 == 0
                    ? {'id': 'x$i', 'at': '2027-01-13T12:05:00.000Z', 'by': 'Akosua', 'appliedAdvanceCents': 0, 'arrearsCents': 2500}
                    : null,
                'codes': <String>[],
                'hasPhoto': false,
              },
          ],
          'totals': {'eligible': 24, 'served': 5},
        });
        await t.pumpWidget(ProviderScope(
          overrides: [
            permissionsProvider.overrideWithValue(const Permissions(isAdmin: false, keys: {'meal_programmes.serve'})),
            mealServingRepositoryProvider.overrideWithValue(_FakeServing()),
            serveQueueStoreProvider.overrideWithValue(MemoryServeQueueStore()),
            mealCheckInRepositoryProvider.overrideWithValue(_FakeCheckIn()..current = CheckInMethod.photo),
            mpProgrammeProvider('p1').overrideWith((ref) async => MpProgramme.fromJson(_programme())),
            serveRegisterProvider('p1|$_date|s1').overrideWith((ref) async => many),
          ],
          child: MaterialApp(home: ServingPage(programmeId: 'p1', now: _now)),
        ));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.byKey(const Key('serve-cards')), findsOneWidget);
        // The first row's Serve buttons are on screen without scrolling.
        final first = find.byKey(const Key('serve-btn-m1'));
        expect(first, findsOneWidget);
        expect(t.getRect(first).bottom, lessThanOrEqualTo(size.height));
        await t.drag(find.byKey(const Key('serve-cards')), const Offset(0, -3000));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      });
    }
  });

  group('a terminal', () {
    testWidgets('is a live monitor: it refreshes by itself and announces who the terminal checked in', (t) async {
      var ama = false;
      Map<String, dynamic> served(String at) => {'id': 'y', 'at': at, 'by': 'Canteen door', 'appliedAdvanceCents': 2500, 'arrearsCents': 0};
      ServeRegister reg() {
        final j = _registerJson();
        if (ama) (j['rows'] as List).cast<Map<String, dynamic>>().firstWhere((r) => r['memberId'] == 'ama')['served'] = served('2027-01-13T12:10:00.000Z');
        return ServeRegister.fromJson(j);
      }

      await t.pumpWidget(ProviderScope(
        overrides: [
          permissionsProvider.overrideWithValue(const Permissions(isAdmin: false, keys: {'meal_programmes.serve'})),
          mealServingRepositoryProvider.overrideWithValue(_FakeServing()),
          serveQueueStoreProvider.overrideWithValue(MemoryServeQueueStore()),
          mealCheckInRepositoryProvider.overrideWithValue(_FakeCheckIn()..current = CheckInMethod.terminal),
          mpProgrammeProvider('p1').overrideWith((ref) async => MpProgramme.fromJson(_programme())),
          serveRegisterProvider.overrideWith((ref, key) async => reg()),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
          home: ServingPage(programmeId: 'p1', now: _now),
        ),
      ));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-terminal-station')), findsOneWidget);
      expect(find.text('Live from the terminal'), findsOneWidget);
      expect(t.widget<Text>(find.byKey(const Key('serve-terminal-count'))).data, '1');
      expect(find.byKey(const Key('serve-scan-result')), findsNothing, reason: 'nobody is announced on opening');

      // The terminal recognises Ama. Nobody touches the tablet.
      ama = true;
      await t.pump(const Duration(seconds: 8)); // the timer asks for the list again
      await t.pump(); // the request starts
      await t.pump(); // the new list arrives
      await t.pump(); // the flash starts
      await t.pump(const Duration(milliseconds: 300));
      final tick = find.descendant(of: find.byKey(const Key('serve-terminal-panel')), matching: find.byIcon(Icons.check_rounded));
      expect(tick, findsOneWidget);
      await t.pumpAndSettle();
      expect(tick, findsNothing);
      expect(t.widget<Text>(find.byKey(const Key('serve-terminal-count'))).data, '2');
      expect(find.text('Served: Ama Owusu · Class 4 · Canteen door'), findsOneWidget);
      expect(find.byKey(const Key('serve-btn-kojo')), findsOneWidget, reason: 'serve by name is still there');
      expect(t.takeException(), isNull);
    });

    testWidgets('the screen says so and still lets staff serve by name', (t) async {
      await t.pumpWidget(_serving(_FakeServing(), MemoryServeQueueStore(), CheckInMethod.terminal));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-terminal-note')), findsOneWidget);
      expect(find.byKey(const Key('serve-scan')), findsNothing);
      expect(find.byKey(const Key('serve-btn-ama')), findsOneWidget, reason: 'serve by name');
      await t.tap(find.byKey(const Key('serve-more')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-search')), findsOneWidget);
    });
  });

  group("the store's choice", () {
    for (final width in [360.0, 1024.0]) {
      testWidgets('offers every method at $width px', (t) async {
        await _size(t, width);
        await t.pumpWidget(_settings(_FakeCheckIn(), keys: {'meal_programmes.view', 'meal_programmes.manage'}));
        await t.pumpAndSettle();
        for (final m in CheckInMethod.values) {
          expect(find.byKey(Key('checkin-${m.wire}')), findsOneWidget);
        }
        expect(find.text('In use'), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('the scanner app can be chosen and says how to set it up', (t) async {
      await _size(t, 1024);
      final repo = _FakeCheckIn();
      await t.pumpWidget(_settings(repo, keys: {'meal_programmes.view', 'meal_programmes.manage'}));
      await t.pumpAndSettle();
      await t.ensureVisible(find.byKey(const Key('checkin-BIO_SCANNER')));
      await t.tap(find.byKey(const Key('checkin-BIO_SCANNER')));
      await t.pumpAndSettle();
      expect(repo.current, CheckInMethod.bioScanner);
      expect(find.textContaining('open the scanner app on a phone'), findsOneWidget);
      expect(find.byKey(const Key('scanner-app-download')), findsOneWidget);
      expect(find.text('To install it'), findsOneWidget);
      // Registered terminals belong to the terminal method only.
      expect(find.byKey(const Key('checkin-add-terminal')), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('the serving screen watches the scanner app and keeps the name list', (t) async {
      await _size(t, 1024);
      await t.pumpWidget(_serving(_FakeServing(), MemoryServeQueueStore(), CheckInMethod.bioScanner));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('serve-terminal-station')), findsOneWidget);
      expect(find.text('Live from the scanner app'), findsOneWidget);
      expect(find.textContaining('the terminal'), findsNothing);
      expect(find.byKey(const Key('serve-scan')), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('choosing one saves it and says what to do next', (t) async {
      await _size(t, 1024);
      final repo = _FakeCheckIn();
      await t.pumpWidget(_settings(repo, keys: {'meal_programmes.view', 'meal_programmes.manage'}));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('checkin-CARD')));
      await t.pumpAndSettle();
      expect(repo.current, CheckInMethod.card);
      expect(find.textContaining('enter the number on their card'), findsOneWidget);
    });

    testWidgets('a terminal says fingerprints stay on the terminal, and lists terminals', (t) async {
      await _size(t, 1024);
      await t.pumpWidget(_settings(_FakeCheckIn()..current = CheckInMethod.terminal, keys: {'meal_programmes.view', 'meal_programmes.manage'}));
      await t.pumpAndSettle();
      expect(find.textContaining('never receives or stores them'), findsOneWidget);
      await t.dragUntilVisible(find.text('Canteen door'), find.byType(ListView), const Offset(0, -200));
      expect(find.text('Canteen door'), findsOneWidget);
    });

    testWidgets('someone who cannot manage sees the choice but cannot change it', (t) async {
      await _size(t, 1024);
      final repo = _FakeCheckIn();
      await t.pumpWidget(_settings(repo, keys: {'meal_programmes.view'}));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('checkin-QR')));
      await t.pumpAndSettle();
      expect(repo.current, CheckInMethod.list);
      expect(find.textContaining('Only someone who manages'), findsOneWidget);
    });
  });

  test('a sheet of QR codes can be made for printing', () async {
    final bytes = await buildQrCardsPdf(programmeName: 'Term 1 lunch', institutionName: 'Bright Future School', codes: [
      for (var i = 0; i < 14; i++) QrCodeEntry(memberId: 'm$i', name: 'Pupil $i', group: 'Class 4', code: 'FBMCODE$i'),
    ]);
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
  });

  test('the check-in page is hidden with the rest of the module', () {
    expect(kMealProgrammesPaths.contains('/meal-check-in'), isTrue);
  });
}
