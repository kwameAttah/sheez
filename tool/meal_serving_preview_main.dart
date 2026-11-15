// Local-only harness (not shipped): the meal serving screen under each check-in
// method, with sample people and no backend.
//   flutter run -d chrome -t tool/meal_serving_preview_main.dart
// Query: ?method=qr|card|photo|list|terminal  &day=off (a day not served)
// Sample codes to type into the scan field (then Enter): FBMAMA2345,
// FBMKOJO678, FBMYAW4455, FBMEFUA999 (already served), anything else = unknown.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:foodbase_mobile/src/core/theme/app_theme.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_checkin.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_programmes_models.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_programmes_repository.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_serving.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/presentation/serving_page.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';

class _Serving implements MealServingRepository {
  @override
  Future<Map<String, ({String outcome, String? message})>> serveBatch(String programmeId, List<ServeEvent> events) async =>
      {for (final e in events) e.clientEventId: (outcome: 'SERVED', message: null)};
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CheckIn implements MealCheckInRepository {
  _CheckIn(this.current);
  final CheckInMethod current;
  @override
  Future<CheckInMethod> method() async => current;
  @override
  Future<Uint8List> photo(String memberId) async => Uint8List(0);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _people = [
  ['ama', 'Ama Owusu', 'Class 4', 'FBMAMA2345', 5000],
  ['kojo', 'Kojo Owusu', 'Class 4', 'FBMKOJO678', 0],
  ['yaw', 'Yaw Boateng', 'Class 5', 'FBMYAW4455', 12500],
  ['adwoa', 'Adwoa Asante', 'Class 5', 'FBMADWOA12', 2500],
  ['kwame', 'Kwame Mensah', 'Class 6', 'FBMKWAME77', 7500],
  ['esi', 'Esi Darko', 'Class 6', 'FBMESI0009', 0],
];

void main() {
  final q = Uri.base.queryParameters;
  final method = CheckInMethod.values.firstWhere((m) => m.name == q['method'], orElse: () => CheckInMethod.qr);
  // A Wednesday, or the Sunday after it.
  final now = q['day'] == 'off' ? DateTime(2027, 1, 17, 12) : DateTime(2027, 1, 13, 12);
  final programme = MpProgramme.fromJson({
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
    'checklist': {'ready': true, 'activeMembers': 7, 'items': []},
  });
  // Terminal preview: every second refresh, the "terminal" checks one more
  // person in, so the live monitor has something to announce.
  var calls = 0;
  ServeRegister register(String date) {
    final arrived = method == CheckInMethod.terminal ? (calls++ ~/ 2).clamp(0, _people.length) : 0;
    return ServeRegister.fromJson({
        'date': date,
        'slot': {'id': 's1', 'name': 'Lunch', 'priceCents': 2500},
        'guardianPays': true,
        'groups': ['Class 4', 'Class 5', 'Class 6'],
        'rows': [
          for (final p in _people)
            {
              'memberId': p[0],
              'name': p[1],
              'group': p[2],
              'advanceCents': p[4],
              'funding': p[4] == 0 ? 'NO_FUNDS' : 'COVERED',
              'served': _people.indexOf(p) < arrived
                  ? {'id': 's${p[0]}', 'at': DateTime.utc(2027, 1, 13, 12, 6 + _people.indexOf(p)).toIso8601String(), 'by': 'Canteen door', 'appliedAdvanceCents': 2500, 'arrearsCents': 0}
                  : null,
              'codes': [p[3]],
            },
          {
            'memberId': 'efua',
            'name': 'Efua Mensah',
            'group': 'Class 4',
            'funding': 'NO_FUNDS',
            'codes': ['FBMEFUA999'],
            'served': {'id': 'x', 'at': '2027-01-13T12:05:00.000Z', 'by': 'Akosua', 'appliedAdvanceCents': 0, 'arrearsCents': 2500},
          },
        ],
        'totals': {'eligible': 7, 'served': 1},
      });
  }
  runApp(ProviderScope(
    overrides: [
      permissionsProvider.overrideWithValue(const Permissions(isAdmin: false, keys: {'meal_programmes.serve'})),
      mealServingRepositoryProvider.overrideWithValue(_Serving()),
      serveQueueStoreProvider.overrideWithValue(MemoryServeQueueStore()),
      mealCheckInRepositoryProvider.overrideWithValue(_CheckIn(method)),
      mpProgrammeProvider('p1').overrideWith((ref) async => programme),
      serveRegisterProvider.overrideWith((ref, key) async => register(key.split('|')[1])),
    ],
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: ServingPage(programmeId: 'p1', now: now),
    ),
  ));
}
