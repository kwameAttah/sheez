import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import 'meal_programmes_models.dart';

/// The Parents page (`GET /meal-programmes/parents`): every parent, one per
/// phone number, with the children linked to that number, each child's money,
/// and the children on a parent-paid programme with no number at all.
///
/// Read-only. Links are changed on the child's own record (the member dialog),
/// so there is one place they change. Filtering happens here, on the device:
/// the server sends the whole store, which is a few hundred people.

int _i(dynamic v) => v is num ? v.toInt() : 0;
String _s(dynamic v) => v is String ? v : '';
List<Map<String, dynamic>> _maps(dynamic v) => v is List ? v.whereType<Map<String, dynamic>>().toList() : const [];
DateTime? _date(dynamic v) => v is String && v.isNotEmpty ? DateTime.tryParse(v) : null;

class ParentChild {
  const ParentChild({
    required this.id,
    required this.programmeId,
    required this.programmeName,
    required this.institutionName,
    required this.name,
    required this.group,
    this.externalId,
    this.status = 'ACTIVE',
    this.notes = '',
    this.guardians = const [],
    this.isMain = false,
    this.advanceCents = 0,
    this.arrearsCents = 0,
    this.refundHeldCents = 0,
    this.faceEnrolled = false,
    this.faceEnrolledAt,
    this.faceCaptures = 0,
    this.lastServedOn,
  });

  final String id;
  final String programmeId;
  final String programmeName;
  final String institutionName;
  final String name;
  final String group;
  final String? externalId;
  final String status;
  final String notes;

  /// Their face is enrolled with the scanner app, when, and from how many
  /// captures (one, or three with the head turns).
  final bool faceEnrolled;
  final DateTime? faceEnrolledAt;
  final int faceCaptures;

  /// The day of the last meal recorded for them, by any check-in method.
  final DateTime? lastServedOn;

  /// The main parent, or null when the child has no parent number.
  MpGuardian? get mainParent => guardians.isEmpty ? null : guardians.first;

  /// Everyone linked to this child, the main parent first.
  final List<MpGuardian> guardians;

  /// The parent this row sits under is the child's main parent.
  final bool isMain;
  final int advanceCents;
  final int arrearsCents;
  final int refundHeldCents;

  bool get isActive => status == 'ACTIVE';

  /// The child's own record, for the member dialog.
  MpMember toMember() => MpMember(
        id: id,
        name: name,
        group: group,
        externalId: externalId,
        status: status,
        guardians: guardians,
        notes: notes,
      );

  factory ParentChild.fromJson(Map<String, dynamic> j) => ParentChild(
        id: _s(j['id']),
        programmeId: _s(j['programmeId']),
        programmeName: _s(j['programmeName']),
        institutionName: _s(j['institutionName']),
        name: _s(j['name']),
        group: _s(j['group']),
        externalId: j['externalId'] as String?,
        status: _s(j['status']).isEmpty ? 'ACTIVE' : _s(j['status']),
        notes: _s(j['notes']),
        guardians: _maps(j['guardians'])
            .map((g) => MpGuardian(name: _s(g['name']), phone: _s(g['phone']), primary: g['primary'] == true))
            .toList(),
        isMain: j['isMain'] == true,
        advanceCents: _i(j['advanceCents']),
        arrearsCents: _i(j['arrearsCents']),
        refundHeldCents: _i(j['refundHeldCents']),
        faceEnrolled: j['faceEnrolled'] == true,
        faceEnrolledAt: _date(j['faceEnrolledAt'])?.toLocal(),
        faceCaptures: _i(j['faceCaptures']),
        lastServedOn: _date(j['lastServedDate']),
      );
}

class ParentEntry {
  const ParentEntry({
    required this.guardianId,
    required this.phone,
    required this.name,
    this.otherNames = const [],
    this.children = const [],
  });

  final String guardianId;
  final String phone;
  final String name;

