import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/network/api_exception.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_attendance.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_checkin.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_programmes_models.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_programmes_repository.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/presentation/meal_card_design.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/presentation/meal_reports_page.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/presentation/programme_copy.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/presentation/qr_cards_page.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/shell/presentation/nav_destinations.dart';

// Meal programmes: Duplicate, copying people from a past programme, the "who
// ate" report and the QR cards (print and send to parents on WhatsApp), at
// phone and desktop widths.

Map<String, dynamic> _programme({String id = 'p1', String name = 'Term 3 Lunch', String status = 'ACTIVE'}) => {
      'id': id,
      'institutionId': 'i1',
      'institutionName': 'Sunrise Montessori',
      'institutionType': 'SCHOOL',
      'name': name,
      'status': status,
      'startDate': '2026-11-09',
      'endDate': '2026-12-18',
      'weekdays': [1, 2, 3, 4, 5],
      'slots': [
        {'id': 's1', 'name': 'Lunch', 'prices': [{'effectiveFrom': '2026-11-09', 'priceCents': 2500}], 'currentPriceCents': 2500},
      ],
      'payer': 'GUARDIAN',
      'allowAdvance': true,
      'allowArrears': true,
      'dishes': [
        {'id': 'd1', 'name': 'Jollof', 'active': true},
      ],
    };

final _institutions = [
  MpInstitution.fromJson({
    'id': 'i1',
    'name': 'Sunrise Montessori',
    'type': 'SCHOOL',
    'programmes': [_programme(), _programme(id: 'p0', name: 'Term 2 Lunch', status: 'ENDED')],
  }),
];

class _Repo implements MealProgrammesRepository {
  Map<String, dynamic>? duplicated;
  final previews = <Map<String, String>>[];
  ({List<String> ids, Map<String, String> map, List<String> confirmed})? copied;

  @override
  Future<MpProgramme> duplicate(String id, Map<String, dynamic> body) async {
    duplicated = body;
    return MpProgramme.fromJson({..._programme(id: 'p2', name: body['name'] as String, status: 'DRAFT')});
  }

  @override
  Future<MpCopyPreview> previewCopy(String programmeId, {required String fromProgrammeId, Map<String, String> groupMap = const {}}) async {
    previews.add(groupMap);
    String g(String from) => groupMap[from] ?? from;
    return MpCopyPreview.fromJson({
      'source': {'id': fromProgrammeId, 'name': 'Term 3 Lunch', 'institutionName': 'Sunrise Montessori'},
      'groups': [
        {'group': 'Basic 2', 'count': 2},
        {'group': 'Basic 6', 'count': 1},
      ],
      'rows': [
        {'sourceMemberId': 'a', 'name': 'Ama Owusu', 'group': g('Basic 2'), 'fromGroup': 'Basic 2', 'guardianName': 'Mrs Owusu', 'guardianPhone': '+233241000001', 'hasPhoto': true, 'hasCode': true, 'kind': 'NEW'},
        {'sourceMemberId': 'k', 'name': 'Kojo Owusu', 'group': g('Basic 2'), 'fromGroup': 'Basic 2', 'guardianPhone': '+233241000001', 'kind': 'HERE', 'match': {'name': 'Kojo Owusu', 'group': 'Basic 3'}},
        {'sourceMemberId': 'y', 'name': 'Yaw Boateng', 'group': g('Basic 6'), 'fromGroup': 'Basic 6', 'kind': 'MAYBE', 'match': {'name': 'Yaw Boatang', 'group': 'JHS 1'}},
      ],
    });
  }

