import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';

/// The attendance report (`GET /meal-programmes/programmes/:id/attendance`):
/// who ate and who did not, over a day, a week, a month or any stretch up to a
/// year. Worked out on the server from the serving list; nothing is stored.
///
/// A day counts only when meals were served on it. A serving day with no meal
/// recorded for anyone (a holiday, the school shut) is not counted, so nobody is
/// marked absent for it.

int _i(dynamic v) => v is num ? v.toInt() : 0;
String _s(dynamic v) => v is String ? v : '';
List<Map<String, dynamic>> _maps(dynamic v) => v is List ? v.whereType<Map<String, dynamic>>().toList() : const [];

enum AttendanceDayKind {
  served('SERVED'),
  noMeals('NO_MEALS'),
  notYet('NOT_YET'),
  off('OFF'),
  outside('OUTSIDE'),
  future('FUTURE');

  const AttendanceDayKind(this.wire);
  final String wire;
  static AttendanceDayKind fromWire(String? v) =>
      AttendanceDayKind.values.firstWhere((k) => k.wire == v, orElse: () => AttendanceDayKind.off);

  bool get counted => this == AttendanceDayKind.served;

  /// What a day that did not count was, in a word or two.
  String get note => switch (this) {
        AttendanceDayKind.served => '',
        AttendanceDayKind.noMeals => 'No meals recorded',
        AttendanceDayKind.notYet => 'Nothing served yet',
        AttendanceDayKind.off => 'Not a serving day',
        AttendanceDayKind.outside => 'Outside the programme',
        AttendanceDayKind.future => 'Still to come',
      };
}

class AttendanceDay {
  const AttendanceDay({required this.date, required this.kind, this.served = 0, this.expected = 0, this.missed = 0});
  final String date;
  final AttendanceDayKind kind;
  final int served;
  final int expected;
  final int missed;
  DateTime get day => DateTime.parse(date);
}

class AttendanceTally {
  const AttendanceTally({this.served = 0, this.expected = 0, this.missed = 0, this.rate});
  final int served;
  final int expected;
  final int missed;

  /// Whole per cent, or null when nothing was expected.
  final int? rate;
}

/// One mark per day in the register: ate every meal, some, none, not on the
/// programme that day, or a day that did not count.
enum AttendanceMark { ate, some, missed, notOnList, notCounted }

AttendanceMark _mark(String c) => switch (c) {
      'Y' => AttendanceMark.ate,
      'P' => AttendanceMark.some,
      'N' => AttendanceMark.missed,
      '.' => AttendanceMark.notOnList,
      _ => AttendanceMark.notCounted,
    };

class AttendancePerson extends AttendanceTally {
  const AttendancePerson({
    required this.memberId,
    required this.name,
    required this.group,
    this.active = true,
    super.served,
    super.expected,
    super.missed,
    super.rate,
    this.lastAte,
    this.marks,
  });
  final String memberId;
  final String name;
  final String group;
  final bool active;
  final String? lastAte;

  /// One per day of the report, or null for a stretch too long to draw.
  final List<AttendanceMark>? marks;
}

class AttendanceGroup extends AttendanceTally {
  const AttendanceGroup({required this.group, this.people = 0, super.served, super.expected, super.missed, super.rate});
  final String group;
  final int people;
}

class AttendanceReport {
  const AttendanceReport({
    required this.programmeId,
    required this.programmeName,
    required this.institutionName,
    required this.from,
    required this.to,
    required this.today,
    this.isSchool = true,
    this.slots = const [],
    this.slotId,
    this.group,
    this.allGroups = const [],
    this.mealsPerDay = 1,
    this.days = const [],
    this.totals = const AttendanceTally(),
    this.countedDays = 0,
    this.noMealDays = 0,
    this.people = 0,
    this.neverMissed = 0,
    this.neverAte = 0,
    this.groups = const [],
    this.persons = const [],
  });
  final String programmeId;
  final String programmeName;
  final String institutionName;
  final String from;
  final String to;
  final String today;
  final bool isSchool;
  final List<({String id, String name})> slots;
  final String? slotId;

  /// The one class reported on, or null for everyone.
  final String? group;