  /// Other names the same number was saved under on other children.
  final List<String> otherNames;
  final List<ParentChild> children;

  int get activeChildren => children.where((c) => c.isActive).length;
  bool get allLeft => children.isNotEmpty && activeChildren == 0;
  int get owedCents => children.fold(0, (s, c) => s + c.arrearsCents);
  int get aheadCents => children.fold(0, (s, c) => s + c.advanceCents);
  int get refundHeldCents => children.fold(0, (s, c) => s + c.refundHeldCents);

  /// What to call them: their name, or their number when none was given.
  String get displayName => name.trim().isEmpty ? mpLocalPhone(phone) : name;

  factory ParentEntry.fromJson(Map<String, dynamic> j) => ParentEntry(
        guardianId: _s(j['guardianId']),
        phone: _s(j['phone']),
        name: _s(j['name']),
        otherNames: (j['otherNames'] is List ? (j['otherNames'] as List).whereType<String>().toList() : const <String>[]),
        children: _maps(j['children']).map(ParentChild.fromJson).toList(),
      );
}

class NoParentChild {
  const NoParentChild({
    required this.id,
    required this.programmeId,
    required this.programmeName,
    required this.institutionName,
    required this.name,
    required this.group,
    this.externalId,
    this.notes = '',
  });

  final String id;
  final String programmeId;
  final String programmeName;
  final String institutionName;
  final String name;
  final String group;
  final String? externalId;
  final String notes;

  MpMember toMember() => MpMember(id: id, name: name, group: group, externalId: externalId, notes: notes);

  factory NoParentChild.fromJson(Map<String, dynamic> j) => NoParentChild(
        id: _s(j['id']),
        programmeId: _s(j['programmeId']),
        programmeName: _s(j['programmeName']),
        institutionName: _s(j['institutionName']),
        name: _s(j['name']),
        group: _s(j['group']),
        externalId: j['externalId'] as String?,
        notes: _s(j['notes']),
      );
}

typedef ParentsProgramme = ({String id, String name, String institutionName, String status, bool guardianPays});

class ParentsView {
  const ParentsView({this.parents = const [], this.children = const [], this.noParent = const [], this.programmes = const []});
  final List<ParentEntry> parents;

  /// Every child on every programme, once each, whoever pays.
  final List<ParentChild> children;
  final List<NoParentChild> noParent;
  final List<ParentsProgramme> programmes;

  factory ParentsView.fromJson(Map<String, dynamic> j) => ParentsView(
        parents: _maps(j['parents']).map(ParentEntry.fromJson).toList(),
        children: _maps(j['children']).map(ParentChild.fromJson).toList(),
        noParent: _maps(j['noParent']).map(NoParentChild.fromJson).toList(),
        programmes: _maps(j['programmes'])
            .map((p) => (
                  id: _s(p['id']),
                  name: _s(p['name']),
                  institutionName: _s(p['institutionName']),
                  status: _s(p['status']),
                  guardianPays: p['guardianPays'] == true,
                ))
            .toList(),
      );
}

/// The quick filters over the list. Each one is a question staff ask.
enum ParentsShow {
  current('Current'),
  owes('Owe money'),
  ahead('Paid ahead'),
  twoNames('Two names'),
  left('Children left'),
  all('Everyone');

  const ParentsShow(this.label);
  final String label;
}

/// The quick filters over the Children view.
enum ChildrenShow {
  current('Current'),
  enrolled('Face enrolled'),
  notEnrolled('Face not enrolled'),
  left('Left'),
  all('Everyone');

  const ChildrenShow(this.label);
  final String label;
}

bool _childMatchesSearch(ParentChild c, String raw) {
  final s = raw.trim().toLowerCase();
  if (s.isEmpty) return true;
  if (RegExp(r'^[\d\s+()-]+$').hasMatch(s)) {
    var d = s.replaceAll(RegExp(r'\D'), '');
    if (d.startsWith('233')) {
      d = d.substring(3);
    } else if (d.startsWith('0')) {
      d = d.substring(1);
    }
    return d.isNotEmpty && (c.guardians.any((g) => _phoneTail(g.phone).contains(d)) || (c.externalId ?? '').contains(s));
  }
  bool has(String x) => x.toLowerCase().contains(s);
  return has(c.name) || has(c.group) || has(c.externalId ?? '') || c.guardians.any((g) => has(g.name));
}