  @override
  Future<MpCopyResult> copyMembers(String programmeId,
      {required String fromProgrammeId, required List<String> memberIds, Map<String, String> groupMap = const {}, List<String> confirmed = const []}) async {
    copied = (ids: memberIds, map: groupMap, confirmed: confirmed);
    return MpCopyResult(created: memberIds.length);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _size(WidgetTester t, double w, [double h = 1400]) async {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
}

const _manage = Permissions(isAdmin: false, keys: {'meal_programmes.view', 'meal_programmes.manage'});

Widget _host(_Repo repo, Widget Function(BuildContext) open) => ProviderScope(
      overrides: [
        permissionsProvider.overrideWithValue(_manage),
        mealProgrammesRepositoryProvider.overrideWithValue(repo),
        mpInstitutionsProvider.overrideWith((ref) async => _institutions),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(key: const Key('open'), onPressed: () => showDialog<Object?>(context: context, builder: open), child: const Text('open')),
            ),
          ),
        ),
      ),
    );

// ── The report ──────────────────────────────────────────────────────────────

Map<String, dynamic> _report({String from = '2026-11-09', String to = '2026-11-15', String? group}) {
  final days = <Map<String, dynamic>>[];
  final kinds = from == to
      ? ['SERVED']
      : ['SERVED', 'SERVED', 'NO_MEALS', 'SERVED', 'SERVED', 'OFF', 'OFF'];
  var d = DateTime.parse(from);
  for (final k in kinds) {
    days.add({'date': d.toIso8601String().substring(0, 10), 'kind': k, 'served': k == 'SERVED' ? 2 : 0, 'expected': k == 'SERVED' ? 3 : 0, 'missed': k == 'SERVED' ? 1 : 0});
    d = d.add(const Duration(days: 1));
  }
  final single = from == to;
  return {
    'programme': {'id': 'p1', 'name': 'Term 3 Lunch', 'institutionName': 'Sunrise Montessori', 'institutionType': 'SCHOOL'},
    'slots': [{'id': 's1', 'name': 'Lunch'}],
    'slotId': null,
    'group': group,
    'allGroups': ['Basic 2', 'Basic 4'],
    'today': '2026-11-15',
    'from': from,
    'to': to,
    'mealsPerDay': 1,
    'days': days,
    'totals': {'served': single ? 2 : 8, 'expected': single ? 3 : 12, 'missed': single ? 1 : 4, 'rate': single ? 67 : 67, 'countedDays': single ? 1 : 4, 'noMealDays': single ? 0 : 1, 'people': 3, 'neverMissed': 1, 'neverAte': 0},
    'groups': [
      {'group': 'Basic 2', 'people': 2, 'served': 6, 'expected': 8, 'missed': 2, 'rate': 75},
      {'group': 'Basic 4', 'people': 1, 'served': 2, 'expected': 4, 'missed': 2, 'rate': 50},
    ],
    'people': [
      {'memberId': 'k', 'name': 'Kojo Owusu', 'group': 'Basic 4', 'status': 'ACTIVE', 'served': single ? 0 : 2, 'expected': single ? 1 : 4, 'missed': single ? 1 : 2, 'rate': 50, 'lastAte': '2026-11-13', 'marks': single ? 'N' : 'YN NY  '},
      {'memberId': 'e', 'name': 'Efua Mensah with a much longer name than usual', 'group': 'Basic 2', 'status': 'ACTIVE', 'served': single ? 1 : 2, 'expected': single ? 1 : 4, 'missed': single ? 0 : 2, 'rate': 50, 'lastAte': '2026-11-13', 'marks': single ? 'Y' : 'NY YN  '},
      {'memberId': 'a', 'name': 'Ama Owusu', 'group': 'Basic 2', 'status': 'ACTIVE', 'served': single ? 1 : 4, 'expected': single ? 1 : 4, 'missed': 0, 'rate': 100, 'lastAte': '2026-11-13', 'marks': single ? 'Y' : 'YY YY  '},
    ],
  };
}

