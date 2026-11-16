import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/feature_flags/feature_flags_provider.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_parents.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_programmes_models.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_programmes_repository.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/presentation/meal_parents_page.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';

// The Parents page: every parent (one per phone) and the children linked to
// them. The filter rules, the totals that count a child once, and the page at
// phone and desktop widths, including editing a child through the member dialog.

const _mum = '+233241112222';
const _dad = '+233205556666';
const _auntie = '+233279990000';

Map<String, dynamic> _g(String name, String phone, {bool primary = false}) => {'name': name, 'phone': phone, 'primary': primary};

Map<String, dynamic> _child(String id, String name, String group, List<Map<String, dynamic>> guardians,
        {String programmeId = 'p1', bool isMain = true, String status = 'ACTIVE', int advance = 0, int arrears = 0, bool face = false, String? lastServed}) =>
    {
      'id': id,
      'programmeId': programmeId,
      'programmeName': programmeId == 'p1' ? 'Term 3 Lunch' : 'Term 2 Lunch',
      'institutionName': 'Sunrise Montessori',
      'name': name,
      'group': group,
      'externalId': null,
      'status': status,
      'notes': '',
      'guardians': guardians,
      'isMain': isMain,
      'advanceCents': advance,
      'arrearsCents': arrears,
      'refundHeldCents': 0,
      'faceEnrolled': face,
      'faceEnrolledAt': face ? '2026-11-16T09:00:00.000Z' : null,
      'faceCaptures': face ? 3 : 0,
      'lastServedDate': lastServed,
    };

final _kofiParents = [_g('Ama Mensah', _mum, primary: true), _g('Yaw Mensah', _dad)];
final _abenaParents = [_g('Auntie Akos', _auntie, primary: true), _g('Uncle Kwesi', '+233201111111'), _g('Grandma', '+233202222222')];

final _view = ParentsView.fromJson({
  'parents': [
    {
      'guardianId': '233279990000',
      'phone': _auntie,
      'name': 'Auntie Akos',
      'otherNames': <String>[],
      'children': [_child('abena', 'Abena Owusu', 'Basic 2', _abenaParents)],
    },
    {
      'guardianId': '233241112222',
      'phone': _mum,
      'name': 'Ama Mensah',
      'otherNames': ['Mrs Mensah'],
      'children': [
        _child('esi', 'Esi Mensah', 'Basic 1', [_g('Ama Mensah', _mum, primary: true)], arrears: 1500),
        _child('kofi', 'Kofi Mensah', 'Basic 4', _kofiParents, advance: 4000, face: true, lastServed: '2026-11-13'),
        _child('kofi-old', 'Kofi Mensah', 'Basic 3', [_g('Mrs Mensah', _mum, primary: true)], programmeId: 'p0', status: 'INACTIVE'),
      ],
    },
    {
      'guardianId': '233205556666',
      'phone': _dad,
      'name': 'Yaw Mensah',
      'otherNames': <String>[],
      'children': [_child('kofi', 'Kofi Mensah', 'Basic 4', _kofiParents, isMain: false, advance: 4000, face: true, lastServed: '2026-11-13')],
    },
    {
      'guardianId': '233501234567',
      'phone': '+233501234567',
      'name': '',
      'otherNames': <String>[],
      'children': [_child('yaa', 'Yaa Boateng', 'Basic 6', [_g('', '+233501234567', primary: true)], programmeId: 'p0', status: 'INACTIVE')],
    },
  ],
  // Every child once, current first, by class then name (the server's order).
  'children': [
    _child('esi', 'Esi Mensah', 'Basic 1', [_g('Ama Mensah', _mum, primary: true)], arrears: 1500),
    _child('abena', 'Abena Owusu', 'Basic 2', _abenaParents),
    _child('kofi', 'Kofi Mensah', 'Basic 4', _kofiParents, advance: 4000, face: true, lastServed: '2026-11-13'),
    _child('kwame', 'Kwame Asante', 'Basic 4', const []),
    _child('kofi-old', 'Kofi Mensah', 'Basic 3', [_g('Mrs Mensah', _mum, primary: true)], programmeId: 'p0', status: 'INACTIVE'),
    _child('yaa', 'Yaa Boateng', 'Basic 6', [_g('', '+233501234567', primary: true)], programmeId: 'p0', status: 'INACTIVE'),
  ],
  'noParent': [
    {'id': 'kwame', 'programmeId': 'p1', 'programmeName': 'Term 3 Lunch', 'institutionName': 'Sunrise Montessori', 'name': 'Kwame Asante', 'group': 'Basic 4'},
    {'id': 'ekow', 'programmeId': 'p1', 'programmeName': 'Term 3 Lunch', 'institutionName': 'Sunrise Montessori', 'name': 'Ekow Hagan', 'group': 'Basic 10'},
  ],
  'programmes': [
    {'id': 'p1', 'name': 'Term 3 Lunch', 'institutionName': 'Sunrise Montessori', 'status': 'ACTIVE', 'guardianPays': true},
    {'id': 'p0', 'name': 'Term 2 Lunch', 'institutionName': 'Sunrise Montessori', 'status': 'ENDED', 'guardianPays': true},
  ],
});