bool _childMatchesShow(ParentChild c, ChildrenShow show) => switch (show) {
      ChildrenShow.current => c.isActive,
      ChildrenShow.enrolled => c.isActive && c.faceEnrolled,
      ChildrenShow.notEnrolled => c.isActive && !c.faceEnrolled,
      ChildrenShow.left => !c.isActive,
      ChildrenShow.all => true,
    };

/// The children the Children view shows: the programme, class and search of
/// [q], and one of the quick filters. In the server's order (class, name).
List<ParentChild> filterChildren(List<ParentChild> children, ParentsQuery q, ChildrenShow show) => children
    .where((c) => q.programmeId == null || c.programmeId == q.programmeId)
    .where((c) => q.group == null || c.group.toLowerCase() == q.group!.toLowerCase())
    .where((c) => _childMatchesSearch(c, q.search) && _childMatchesShow(c, show))
    .toList();

/// How many children each quick filter would show, for the chip counts.
Map<ChildrenShow, int> childrenShowCounts(List<ParentChild> children, ParentsQuery q) => {
      for (final s in ChildrenShow.values) s: filterChildren(children, q.copyWith(search: ''), s).length,
    };

class ParentsQuery {
  const ParentsQuery({this.search = '', this.programmeId, this.group, this.show = ParentsShow.current});
  final String search;
  final String? programmeId;
  final String? group;
  final ParentsShow show;

  ParentsQuery copyWith({String? search, String? Function()? programmeId, String? Function()? group, ParentsShow? show}) =>
      ParentsQuery(
        search: search ?? this.search,
        programmeId: programmeId == null ? this.programmeId : programmeId(),
        group: group == null ? this.group : group(),
        show: show ?? this.show,
      );
}

/// A Ghana number as people say it: +233241112222 is 024 111 2222.
String mpLocalPhone(String e164) {
  final d = e164.replaceAll(RegExp(r'\D'), '');
  if (d.startsWith('233') && d.length == 12) {
    final l = '0${d.substring(3)}';
    return '${l.substring(0, 3)} ${l.substring(3, 6)} ${l.substring(6)}';
  }
  return e164;
}

/// The last nine digits: "0241112222", "+233 24 111 2222" and "241112222"
/// are the same number.
String _phoneTail(String s) {
  final d = s.replaceAll(RegExp(r'\D'), '');
  return d.length > 9 ? d.substring(d.length - 9) : d;
}

/// The children the programme and class filters point at.
List<ParentChild> parentChildrenInScope(ParentEntry p, ParentsQuery q) => p.children
    .where((c) => q.programmeId == null || c.programmeId == q.programmeId)
    .where((c) => q.group == null || c.group.toLowerCase() == q.group!.toLowerCase())
    .toList();

bool _matchesSearch(ParentEntry p, String raw) {
  final s = raw.trim().toLowerCase();
  if (s.isEmpty) return true;
  // Typed digits are a phone number, written any way: "024 111", "+23324111".
  if (RegExp(r'^[\d\s+()-]+$').hasMatch(s)) {
    var d = s.replaceAll(RegExp(r'\D'), '');
    if (d.startsWith('233')) {
      d = d.substring(3);
    } else if (d.startsWith('0')) {
      d = d.substring(1);
    }
    return d.isNotEmpty && _phoneTail(p.phone).contains(d);
  }
  bool has(String x) => x.toLowerCase().contains(s);
  return has(p.name) || p.otherNames.any(has) || p.children.any((c) => has(c.name) || has(c.externalId ?? ''));
}