class _Attendance implements MealAttendanceRepository {
  final asked = <AttendanceQuery>[];
  @override
  Future<AttendanceReport> report(AttendanceQuery q) async {
    asked.add(q);
    return AttendanceReport.fromJson(_report(from: q.from, to: q.to, group: q.group));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _reports(_Attendance repo) => ProviderScope(
      overrides: [
        permissionsProvider.overrideWithValue(_manage),
        mealAttendanceRepositoryProvider.overrideWithValue(repo),
        mpInstitutionsProvider.overrideWith((ref) async => _institutions),
      ],
      child: MaterialApp(home: MealReportsPage(today: DateTime(2026, 11, 15))),
    );

// ── QR cards ────────────────────────────────────────────────────────────────

class _CheckIn implements MealCheckInRepository {
  _CheckIn({this.connected = true, this.remaining = 20});
  bool connected;
  int remaining;
  final sent = <String>[];
  final sentCards = <String>[];
  final replacedCards = <String>[];
  String? refuseWith;

  @override
  Future<List<QrCodeEntry>> cards(String programmeId) async => [
        QrCodeEntry(memberId: 'a', name: 'Ama Owusu', group: 'Basic 2', code: '9012 3456 7890 1234', key: '9012345678901234', parentName: 'Mrs Owusu', parentPhone: '+233241000001'),
        QrCodeEntry(memberId: 'k', name: 'Kojo Owusu', group: 'Basic 4', code: 'TAP-7781', key: 'TAP7781', enteredByStaff: true, parentPhone: '+233241000001'),
        const QrCodeEntry(memberId: 'y', name: 'Yaw Boateng', group: 'Basic 6', code: '9876 5432 1098 7654', key: '9876543210987654'),
      ];

  @override
  Future<({DateTime sentAt, String sentTo})> sendCard(String memberId, Uint8List png) async {
    sentCards.add(memberId);
    return (sentAt: DateTime(2026, 11, 15), sentTo: '+233241000001');
  }

  @override
  Future<void> replaceCard(String memberId) async => replacedCards.add(memberId);

  @override
  Future<List<QrCodeEntry>> qrCodes(String programmeId) async => [
        QrCodeEntry(memberId: 'a', name: 'Ama Owusu', group: 'Basic 2', code: 'FBMAAAAA22222', parentName: 'Mrs Owusu', parentPhone: '+233241000001', externalId: 'SM-1'),
        QrCodeEntry(memberId: 'k', name: 'Kojo Owusu', group: 'Basic 4', code: 'FBMKKKKK33333', parentName: 'Mrs Owusu', parentPhone: '+233241000001'),
        QrCodeEntry(memberId: 'e', name: 'Efua Mensah', group: 'Basic 2', code: 'FBMEEEEE44444', parentPhone: '+233241000003', sentAt: DateTime(2026, 11, 14), sentTo: '+233241000003'),
        const QrCodeEntry(memberId: 'y', name: 'Yaw Boateng', group: 'Basic 6', code: 'FBMYYYYY55555'),
      ];

  @override
  Future<QrWhatsappStatus> whatsappStatus() async => QrWhatsappStatus(
        connected: connected,
        number: '233592776585',
        dailyLimit: 20,
        sentToday: 20 - remaining,
        remainingToday: remaining,
        priceCents: 10,
      );

  @override
  Future<({DateTime sentAt, String sentTo})> sendQr(String memberId, Uint8List png) async {
    if (refuseWith != null) throw ApiException('Today is used up', statusCode: 409, code: refuseWith);
    sent.add(memberId);
    return (sentAt: DateTime(2026, 11, 15), sentTo: '+233241000001');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _qr(_CheckIn repo, {MealCardKind kind = MealCardKind.qr}) => ProviderScope(
      overrides: [
        permissionsProvider.overrideWithValue(_manage),
        mealCheckInRepositoryProvider.overrideWithValue(repo),
        mpProgrammeProvider('p1').overrideWith((ref) async => MpProgramme.fromJson(_programme())),
      ],
      child: MaterialApp(
        home: MealCardsPage(
          programmeId: 'p1',
          kind: kind,
          pause: () => Duration.zero,
          renderPng: (_, __) async => Uint8List.fromList([137, 80, 78, 71]),
        ),
      ),
    );

void main() {
  group('Duplicate', () {
    for (final w in [360.0, 1024.0]) {
      testWidgets('asks what to bring and sends it, at ${w.toInt()} px', (t) async {
        await _size(t, w);
        final repo = _Repo();
        await t.pumpWidget(_host(repo, (_) => DuplicateProgrammeDialog(source: MpProgramme.fromJson(_programme()))));
        await t.tap(find.byKey(const Key('open')));
        await t.pumpAndSettle();
        expect(find.text('Duplicate Term 3 Lunch'), findsOneWidget);
        expect(find.textContaining('Money stays on Term 3 Lunch'), findsOneWidget);
        expect(find.textContaining('Lunch GH₵ 25.00'), findsOneWidget);
        await t.enterText(find.byKey(const Key('dup-name')), 'Term 1 Lunch 2027');
        await t.tap(find.byKey(const Key('dup-dishes')));
        await t.pump();
        await t.tap(find.byKey(const Key('dup-save')));
        await t.pumpAndSettle();
        expect(repo.duplicated, isNotNull);
        final body = repo.duplicated!;
        expect(body['name'], 'Term 1 Lunch 2027');
        // The day after the old programme ends.
        expect(body['startDate'], '2026-12-19');
        expect(body['copy'], {'days': true, 'meals': true, 'rules': true, 'dishes': false});
        expect(find.byType(DuplicateProgrammeDialog), findsNothing);
      });
    }

    test('moving a class up a year', () {
      expect(nextClassName('Basic 2'), 'Basic 3');
      expect(nextClassName('JHS 1'), 'JHS 2');
      expect(nextClassName('Class 6A'), 'Class 7A');
      expect(nextClassName('Nursery'), 'Nursery');
    });
  });

  group('Copying people from a past programme', () {
    for (final w in [360.0, 1024.0]) {
      testWidgets('pick, move classes up, untick, copy, at ${w.toInt()} px', (t) async {
        await _size(t, w, 1000);
        final repo = _Repo();
        await t.pumpWidget(_host(repo, (_) => CopyMembersDialog(target: MpProgramme.fromJson(_programme(id: 'p2', name: 'Term 1 Lunch 2027', status: 'DRAFT')))));
        await t.tap(find.byKey(const Key('open')));
        await t.pumpAndSettle();
        // Step 1: the programmes, this one left out.
        expect(find.byKey(const Key('copy-from-p1')), findsOneWidget);
        expect(find.byKey(const Key('copy-from-p2')), findsNothing);
        await t.tap(find.byKey(const Key('copy-from-p1')));
        await t.pumpAndSettle();
        // Step 2: classes.
        expect(find.byKey(const Key('copy-class-Basic 2')), findsOneWidget);
        await t.tap(find.byKey(const Key('copy-move-up')));
        await t.pump();
        expect(find.widgetWithText(TextField, 'Basic 3'), findsOneWidget);
        expect(find.widgetWithText(TextField, 'Basic 7'), findsOneWidget);
        await t.enterText(find.byKey(const Key('copy-to-Basic 6')), 'JHS 1');
        await t.tap(find.byKey(const Key('copy-next')));
        await t.pumpAndSettle();
        expect(repo.previews.last, {'Basic 2': 'Basic 3', 'Basic 6': 'JHS 1'});
        // Step 3: the new one ticked, the one already here fixed, the look-alike waiting.
        expect(find.textContaining('Looks like Yaw Boatang in JHS 1'), findsOneWidget);
        expect(find.text('Already on this programme'), findsOneWidget);
        expect(find.textContaining('1 ticked.'), findsOneWidget);
        await t.tap(find.byKey(const Key('copy-person-y')));
        await t.pump();
        await t.tap(find.byKey(const Key('copy-save')));
        await t.pumpAndSettle();
        expect(repo.copied!.ids.toSet(), {'a', 'y'});
        expect(repo.copied!.confirmed, ['y']);
        expect(repo.copied!.map, {'Basic 2': 'Basic 3', 'Basic 6': 'JHS 1'});
        expect(find.byType(CopyMembersDialog), findsNothing);
      });
    }

    testWidgets('a class left unticked does not start ticked', (t) async {
      await _size(t, 1024, 1000);
      final repo = _Repo();
      await t.pumpWidget(_host(repo, (_) => CopyMembersDialog(target: MpProgramme.fromJson(_programme(id: 'p2')), fromProgrammeId: 'p1')));
      await t.tap(find.byKey(const Key('open')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('copy-bring-Basic 2')));
      await t.pump();
      await t.tap(find.byKey(const Key('copy-next')));
      await t.pumpAndSettle();
      expect(find.textContaining('0 ticked.'), findsOneWidget);
      expect(t.widget<FilledButton>(find.byKey(const Key('copy-save'))).onPressed, isNull);
    });
  });

  group('Meal reports', () {
    test('periods', () {
      final thu = DateTime(2026, 11, 12);
      expect(reportRange(ReportPeriod.week, thu), (from: DateTime(2026, 11, 9), to: DateTime(2026, 11, 15)));
      expect(reportRange(ReportPeriod.month, thu), (from: DateTime(2026, 11, 1), to: DateTime(2026, 11, 30)));
      expect(reportRange(ReportPeriod.day, thu), (from: thu, to: thu));
    });

    for (final w in [360.0, 1280.0]) {
      testWidgets('a week: the headline, the bars, by class and the register, at ${w.toInt()} px', (t) async {
        await _size(t, w, 2000);
        final repo = _Attendance();
        await t.pumpWidget(_reports(repo));
        await t.pumpAndSettle();
        expect(repo.asked.last.from, '2026-11-09');
        expect(repo.asked.last.to, '2026-11-15');
        expect(find.text('67% of lunch eaten'), findsOneWidget);
        expect(find.textContaining('1 day with no meals recorded is not counted'), findsOneWidget);
        expect(find.text('By class'), findsOneWidget);
        expect(find.byKey(const Key('report-register')), findsOneWidget);
        expect(find.text('2/4'), findsNWidgets(2));
        // Nothing after this week yet.
        expect(t.widget<IconButton>(find.byKey(const Key('report-forward'))).onPressed, isNull);
      });
    }

    testWidgets('tapping a day opens its roll call, who did not eat first', (t) async {
      await _size(t, 1280, 2000);
      final repo = _Attendance();
      await t.pumpWidget(_reports(repo));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('report-day-2026-11-10')));
      await t.pumpAndSettle();
      expect(repo.asked.last.from, '2026-11-10');
      expect(repo.asked.last.to, '2026-11-10');
      expect(find.text('2 of 3 ate lunch'), findsOneWidget);
      expect(find.text('Did not eat (1)'), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('report-missed')), matching: find.text('Kojo Owusu')), findsOneWidget);
    });

    testWidgets('a class, and the month before', (t) async {
      await _size(t, 360, 2000);
      final repo = _Attendance();
      await t.pumpWidget(_reports(repo));
      await t.pumpAndSettle();
      await t.ensureVisible(find.byKey(const Key('report-group-Basic 4')));
      await t.tap(find.byKey(const Key('report-group-Basic 4')));
      await t.pumpAndSettle();
      expect(repo.asked.last.group, 'Basic 4');
      await t.tap(find.text('Month'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('report-back')));
      await t.pumpAndSettle();
      expect(repo.asked.last.from, '2026-10-01');
      expect(repo.asked.last.to, '2026-10-31');
      expect(find.text('October 2026'), findsOneWidget);
    });

    test('the CSV opens in Excel: what it covers, then a row per person and a column per day served', () {
      final csv = attendanceCsv(AttendanceReport.fromJson(_report()), meal: 'Lunch');
      final lines = csv.trim().split('\n');
      expect(lines.first, 'Programme,Sunrise Montessori · Term 3 Lunch');
      expect(csv, contains('Meals eaten,8 of 12 (67%)'));
      final header = lines.firstWhere((l) => l.startsWith('Name,'));
      // Four days were served; the closed day and the weekend are not columns.
      expect(header, 'Name,Class,Meals eaten,Meals expected,Missed,Rate %,Last ate,2026-11-09,2026-11-10,2026-11-12,2026-11-13');
      expect(lines.firstWhere((l) => l.startsWith('Kojo')), 'Kojo Owusu,Basic 4,2,4,2,50,2026-11-13,Ate,Did not eat,Did not eat,Ate');
    });

    test('the PDF is a PDF', () async {
      final bytes = await attendancePdf(AttendanceReport.fromJson(_report()));
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    });

    test('the report is in the menu, and hidden with the module', () {
      expect(kMealProgrammesPaths.contains('/meal-reports'), isTrue);
    });
  });

