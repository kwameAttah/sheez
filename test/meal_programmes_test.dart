import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/network/api_exception.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_programmes_models.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_programmes_repository.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/presentation/meal_programmes_page.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/presentation/member_import_sheet.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/presentation/programme_page.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/shell/presentation/nav_destinations.dart';
import 'package:foodbase_mobile/src/models/enums.dart';
import 'package:go_router/go_router.dart';

// Meal programmes, step 2: the list of schools and companies, one programme's
// checklist, rules and members, the add-member duplicate check and the
// list-upload review — for someone who can manage, someone who can only look,
// and someone with no access, at phone and desktop widths.

Map<String, dynamic> _programmeJson({String status = 'DRAFT', bool ready = false}) => {
      'id': 'p1',
      'institutionId': 'i1',
      'institutionName': 'Bright Future School',
      'institutionType': 'SCHOOL',
      'name': 'Term 1 lunch',
      'status': status,
      'startDate': '2027-01-11',
      'weekdays': [1, 2, 3, 4, 5],
      'slots': [
        {'id': 's1', 'name': 'Lunch', 'prices': [{'effectiveFrom': '2027-01-11', 'priceCents': 2500}], 'currentPriceCents': null},
      ],
      'countBasis': 'CHECK_IN',
      'chargeTrigger': 'COLLECTED',
      'payer': 'GUARDIAN',
      'allowAdvance': true,
      'allowArrears': true,
      'billingInterval': 'TERM',
      'signedOffBy': status == 'ACTIVE' ? 'Akosua' : null,
      'checklist': {
        'ready': ready,
        'activeMembers': ready ? 2 : 0,
        'items': [
          {'key': 'dates', 'label': 'Start date and serving days', 'done': true, 'required': true, 'detail': ''},
          {'key': 'slots', 'label': 'Meal slots with a price', 'done': true, 'required': true, 'detail': ''},
          {'key': 'members', 'label': 'Members added', 'done': ready, 'required': true, 'detail': ready ? '2 active' : '0 active'},
        ],
      },
    };

final _institutions = [
  MpInstitution.fromJson({
    'id': 'i1',
    'name': 'Bright Future School',
    'type': 'SCHOOL',
    'contactName': 'Mr Asante',
    'programmes': [_programmeJson(status: 'ACTIVE', ready: true)],
  }),
  MpInstitution.fromJson({'id': 'i2', 'name': 'Volta Logistics', 'type': 'COMPANY', 'programmes': []}),
];

final _members = MpMemberList.fromJson({
  'items': [
    {
      'id': 'm1',
      'name': 'Ama Owusu',
      'group': 'Class 4',
      'externalId': 'S-101',
      'status': 'ACTIVE',
      'guardians': [{'name': 'Abena Owusu', 'phone': '+233241234567', 'primary': true}],
    },
    {'id': 'm2', 'name': 'Efua Mensah', 'group': 'Class 4', 'status': 'ACTIVE', 'guardians': []},
  ],
  'groups': ['Class 2', 'Class 4'],
  'counts': {'active': 2, 'inactive': 1},
});

class _FakeRepo implements MealProgrammesRepository {
  final added = <Map<String, dynamic>>[];
  Map<int, Map<String, dynamic>>? committedDecisions;
  Map<String, String>? committedMissing;
  bool activated = false;

  @override
  Future<void> addMember(String programmeId, Map<String, dynamic> body) async {
    added.add(body);
    if (body['confirmNotDuplicate'] != true) {
      throw ApiException('Looks like Efua Mensah in Class 4', statusCode: 409, code: 'MEMBER_POSSIBLE_DUPLICATE');
    }
  }

  @override
  Future<MpProgramme> activate(String id) async {
    activated = true;
    return MpProgramme.fromJson(_programmeJson(status: 'ACTIVE', ready: true));
  }