  /// Every class on the programme, for the class filter.
  final List<String> allGroups;
  final int mealsPerDay;
  final List<AttendanceDay> days;
  final AttendanceTally totals;
  final int countedDays;
  final int noMealDays;
  final int people;
  final int neverMissed;
  final int neverAte;
  final List<AttendanceGroup> groups;
  final List<AttendancePerson> persons;

  bool get hasMarks => persons.isNotEmpty && persons.first.marks != null;
  bool get singleDay => from == to;

  factory AttendanceReport.fromJson(Map<String, dynamic> j) {
    final p = j['programme'] is Map<String, dynamic> ? j['programme'] as Map<String, dynamic> : const <String, dynamic>{};
    final t = j['totals'] is Map<String, dynamic> ? j['totals'] as Map<String, dynamic> : const <String, dynamic>{};
    int? rate(dynamic v) => v is num ? v.toInt() : null;
    return AttendanceReport(
      programmeId: _s(p['id']),
      programmeName: _s(p['name']),
      institutionName: _s(p['institutionName']),
      isSchool: _s(p['institutionType']) != 'COMPANY',
      from: _s(j['from']),
      to: _s(j['to']),
      today: _s(j['today']),
      slots: _maps(j['slots']).map((s) => (id: _s(s['id']), name: _s(s['name']))).toList(),
      slotId: j['slotId'] as String?,
      group: j['group'] as String?,
      allGroups: j['allGroups'] is List ? (j['allGroups'] as List).whereType<String>().toList() : const [],
      mealsPerDay: _i(j['mealsPerDay']) == 0 ? 1 : _i(j['mealsPerDay']),
      days: _maps(j['days'])
          .map((d) => AttendanceDay(
                date: _s(d['date']),
                kind: AttendanceDayKind.fromWire(d['kind'] as String?),
                served: _i(d['served']),
                expected: _i(d['expected']),
                missed: _i(d['missed']),
              ))
          .toList(),
      totals: AttendanceTally(served: _i(t['served']), expected: _i(t['expected']), missed: _i(t['missed']), rate: rate(t['rate'])),
      countedDays: _i(t['countedDays']),
      noMealDays: _i(t['noMealDays']),
      people: _i(t['people']),
      neverMissed: _i(t['neverMissed']),
      neverAte: _i(t['neverAte']),
      groups: _maps(j['groups'])
          .map((g) => AttendanceGroup(
                group: _s(g['group']),
                people: _i(g['people']),
                served: _i(g['served']),
                expected: _i(g['expected']),
                missed: _i(g['missed']),
                rate: rate(g['rate']),
              ))
          .toList(),
      persons: _maps(j['people'])
          .map((x) => AttendancePerson(
                memberId: _s(x['memberId']),
                name: _s(x['name']),
                group: _s(x['group']),
                active: x['status'] != 'INACTIVE',
                served: _i(x['served']),
                expected: _i(x['expected']),
                missed: _i(x['missed']),
                rate: rate(x['rate']),
                lastAte: x['lastAte'] as String?,
                marks: x['marks'] is String ? (x['marks'] as String).split('').map(_mark).toList() : null,
              ))
          .toList(),
    );
  }
}

typedef AttendanceQuery = ({String programmeId, String from, String to, String? slotId, String? group});

class MealAttendanceRepository {
  MealAttendanceRepository(this._api);
  final ApiClient _api;

  Future<AttendanceReport> report(AttendanceQuery q) => _api.get<AttendanceReport>(
        '/meal-programmes/programmes/${q.programmeId}/attendance',
        query: {'from': q.from, 'to': q.to, if (q.slotId != null) 'slotId': q.slotId!, if (q.group != null) 'group': q.group!},
        parse: (d) => AttendanceReport.fromJson(d as Map<String, dynamic>),
      );
}

final mealAttendanceRepositoryProvider =
    Provider<MealAttendanceRepository>((ref) => MealAttendanceRepository(ref.watch(apiClientProvider)));

final mealAttendanceProvider = FutureProvider.autoDispose.family<AttendanceReport, AttendanceQuery>(
  (ref, q) => ref.watch(mealAttendanceRepositoryProvider).report(q),
);