  group('Meal cards', () {
    for (final w in [360.0, 1280.0]) {
      testWidgets('every card, like a bank card, at ${w.toInt()} px', (t) async {
        await _size(t, w, 2400);
        await t.pumpWidget(_qr(_CheckIn(), kind: MealCardKind.card));
        await t.pumpAndSettle();
        expect(find.text('Meal cards'), findsOneWidget);
        expect(find.byType(MealPrepaidCard), findsNWidgets(3));
        expect(find.text('9012 3456 7890 1234'), findsOneWidget);
        expect(find.text('Prepaid meal card'), findsNWidgets(3));
        expect(find.text('3 cards. 0 sent to parents on WhatsApp, 2 not yet, 1 with no parent phone.'), findsOneWidget);
      });
    }

    testWidgets('a card goes to the parent as a card, not a QR code', (t) async {
      await _size(t, 1280, 2400);
      final repo = _CheckIn();
      await t.pumpWidget(_qr(repo, kind: MealCardKind.card));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('qr-send-all')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('qr-send-confirm')));
      await t.pumpAndSettle();
      expect(repo.sentCards, ['a', 'k']);
      expect(repo.sent, isEmpty);
    });

    testWidgets('a lost card gets a new number', (t) async {
      await _size(t, 1280, 2400);
      final repo = _CheckIn();
      await t.pumpWidget(_qr(repo, kind: MealCardKind.card));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('qr-more-a')));
      await t.pumpAndSettle();
      await t.tap(find.text('Card lost: give this child a new card'));
      await t.pumpAndSettle();
      expect(find.text('Give Ama Owusu a new card?'), findsOneWidget);
      await t.tap(find.byKey(const Key('qr-replace-confirm')));
      await t.pumpAndSettle();
      expect(repo.replacedCards, ['a']);
    });

    testWidgets('the card picture, barcode and all, renders as a PNG', (t) async {
      await t.pumpWidget(MaterialApp(home: Builder(builder: (c) => Text('x', key: const Key('ctx')))));
      final ctx = t.element(find.byKey(const Key('ctx')));
      final png = await t.runAsync(() => renderWidgetPng(
            ctx,
            const MealPrepaidCard(
              data: MealCardData(name: 'Ama Owusu', group: 'Basic 2', number: '9012 3456 7890 1234', scanValue: '9012345678901234', programmeName: 'Term 3 Lunch', institutionName: 'Sunrise Montessori'),
            ),
            MealPrepaidCard.designSize,
            pixelRatio: 1,
          ));
      expect(png!.sublist(1, 4), [80, 78, 71]);
    });

    test('the print sheet is a PDF, ten cards a page', () async {
      final cards = await _CheckIn().cards('p1');
      final bytes = await buildMealCardsPdf(programmeName: 'Term 3 Lunch', institutionName: 'Sunrise Montessori', cards: [for (var i = 0; i < 4; i++) ...cards]);
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    });
  });

  group('QR cards', () {
    test('a code reads in groups', () {
      expect(formatMealCode('FBMABCDE23456'), 'FBM ABCDE 23456');
    });

    testWidgets('the card sent on WhatsApp is drawn off screen as a PNG', (t) async {
      await t.pumpWidget(MaterialApp(home: Builder(builder: (c) => Text('x', key: const Key('ctx')))));
      final ctx = t.element(find.byKey(const Key('ctx')));
      final png = await t.runAsync(() => renderQrBadgePng(
            ctx,
            const QrBadgeData(name: 'Ama Owusu', group: 'Basic 2', code: 'FBMAAAAA22222', programmeName: 'Term 3 Lunch', institutionName: 'Sunrise Montessori'),
            pixelRatio: 1,
          ));
      expect(png, isNotNull);
      expect(png!.sublist(1, 4), [80, 78, 71]); // "PNG"
    });

    test('the print sheet is a PDF', () async {
      final codes = await _CheckIn().qrCodes('p1');
      final bytes = await buildQrCardsPdf(programmeName: 'Term 3 Lunch', institutionName: 'Sunrise Montessori', codes: [...codes, ...codes, ...codes]);
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    });

    for (final w in [360.0, 1280.0]) {
      testWidgets('every card, who has been sent theirs, at ${w.toInt()} px', (t) async {
        await _size(t, w, 2400);
        await t.pumpWidget(_qr(_CheckIn()));
        await t.pumpAndSettle();
        expect(find.byType(MealQrBadge), findsNWidgets(4));
        expect(find.text('4 cards. 1 sent to parents on WhatsApp, 2 not yet, 1 with no parent phone.'), findsOneWidget);
        expect(find.textContaining('Sent 14 Nov'), findsOneWidget);
        expect(find.text('No parent phone'), findsOneWidget);
        expect(find.text('FBM AAAAA 22222'), findsOneWidget);
        expect(find.text('Send to parents (2)'), findsOneWidget);
      });
    }

    testWidgets('not connected: print only, and it says why', (t) async {
      await _size(t, 1280, 2400);
      await t.pumpWidget(_qr(_CheckIn(connected: false)));
      await t.pumpAndSettle();
      expect(find.textContaining('not connected, so cards can be printed but not sent'), findsOneWidget);
      expect(t.widget<FilledButton>(find.byKey(const Key('qr-send-all'))).onPressed, isNull);
      expect(t.widget<OutlinedButton>(find.byKey(const Key('qr-print'))).onPressed, isNotNull);
    });

    testWidgets('sending to everyone not yet sent, within the day', (t) async {
      await _size(t, 1280, 2400);
      final repo = _CheckIn();
      await t.pumpWidget(_qr(repo));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('qr-send-all')));
      await t.pumpAndSettle();
      expect(find.text('Send 2 cards on WhatsApp?'), findsOneWidget);
      expect(find.textContaining('GH₵ 0.20'), findsOneWidget);
      await t.tap(find.byKey(const Key('qr-send-confirm')));
      await t.pumpAndSettle();
      expect(repo.sent, ['a', 'k']);
      expect(find.text('Done. 2 of 2 sent.'), findsOneWidget);
      expect(find.text('4 cards. 3 sent to parents on WhatsApp, 0 not yet, 1 with no parent phone.'), findsOneWidget);
    });

    testWidgets('the day limit: only what is left goes, and a refusal stops the run', (t) async {
      await _size(t, 1280, 2400);
      final repo = _CheckIn(remaining: 1)..refuseWith = 'WHATSAPP_DAILY_LIMIT';
      await t.pumpWidget(_qr(repo));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('qr-send-all')));
      await t.pumpAndSettle();
      expect(find.text('Send 1 card on WhatsApp?'), findsOneWidget);
      expect(find.textContaining("Today's limit lets 1 of the 2 go now"), findsOneWidget);
      await t.tap(find.byKey(const Key('qr-send-confirm')));
      await t.pumpAndSettle();
      expect(repo.sent, isEmpty);
      expect(find.text('Today is used up'), findsOneWidget);
    });

    testWidgets('one card to one parent', (t) async {
      await _size(t, 1280, 2400);
      final repo = _CheckIn();
      await t.pumpWidget(_qr(repo));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('qr-send-k')));
      await t.pumpAndSettle();
      expect(repo.sent, ['k']);
      expect(find.text("Sent Kojo Owusu's card to Mrs Owusu"), findsOneWidget);
    });
  });
}