bool _matchesShow(ParentEntry p, List<ParentChild> scope, ParentsShow show) => switch (show) {
      ParentsShow.current => scope.any((c) => c.isActive),
      ParentsShow.owes => scope.any((c) => c.arrearsCents > 0),
      ParentsShow.ahead => scope.any((c) => c.advanceCents > 0),
      ParentsShow.twoNames => p.otherNames.isNotEmpty,
      ParentsShow.left => scope.isNotEmpty && scope.every((c) => !c.isActive),
      ParentsShow.all => true,
    };

/// The parents the page shows for [q], in the server's order (by name).
List<ParentEntry> filterParents(List<ParentEntry> parents, ParentsQuery q) => parents.where((p) {
      final scope = parentChildrenInScope(p, q);
      if (scope.isEmpty) return false;
      return _matchesSearch(p, q.search) && _matchesShow(p, scope, q.show);
    }).toList();

/// How many parents each quick filter would show, for the chip counts.
Map<ParentsShow, int> parentsShowCounts(List<ParentEntry> parents, ParentsQuery q) => {
      for (final s in ParentsShow.values) s: filterParents(parents, q.copyWith(show: s)).length,
    };

/// Totals over a set of parents, counting each CHILD once: a child with two
/// parents is on both rows, and adding the rows would count their money twice.
({int parents, int children, int owedCents, int owingChildren, int aheadCents}) parentsSummary(
  List<ParentEntry> parents,
  ParentsQuery q,
) {
  final seen = <String, ParentChild>{};
  for (final p in parents) {
    for (final c in parentChildrenInScope(p, q)) {
      seen[c.id] = c;
    }
  }
  final kids = seen.values;
  return (
    parents: parents.length,
    children: kids.where((c) => c.isActive).length,
    owedCents: kids.fold(0, (s, c) => s + c.arrearsCents),
    owingChildren: kids.where((c) => c.arrearsCents > 0).length,
    aheadCents: kids.fold(0, (s, c) => s + c.advanceCents),
  );
}

/// The classes on offer in a programme, for the class filter.
List<String> parentsGroups(ParentsView v, String? programmeId) {
  if (programmeId == null) return const [];
  final out = <String, String>{};
  for (final p in v.parents) {
    for (final c in p.children) {
      if (c.programmeId == programmeId && c.group.isNotEmpty) out.putIfAbsent(c.group.toLowerCase(), () => c.group);
    }
  }
  for (final g in [
    ...v.noParent.where((c) => c.programmeId == programmeId).map((c) => c.group),
    ...v.children.where((c) => c.programmeId == programmeId).map((c) => c.group),
  ]) {
    if (g.isNotEmpty) out.putIfAbsent(g.toLowerCase(), () => g);
  }
  final list = out.values.toList()..sort(_naturalCompare);
  return list;
}

/// "Basic 2" before "Basic 10".
int _naturalCompare(String a, String b) {
  final re = RegExp(r'^(.*?)(\d+)\s*$');
  final ma = re.firstMatch(a);
  final mb = re.firstMatch(b);
  if (ma != null && mb != null && ma.group(1)!.toLowerCase() == mb.group(1)!.toLowerCase()) {
    return int.parse(ma.group(2)!).compareTo(int.parse(mb.group(2)!));
  }
  return a.toLowerCase().compareTo(b.toLowerCase());
}

class MealParentsRepository {
  MealParentsRepository(this._api);
  final ApiClient _api;

  Future<ParentsView> parents() => _api.get<ParentsView>(
        '/meal-programmes/parents',
        parse: (d) => ParentsView.fromJson(d as Map<String, dynamic>),
      );
}

final mealParentsRepositoryProvider =
    Provider<MealParentsRepository>((ref) => MealParentsRepository(ref.watch(apiClientProvider)));

final mealParentsProvider = FutureProvider.autoDispose<ParentsView>(
  (ref) => ref.watch(mealParentsRepositoryProvider).parents(),
);