List<String> _names(List<ParentEntry> ps) => ps.map((p) => p.displayName).toList();
List<String> _find(ParentsQuery q) => _names(filterParents(_view.parents, q));

Map<String, dynamic> _programme() => {
      'id': 'p1',
      'institutionId': 'i1',
      'institutionName': 'Sunrise Montessori',
      'institutionType': 'SCHOOL',
      'name': 'Term 3 Lunch',
      'status': 'ACTIVE',
      'startDate': '2026-11-09',
      'weekdays': [1, 2, 3, 4, 5],
      'slots': [
        {'id': 's1', 'name': 'Lunch', 'prices': [{'effectiveFrom': '2026-11-09', 'priceCents': 2500}], 'currentPriceCents': 2500},
      ],
      'payer': 'GUARDIAN',
      'allowAdvance': true,
      'allowArrears': true,
    };

class _Repo implements MealProgrammesRepository {
  final updates = <String, Map<String, dynamic>>{};

  @override
  Future<MpProgramme> programme(String id) async => MpProgramme.fromJson(_programme());

  @override
  Future<void> updateMember(String id, Map<String, dynamic> body) async => updates[id] = body;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _manage = Permissions(isAdmin: false, keys: {'meal_programmes.view', 'meal_programmes.manage'});
const _viewOnly = Permissions(isAdmin: false, keys: {'meal_programmes.view'});
const _everything = Permissions(
  isAdmin: false,
  keys: {'meal_programmes.view', 'meal_programmes.manage', 'meal_programmes.finance', 'whatsapp_inbox.reply'},
);

Future<void> _size(WidgetTester t, double w, [double h = 1400]) async {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
}

Widget _page({Permissions perms = _manage, _Repo? repo, bool chat = false}) => ProviderScope(
      overrides: [
        permissionsProvider.overrideWithValue(perms),
        mealParentsProvider.overrideWith((ref) async => _view),
        mealProgrammesRepositoryProvider.overrideWithValue(repo ?? _Repo()),
        whatsappInboxEntitledProvider.overrideWithValue(chat),
      ],
      child: const MaterialApp(home: MealParentsPage()),
    );

void main() {
  group('filters', () {
    test('Current hides a parent whose children have all left', () {
      expect(_find(const ParentsQuery()), ['Auntie Akos', 'Ama Mensah', 'Yaw Mensah']);
      expect(_find(const ParentsQuery(show: ParentsShow.all)).length, 4);
      expect(_find(const ParentsQuery(show: ParentsShow.left)), ['050 123 4567']);
    });

    test('search finds a parent by their name, an old name, or a child', () {
      expect(_find(const ParentsQuery(search: 'kofi')), ['Ama Mensah', 'Yaw Mensah']);
      expect(_find(const ParentsQuery(search: 'mrs mensah')), ['Ama Mensah']);
      expect(_find(const ParentsQuery(search: 'AUNTIE')), ['Auntie Akos']);
    });

    test('search finds a number however it is typed', () {
      expect(_find(const ParentsQuery(search: '0241112222')), ['Ama Mensah']);
      expect(_find(const ParentsQuery(search: '+233 24 111')), ['Ama Mensah']);
      expect(_find(const ParentsQuery(search: '020 555')), ['Yaw Mensah']);
      expect(_find(const ParentsQuery(search: '0888')), isEmpty);
    });

    test('money filters', () {
      expect(_find(const ParentsQuery(show: ParentsShow.owes)), ['Ama Mensah']);
      // Kofi's credit shows under both his parents.
      expect(_find(const ParentsQuery(show: ParentsShow.ahead)), ['Ama Mensah', 'Yaw Mensah']);
      expect(_find(const ParentsQuery(show: ParentsShow.twoNames)), ['Ama Mensah']);
    });

    test('programme and class narrow to the children in them', () {
      expect(_find(const ParentsQuery(programmeId: 'p0')), isEmpty, reason: 'nobody is current on last term');
      expect(_find(const ParentsQuery(programmeId: 'p0', show: ParentsShow.left)), ['Ama Mensah', '050 123 4567']);
      expect(_find(const ParentsQuery(programmeId: 'p1', group: 'basic 4')), ['Ama Mensah', 'Yaw Mensah']);
    });

    test('totals count each child once, even with two parents', () {
      final q = const ParentsQuery();
      final s = parentsSummary(filterParents(_view.parents, q), q);
      expect(s.parents, 3);
      expect(s.children, 3); // Abena, Esi, Kofi
      expect(s.aheadCents, 4000, reason: 'Kofi is under Mum and Dad; his credit is counted once');
      expect(s.owedCents, 1500);
      expect(s.owingChildren, 1);
    });

    test('chip counts', () {
      final c = parentsShowCounts(_view.parents, const ParentsQuery());
      expect(c[ParentsShow.current], 3);
      expect(c[ParentsShow.owes], 1);
      expect(c[ParentsShow.left], 1);
      expect(c[ParentsShow.all], 4);
    });

    test('classes come in school order, the gaps included', () {
      expect(parentsGroups(_view, 'p1'), ['Basic 1', 'Basic 2', 'Basic 4', 'Basic 10']);
      expect(parentsGroups(_view, null), isEmpty);
    });

    test('numbers are shown the way people say them', () {
      expect(mpLocalPhone('+233241112222'), '024 111 2222');
      expect(mpLocalPhone('+447700900123'), '+447700900123');
    });
  });

  group('the Children view: filters', () {
    List<String> kids(ParentsQuery q, ChildrenShow show) => filterChildren(_view.children, q, show).map((c) => c.id).toList();

    test('current children, in the order given', () {
      expect(kids(const ParentsQuery(), ChildrenShow.current), ['esi', 'abena', 'kofi', 'kwame']);
    });
    test('enrolled and not enrolled split the current children', () {
      expect(kids(const ParentsQuery(), ChildrenShow.enrolled), ['kofi']);
      expect(kids(const ParentsQuery(), ChildrenShow.notEnrolled), ['esi', 'abena', 'kwame']);
    });
    test('leavers are kept apart, and Everyone shows all', () {
      expect(kids(const ParentsQuery(), ChildrenShow.left), ['kofi-old', 'yaa']);
      expect(kids(const ParentsQuery(), ChildrenShow.all), hasLength(6));
    });
    test('search finds a child by name, class, or a parent by name or number', () {
      expect(kids(const ParentsQuery(search: 'esi mensah'), ChildrenShow.all), ['esi']);
      expect(kids(const ParentsQuery(search: 'basic 4'), ChildrenShow.current), ['kofi', 'kwame']);
      expect(kids(const ParentsQuery(search: 'yaw'), ChildrenShow.current), ['kofi']);
      expect(kids(const ParentsQuery(search: '020 555'), ChildrenShow.current), ['kofi']);
    });
    test('the programme and class filters apply', () {
      expect(kids(const ParentsQuery(programmeId: 'p0'), ChildrenShow.all), ['kofi-old', 'yaa']);
      expect(kids(const ParentsQuery(programmeId: 'p1', group: 'Basic 4'), ChildrenShow.current), ['kofi', 'kwame']);
    });
    test('the chips count without the search', () {
      final counts = childrenShowCounts(_view.children, const ParentsQuery(search: 'zzz'));
      expect(counts[ChildrenShow.current], 4);
      expect(counts[ChildrenShow.enrolled], 1);
      expect(counts[ChildrenShow.notEnrolled], 3);
      expect(counts[ChildrenShow.left], 2);
    });
    test('enrolment and last meal are read from the server', () {
      final kofi = _view.children.firstWhere((c) => c.id == 'kofi');
      expect(kofi.faceEnrolled, isTrue);
      expect(kofi.faceCaptures, 3);
      expect(kofi.lastServedOn, DateTime(2026, 11, 13));
      expect(kofi.mainParent!.name, 'Ama Mensah');
      expect(_view.children.firstWhere((c) => c.id == 'kwame').mainParent, isNull);
    });
  });

  group('the Children view: the page', () {
    for (final w in [360.0, 1280.0]) {
      testWidgets('lists every child with enrolment and opens one at ${w.toInt()} px', (t) async {
        await _size(t, w);
        await t.pumpWidget(_page());
        await t.pumpAndSettle();
        await t.tap(find.text('Children 4'));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.byKey(const Key('children-list')), findsOneWidget);
        expect(find.text('1 of 4 children have a face enrolled'), findsOneWidget);
        expect(find.text('3 still to enroll in the scanner app.'), findsOneWidget);
        expect(find.byKey(const Key('children-row-kofi')), findsOneWidget);
        expect(find.byKey(const Key('children-row-kwame')), findsOneWidget);
        expect(find.text('No parent number'), findsOneWidget);
        // A leaver is not a current child.
        expect(find.byKey(const Key('children-row-yaa')), findsNothing);
        expect(
          find.descendant(of: find.byKey(const Key('children-row-kofi')), matching: find.text('Face enrolled')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: find.byKey(const Key('children-row-esi')), matching: find.text('Face not enrolled')),
          findsOneWidget,
        );

        await t.tap(find.byKey(const Key('children-row-kofi')));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.byKey(const Key('children-detail')), findsOneWidget);
        expect(find.text('Enrolled 16 Nov 2026, 3 captures'), findsOneWidget);
        expect(find.text('Last meal 13 Nov 2026'), findsWidgets);
        expect(find.byKey(const Key('children-parent-233241112222')), findsOneWidget);
        expect(find.byKey(const Key('children-parent-233205556666')), findsOneWidget);
        expect(find.byKey(const Key('children-edit-kofi')), findsOneWidget);

        // A parent on the child opens that parent in the Parents view.
        await t.tap(find.byKey(const Key('children-parent-233205556666')));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.byKey(const Key('parents-detail-233205556666')), findsOneWidget);
      });
    }