  @override
  Future<MpImportResult> commitImport(
    String programmeId, {
    required List<MpImportRow> rows,
    required Map<int, Map<String, dynamic>> decisions,
    required Map<String, String> missing,
    String? filename,
  }) async {
    committedDecisions = decisions;
    committedMissing = missing;
    return const MpImportResult(created: 1, updated: 2, unchanged: 3, skipped: 1, inactivated: 1);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _app(_FakeRepo repo, {required Set<String> keys, String start = '/meal-programmes', bool ready = false, String status = 'DRAFT'}) {
  final router = GoRouter(
    initialLocation: start,
    routes: [
      GoRoute(path: '/meal-programmes', builder: (_, __) => const MealProgrammesPage()),
      GoRoute(
        path: '/meal-programmes/:id',
        builder: (_, s) => ProgrammePage(programmeId: s.pathParameters['id']!),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      permissionsProvider.overrideWithValue(Permissions(isAdmin: false, keys: keys)),
      mealProgrammesRepositoryProvider.overrideWithValue(repo),
      mpInstitutionsProvider.overrideWith((ref) async => _institutions),
      mpProgrammeProvider('p1').overrideWith((ref) async => MpProgramme.fromJson(_programmeJson(status: status, ready: ready))),
      mpMembersProvider('p1').overrideWith((ref) async => _members),
    ],
    child: MaterialApp.router(routerConfig: router),
  );
}

Future<void> _size(WidgetTester t, double w, double h) async {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

const _manage = {'meal_programmes.view', 'meal_programmes.manage'};
const _view = {'meal_programmes.view'};

final _plan = MpImportPlan.fromJson({
  'rows': [
    {'row': 2, 'kind': 'NEW', 'values': {'name': 'Yaw Boateng', 'group': 'Class 1'}, 'changes': [], 'reasons': []},
    {
      'row': 3,
      'kind': 'CHANGED',
      'memberId': 'm1',
      'member': {'id': 'm1', 'name': 'Ama Owusu', 'group': 'Class 4'},
      'values': {'name': 'Ama Owusu', 'group': 'Class 5'},
      'changes': [{'field': 'group', 'from': 'Class 4', 'to': 'Class 5'}],
      'reasons': [],
    },
    {
      'row': 4,
      'kind': 'POSSIBLE_DUPLICATE',
      'memberId': 'm2',
      'member': {'id': 'm2', 'name': 'Efua Mensah', 'group': 'Class 4'},
      'values': {'name': 'Efua Mensa', 'group': 'Class 5'},
      'changes': [],
      'reasons': ['Looks like Efua Mensah in Class 4'],
    },
    {
      'row': 5,
      'kind': 'POSSIBLE_DUPLICATE',
      'values': {'name': 'Kofi Twin', 'group': 'Class 1'},
      'changes': [],
      'reasons': ['Looks the same as row 2 in this file'],
      'duplicateOfRow': 2,
    },
    {'row': 6, 'kind': 'PROBLEM', 'values': {'name': '', 'group': 'Class 1'}, 'changes': [], 'reasons': ['The name is missing']},
  ],
  'missing': [{'memberId': 'm9', 'name': 'Kojo Owusu', 'group': 'Class 2'}],
});

void main() {
  testWidgets('no access: says so', (t) async {
    await _size(t, 1280, 800);
    await t.pumpWidget(_app(_FakeRepo(), keys: {'customers.view'}));
    await t.pumpAndSettle();
    expect(find.text('You do not have access to meal programmes'), findsOneWidget);
    expect(find.text('Bright Future School'), findsNothing);
  });

  testWidgets('the list shows each school and company with its programmes', (t) async {
    await _size(t, 1280, 800);
    await t.pumpWidget(_app(_FakeRepo(), keys: _manage));
    await t.pumpAndSettle();
    expect(find.text('Bright Future School'), findsOneWidget);
    expect(find.text('Volta Logistics'), findsOneWidget);
    expect(find.text('Term 1 lunch'), findsOneWidget);
    expect(find.text('Live'), findsOneWidget);
    expect(find.text('No programme yet.'), findsOneWidget);
    expect(find.byKey(const Key('mp-add-institution')), findsOneWidget);
  });

  testWidgets('view only: nothing to add or edit', (t) async {
    await _size(t, 1280, 800);
    await t.pumpWidget(_app(_FakeRepo(), keys: _view));
    await t.pumpAndSettle();
    expect(find.text('Bright Future School'), findsOneWidget);
    expect(find.byKey(const Key('mp-add-institution')), findsNothing);
    expect(find.byKey(const Key('mp-add-programme-i1')), findsNothing);

    await t.tap(find.byKey(const Key('mp-programme-p1')));
    await t.pumpAndSettle();
    expect(find.text('Ama Owusu'), findsOneWidget);
    expect(find.byKey(const Key('mp-upload-list')), findsNothing);
    expect(find.byKey(const Key('mp-edit-rules')), findsNothing);
    expect(find.byKey(const Key('mp-go-live')), findsNothing);
  });

  for (final width in [360.0, 1280.0]) {
    testWidgets('a programme being set up, at ${width.toInt()} px', (t) async {
      await _size(t, width, 900);
      await t.pumpWidget(_app(_FakeRepo(), keys: _manage, start: '/meal-programmes/p1'));
      await t.pumpAndSettle();

      expect(find.text('Before going live'), findsOneWidget);
      expect(find.text('Members added (0 active)'), findsOneWidget);
      expect(t.widget<FilledButton>(find.byKey(const Key('mp-go-live'))).onPressed, isNull,
          reason: 'cannot go live until the checklist is complete');
      expect(find.text('GH₵ 25.00'), findsOneWidget, reason: 'a price that starts later is still shown');
      expect(find.text('Only meals actually collected'), findsOneWidget);
      expect(find.text('Each parent or guardian'), findsOneWidget);

      await t.scrollUntilVisible(find.text('Efua Mensah'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Members (2 active)'), findsOneWidget);
      expect(find.textContaining('Abena Owusu +233241234567'), findsOneWidget);
      expect(find.text('No phone'), findsOneWidget, reason: 'a child with no guardian phone is flagged');
      expect(find.text('Show the 1 who left'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('going live asks first, then signs off', (t) async {
    await _size(t, 1280, 900);
    final repo = _FakeRepo();
    await t.pumpWidget(_app(repo, keys: _manage, start: '/meal-programmes/p1', ready: true));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('mp-go-live')));
    await t.pumpAndSettle();
    expect(find.text('Go live?'), findsOneWidget);
    expect(repo.activated, isFalse);
    await t.tap(find.widgetWithText(FilledButton, 'Go live').last);
    await t.pumpAndSettle();
    expect(repo.activated, isTrue);
  });

  testWidgets('a live programme shows who signed it off and no checklist', (t) async {
    await _size(t, 1280, 900);
    await t.pumpWidget(_app(_FakeRepo(), keys: _manage, start: '/meal-programmes/p1', ready: true, status: 'ACTIVE'));
    await t.pumpAndSettle();
    expect(find.text('Signed off by Akosua'), findsOneWidget);
    expect(find.text('Before going live'), findsNothing);
  });

  testWidgets('typing in someone who may already be here asks before adding', (t) async {
    await _size(t, 1280, 900);
    final repo = _FakeRepo();
    await t.pumpWidget(_app(repo, keys: _manage, start: '/meal-programmes/p1'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.byKey(const Key('mp-add-member')), 200, scrollable: find.byType(Scrollable).first);
    await t.tap(find.byKey(const Key('mp-add-member')));
    await t.pumpAndSettle();

    await t.enterText(find.byKey(const Key('mp-member-name')), 'Efua Mensa');
    await t.enterText(find.byKey(const Key('mp-member-group')), 'Class 4');
    await t.enterText(find.byKey(const Key('mp-member-phone')), '0209998877');
    await t.tap(find.byKey(const Key('mp-member-save')));
    await t.pumpAndSettle();

    expect(find.text('Looks like Efua Mensah in Class 4.'), findsOneWidget);
    expect(repo.added.single['confirmNotDuplicate'], isNull);

    await t.ensureVisible(find.byKey(const Key('mp-member-add-anyway')));
    await t.tap(find.byKey(const Key('mp-member-add-anyway')));
    await t.pumpAndSettle();
    expect(repo.added.last['confirmNotDuplicate'], isTrue);
    expect(find.text('Add a member'), findsNothing, reason: 'the dialog closed');
  });

  for (final width in [360.0, 1280.0]) {
    testWidgets('reviewing an uploaded list, at ${width.toInt()} px', (t) async {
      await _size(t, width, 900);
      final repo = _FakeRepo();
      final programme = MpProgramme.fromJson(_programmeJson());
      await t.pumpWidget(ProviderScope(
        overrides: [mealProgrammesRepositoryProvider.overrideWithValue(repo)],
        child: MaterialApp(
          home: Scaffold(
            body: MemberImportDialog(
              programme: programme,
              initialRows: const [MpImportRow(row: 2, name: 'Yaw Boateng', group: 'Class 1')],
              initialPlan: _plan,
            ),
          ),
        ),
      ));
      await t.pumpAndSettle();

      expect(find.text('Check before saving'), findsOneWidget);
      expect(find.text('1 New'), findsOneWidget);
      expect(find.text('2 To decide'), findsOneWidget);
      expect(find.text('1 Cannot be read'), findsOneWidget);
      expect(find.text('Class: Class 4 → Class 5'), findsOneWidget);
      expect(find.text('The name is missing'), findsOneWidget);
      expect(find.text('2 not decided yet. Undecided rows are left out.'), findsOneWidget);
      // A duplicate of another ROW has nobody existing to be "the same as".
      expect(find.byKey(const Key('mp-dup-same-5')), findsNothing);
      expect(t.takeException(), isNull);

      await t.ensureVisible(find.byKey(const Key('mp-dup-same-4')));
      await t.tap(find.byKey(const Key('mp-dup-same-4')));
      await t.pumpAndSettle();
      expect(find.text('1 not decided yet. Undecided rows are left out.'), findsOneWidget);

      await t.ensureVisible(find.byKey(const Key('mp-missing-m9')));
      await t.tap(find.byKey(const Key('mp-missing-m9')));
      await t.pumpAndSettle();

      await t.tap(find.byKey(const Key('mp-import-save')));
      await t.pumpAndSettle();

      expect(repo.committedDecisions![4], {'action': 'UPDATE', 'memberId': 'm2'});
      expect(repo.committedDecisions![5], {'action': 'SKIP'}, reason: 'undecided is left out, never guessed');
      expect(repo.committedMissing, {'m9': 'INACTIVATE'});
      expect(find.text('List saved'), findsOneWidget);
      expect(find.text('Marked as left'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  test('the nav item is hidden until the store has the feature', () {
    expect(kMealProgrammesPaths, contains('/meal-programmes'));
    bool shown(Set<String> keys, Set<String> hidden) =>
        allDestinationsFor(UserRole.owner, keys, hiddenPaths: hidden).any((d) => d.path == '/meal-programmes');
    expect(shown(_view, kMealProgrammesPaths), isFalse, reason: 'feature off');
    expect(shown(_view, const {}), isTrue, reason: 'feature on, permission held');
    expect(shown(const {}, const {}), isFalse, reason: 'feature on, permission not held');
  });

  test('money is read and shown in cedis and pesewas', () {
    expect(mpParseMoney('25'), 2500);
    expect(mpParseMoney('25.5'), 2550);
    expect(mpParseMoney('GHS 1,250.00'), 125000);
    expect(mpParseMoney(''), isNull);
    expect(mpParseMoney('abc'), isNull);
    expect(mpMoney(2500), 'GH₵ 25.00');
  });
}