    testWidgets('the enrolment filters narrow the list', (t) async {
      await _size(t, 1280);
      await t.pumpWidget(_page());
      await t.pumpAndSettle();
      await t.tap(find.text('Children 4'));
      await t.pumpAndSettle();
      // The chips scroll sideways; bring this one into view first.
      await t.ensureVisible(find.byKey(const Key('children-show-notEnrolled')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('children-show-notEnrolled')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('children-row-kofi')), findsNothing);
      expect(find.byKey(const Key('children-row-esi')), findsOneWidget);
      // The chips scroll sideways; bring this one into view first.
      await t.ensureVisible(find.byKey(const Key('children-show-left')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('children-show-left')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('children-row-yaa')), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('a child with no face says how to enroll, and view-only staff cannot edit', (t) async {
      await _size(t, 1280);
      await t.pumpWidget(_page(perms: const Permissions(isAdmin: false, keys: {'meal_programmes.view'})));
      await t.pumpAndSettle();
      await t.tap(find.text('Children 4'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('children-row-esi')));
      await t.pumpAndSettle();
      expect(find.textContaining('Enroll them in the scanner app'), findsOneWidget);
      expect(find.text('No meal recorded yet'), findsWidgets);
      expect(find.byKey(const Key('children-edit-esi')), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets("a parent's children show enrolment and last meal too", (t) async {
      await _size(t, 1280);
      await t.pumpWidget(_page());
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('parents-row-233241112222')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('child-scan-kofi')), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(const Key('parents-child-kofi')), matching: find.text('Face enrolled')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(const Key('parents-child-esi')), matching: find.text('Face not enrolled')),
        findsOneWidget,
      );
      expect(t.takeException(), isNull);
    });
  });

  group('the page', () {
    for (final w in [360.0, 1280.0]) {
      testWidgets('lists parents and opens one at ${w.toInt()} px', (t) async {
        await _size(t, w);
        await t.pumpWidget(_page());
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.text('Ama Mensah'), findsOneWidget);
        expect(find.text('2 children have no parent number'), findsOneWidget);
        expect(find.textContaining('Also saved as Mrs Mensah'), findsOneWidget);

        await t.tap(find.byKey(const Key('parents-row-233241112222')));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.byKey(const Key('parents-detail')), findsOneWidget);
        expect(find.text('Their children'), findsOneWidget);
        expect(find.byKey(const Key('parents-child-esi')), findsOneWidget);
        expect(find.byKey(const Key('parents-child-kofi-old')), findsOneWidget);
        expect(find.byKey(const Key('parents-two-names')), findsOneWidget);
        expect(find.text('Main parent for 2 children, 1 child left'), findsOneWidget);
        expect(find.textContaining('Also linked: Yaw Mensah, 020 555 6666'), findsOneWidget);

        if (w < 900) {
          // On a phone the detail replaces the list, and goes back to it.
          expect(find.byKey(const Key('parents-search')), findsNothing);
          await t.tap(find.byKey(const Key('parents-back')));
          await t.pumpAndSettle();
          expect(find.byKey(const Key('parents-search')), findsOneWidget);
        } else {
          expect(find.byKey(const Key('parents-search')), findsOneWidget);
        }
      });

      testWidgets('the children with no parent number at ${w.toInt()} px', (t) async {
        await _size(t, w);
        await t.pumpWidget(_page());
        await t.pumpAndSettle();
        await t.tap(find.byKey(const Key('parents-gaps-open')));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.byKey(const Key('parents-gap-kwame')), findsOneWidget);
        expect(find.byKey(const Key('parents-gap-add-ekow')), findsOneWidget);
        await t.tap(find.byKey(const Key('parents-gaps-back')));
        await t.pumpAndSettle();
        expect(find.text('Ama Mensah'), findsOneWidget);
      });
    }

    testWidgets('a second parent sees the main parent on the child', (t) async {
      await _size(t, 1280);
      await t.pumpWidget(_page());
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('parents-row-233205556666')));
      await t.pumpAndSettle();
      expect(find.text('Second parent'), findsOneWidget);
      expect(find.textContaining('Ama Mensah, 024 111 2222 (main)'), findsOneWidget);
      expect(find.textContaining('Second parent for 1 child'), findsOneWidget);
    });

    testWidgets('a quick filter narrows the list', (t) async {
      await _size(t, 1280);
      await t.pumpWidget(_page());
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('parents-show-owes')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('parents-row-233241112222')), findsOneWidget);
      expect(find.byKey(const Key('parents-row-233205556666')), findsNothing);
      await t.enterText(find.byKey(const Key('parents-search')), 'zzz');
      await t.pumpAndSettle();
      expect(find.text('Nobody matches "zzz".'), findsOneWidget);
    });

    testWidgets('view-only staff cannot edit and see no statement or chat', (t) async {
      await _size(t, 1280);
      await t.pumpWidget(_page(perms: _viewOnly, chat: true));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('parents-row-233241112222')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('parents-edit-kofi')), findsNothing);
      expect(find.byKey(const Key('parents-statement')), findsNothing);
      expect(find.byKey(const Key('parents-chat')), findsNothing);
      expect(find.byKey(const Key('parents-call')), findsNothing);
      expect(find.byKey(const Key('parents-copy')), findsOneWidget);
    });

    testWidgets('statement and chat appear for those allowed', (t) async {
      await _size(t, 1280);
      await t.pumpWidget(_page(perms: _everything, chat: true));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('parents-row-233241112222')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('parents-statement')), findsOneWidget);
      expect(find.byKey(const Key('parents-chat')), findsOneWidget);
    });

    testWidgets('editing a child keeps the other parents\' names and numbers', (t) async {
      await _size(t, 1280);
      final repo = _Repo();
      await t.pumpWidget(_page(repo: repo));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('parents-row-233279990000')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('parents-edit-abena')));
      await t.pumpAndSettle();
      expect(find.text('Edit member'), findsOneWidget);
      expect(find.textContaining('Also linked, kept as they are: Grandma +233202222222'), findsOneWidget);
      await t.tap(find.byKey(const Key('mp-member-save')));
      await t.pumpAndSettle();
      final gs = (repo.updates['abena']!['guardians'] as List).cast<Map<String, dynamic>>();
      expect(gs.map((g) => g['phone']).toList(), [_auntie, '+233201111111', '+233202222222']);
      expect(gs[1]['name'], 'Uncle Kwesi', reason: 'the second parent keeps their name');
      expect(gs[2]['name'], 'Grandma', reason: 'a third parent from an upload is not dropped');
    });
  });
}
