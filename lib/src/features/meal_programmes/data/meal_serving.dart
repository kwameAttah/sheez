import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/providers.dart';
import '../../auth/application/auth_controller.dart';
import '../../offline/data/offline_db.dart';

/// Step 3 of Meal programmes: the serving list for one day and meal slot, and
/// the queue that keeps a check-in when the internet drops.
///
/// The rule the whole file exists for: a tap on Serve is NEVER lost and NEVER
/// counted twice. It is written to the device first, sent when it can be, and
/// the server answers a repeat with the first serving. A check-in the server
/// refuses is kept on screen with its reason until a person dismisses it —
/// unlike the till's offline queue, which parks failures out of sight.

class ServeRow {
  const ServeRow({
    required this.memberId,
    required this.name,
    required this.group,
    this.advanceCents = 0,
    this.arrearsCents = 0,
    this.funding = 'NO_FUNDS',
    this.servingId,
    this.servedAt,
    this.servedBy,
    this.servedUnpaid = false,
    this.orderedDish,
    this.codes = const [],
    this.hasPhoto = false,
  });

  /// What a scan can match (their QR code, their card), already normalised.
  final List<String> codes;
  final bool hasPhoto;

  /// What this person ordered for the meal, on a programme counted by order.
  final String? orderedDish;
  final String memberId;
  final String name;
  final String group;
  final int advanceCents;
  final int arrearsCents;

  /// COVERED, PART_COVERED or NO_FUNDS, before this meal.
  final String funding;
  final String? servingId;
  final DateTime? servedAt;
  final String? servedBy;
  final bool servedUnpaid;

  bool get isServed => servingId != null;

  factory ServeRow.fromJson(Map<String, dynamic> j) {
    final s = j['served'] is Map<String, dynamic> ? j['served'] as Map<String, dynamic> : null;
    return ServeRow(
      memberId: j['memberId'] as String? ?? '',
      name: j['name'] as String? ?? '',
      group: j['group'] as String? ?? '',
      advanceCents: (j['advanceCents'] as num?)?.toInt() ?? 0,
      arrearsCents: (j['arrearsCents'] as num?)?.toInt() ?? 0,
      funding: j['funding'] as String? ?? 'NO_FUNDS',
      servingId: s?['id'] as String?,
      servedAt: s?['at'] is String ? DateTime.tryParse(s!['at'] as String)?.toLocal() : null,
      servedBy: s?['by'] as String?,
      servedUnpaid: ((s?['arrearsCents'] as num?)?.toInt() ?? 0) > 0,
      orderedDish: j['orderedDish'] as String?,
      codes: j['codes'] is List ? (j['codes'] as List).whereType<String>().toList() : const [],
      hasPhoto: j['hasPhoto'] == true,
    );
  }
}

class ServeRegister {
  const ServeRegister({
    required this.date,
    required this.slotId,
    required this.slotName,
    required this.priceCents,
    this.guardianPays = true,
    this.rows = const [],
    this.groups = const [],
    this.paidAndAte = 0,
    this.unpaidAndAte = 0,
    this.paidAndAbsent = 0,
    this.noPaymentNoMeal = 0,
  });
  final String date;
  final String slotId;
  final String slotName;
  final int priceCents;
  final bool guardianPays;
  final List<ServeRow> rows;
  final List<String> groups;
  final int paidAndAte;
  final int unpaidAndAte;
  final int paidAndAbsent;
  final int noPaymentNoMeal;

  int get served => paidAndAte + unpaidAndAte;

  factory ServeRegister.fromJson(Map<String, dynamic> j) {
    final slot = j['slot'] as Map<String, dynamic>? ?? const {};
    final t = j['totals'] as Map<String, dynamic>? ?? const {};
    int n(String k) => (t[k] as num?)?.toInt() ?? 0;
    return ServeRegister(
      date: j['date'] as String? ?? '',
      slotId: slot['id'] as String? ?? '',
      slotName: slot['name'] as String? ?? '',
      priceCents: (slot['priceCents'] as num?)?.toInt() ?? 0,
      guardianPays: j['guardianPays'] as bool? ?? true,
      rows: (j['rows'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(ServeRow.fromJson)
          .toList(),
      groups: (j['groups'] as List? ?? const []).whereType<String>().toList(),
      paidAndAte: n('paidAndAte'),
      unpaidAndAte: n('unpaidAndAte'),
      paidAndAbsent: n('paidAndAbsent'),
      noPaymentNoMeal: n('noPaymentNoMeal'),
    );
  }
}

/// One check-in held on the device.
class ServeEvent {
  const ServeEvent({
    required this.clientEventId,
    required this.programmeId,
    required this.memberId,
    required this.memberName,
    required this.date,
    required this.slotId,
    required this.servedAt,
    this.failed = false,
    this.message,
  });
  final String clientEventId;
  final String programmeId;
  final String memberId;
  final String memberName;
  final String date;
  final String slotId;
  final String servedAt;

  /// The server refused it. It stays, with [message], until dismissed.
  final bool failed;
  final String? message;

  ServeEvent asFailed(String why) => ServeEvent(
        clientEventId: clientEventId,
        programmeId: programmeId,
        memberId: memberId,
        memberName: memberName,
        date: date,
        slotId: slotId,
        servedAt: servedAt,
        failed: true,
        message: why,
      );

  Map<String, dynamic> toJson() => {
        'clientEventId': clientEventId,
        'programmeId': programmeId,
        'memberId': memberId,
        'memberName': memberName,
        'date': date,
        'slotId': slotId,
        'servedAt': servedAt,
        'failed': failed,
        'message': message,
      };

  factory ServeEvent.fromJson(Map<dynamic, dynamic> j) => ServeEvent(
        clientEventId: j['clientEventId'] as String? ?? '',
        programmeId: j['programmeId'] as String? ?? '',
        memberId: j['memberId'] as String? ?? '',
        memberName: j['memberName'] as String? ?? '',
        date: j['date'] as String? ?? '',
        slotId: j['slotId'] as String? ?? '',
        servedAt: j['servedAt'] as String? ?? '',
        failed: j['failed'] == true,
        message: j['message'] as String?,
      );
}

/// Where queued check-ins live between app starts.
abstract class ServeQueueStore {
  Future<List<ServeEvent>> load();
  Future<void> save(List<ServeEvent> events);
}

/// Hive (IndexedDB on web), one box per store so a shared tablet never mixes
/// two stores' check-ins.
class HiveServeQueueStore implements ServeQueueStore {
  HiveServeQueueStore(this.tenantId);
  final String tenantId;
  static const _box = 'mpServeQueue';
  static const _key = 'events';

  @override
  Future<List<ServeEvent>> load() async {
    await OfflineDb.init();
    final box = await OfflineDb.openBox(tenantId, _box);
    final raw = box.get(_key);
    if (raw is! List) return [];
    return raw.whereType<Map>().map(ServeEvent.fromJson).where((e) => e.clientEventId.isNotEmpty).toList();
  }

  @override
  Future<void> save(List<ServeEvent> events) async {
    await OfflineDb.init();
    final box = await OfflineDb.openBox(tenantId, _box);
    await box.put(_key, events.map((e) => e.toJson()).toList());
  }
}

class MemoryServeQueueStore implements ServeQueueStore {
  List<ServeEvent> events = [];
  @override
  Future<List<ServeEvent>> load() async => List.of(events);
  @override
  Future<void> save(List<ServeEvent> e) async => events = List.of(e);
}

final serveQueueStoreProvider = Provider<ServeQueueStore>((ref) {
  final tenantId = ref.watch(currentTenantIdProvider);
  return tenantId == null ? MemoryServeQueueStore() : HiveServeQueueStore(tenantId);
});

class MealServingRepository {
  MealServingRepository(this._api);
  final ApiClient _api;

  Future<ServeRegister> register(String programmeId, String date, String slotId) => _api.get<ServeRegister>(
        '/meal-programmes/programmes/$programmeId/register',
        query: {'date': date, 'slotId': slotId},
        parse: (d) => ServeRegister.fromJson(d as Map<String, dynamic>),
      );

  /// One answer per event, keyed by its id: SERVED, DUPLICATE, REFUSED, RETRY.
  Future<Map<String, ({String outcome, String? message})>> serveBatch(
    String programmeId,
    List<ServeEvent> events,
  ) =>
      _api.post(
        '/meal-programmes/programmes/$programmeId/serve/batch',
        body: {
          'items': [
            for (final e in events)
              {
                'memberId': e.memberId,
                'date': e.date,
                'slotId': e.slotId,
                'clientEventId': e.clientEventId,
                'servedAt': e.servedAt,
              },
          ],
        },
        parse: (d) => {
          for (final r in ((d as Map<String, dynamic>)['results'] as List? ?? const []).whereType<Map<String, dynamic>>())
            r['clientEventId'] as String: (outcome: r['outcome'] as String? ?? 'RETRY', message: r['message'] as String?),
        },
      );

  Future<void> reverse(String servingId, String reason) => _api.post<void>(
        '/meal-programmes/servings/$servingId/reverse',
        body: {'reason': reason},
        parse: (_) {},
      );
}

final mealServingRepositoryProvider = Provider<MealServingRepository>(
  (ref) => MealServingRepository(ref.watch(apiClientProvider)),
);

/// The check-ins waiting on this device, and the ones the server refused.
class ServeQueueNotifier extends Notifier<List<ServeEvent>> {
  static const flushEvery = Duration(seconds: 20);
  bool _loaded = false;
  bool _flushing = false;
  Timer? _timer;

  @override
  List<ServeEvent> build() {
    _timer = Timer.periodic(flushEvery, (_) => flush());
    ref.onDispose(() => _timer?.cancel());
    _restore();
    return const [];
  }

  Future<void> _restore() async {
    try {
      final saved = await ref.read(serveQueueStoreProvider).load();
      // Anything added while loading is kept, in front of nothing: merge by id.
      final ids = state.map((e) => e.clientEventId).toSet();
      state = [...saved.where((e) => !ids.contains(e.clientEventId)), ...state];
    } catch (_) {
      // A device with no storage still serves; it just cannot survive a reload.
    }
    _loaded = true;
    unawaited(flush());
  }

  Future<void> _persist() async {
    try {
      await ref.read(serveQueueStoreProvider).save(state);
    } catch (_) {}
  }

  List<ServeEvent> get pending => state.where((e) => !e.failed).toList();
  List<ServeEvent> get failed => state.where((e) => e.failed).toList();

  /// Record a meal handed over. Returns at once; sending happens behind it.
  Future<void> add({
    required String programmeId,
    required String memberId,
    required String memberName,
    required String date,
    required String slotId,
  }) async {
    final already = state.any((e) => !e.failed && e.programmeId == programmeId && e.memberId == memberId && e.date == date && e.slotId == slotId);
    if (already) return;
    state = [
      ...state,
      ServeEvent(
        clientEventId: const Uuid().v4(),
        programmeId: programmeId,
        memberId: memberId,
        memberName: memberName,
        date: date,
        slotId: slotId,
        servedAt: DateTime.now().toUtc().toIso8601String(),
      ),
    ];
    await _persist();
    unawaited(flush());
  }

  Future<void> dismiss(String clientEventId) async {
    state = state.where((e) => e.clientEventId != clientEventId).toList();
    await _persist();
  }

  /// Send what is waiting. True when at least one check-in reached the server.
  Future<bool> flush() async {
    if (_flushing || !_loaded) return false;
    final waiting = pending;
    if (waiting.isEmpty) return false;
    _flushing = true;
    var sentAny = false;
    try {
      final byProgramme = <String, List<ServeEvent>>{};
      for (final e in waiting) {
        byProgramme.putIfAbsent(e.programmeId, () => []).add(e);
      }
      for (final entry in byProgramme.entries) {
        Map<String, ({String outcome, String? message})> results;
        try {
          results = await ref.read(mealServingRepositoryProvider).serveBatch(entry.key, entry.value.take(200).toList());
        } on ApiException catch (e) {
          if (e.isNetworkError || (e.statusCode ?? 500) >= 500) continue; // still offline: keep them
          // The whole request was refused (signed out, feature off, no access):
          // say so on each one rather than retry for ever in silence.
          final why = e.message;
          state = [for (final x in state) entry.value.any((v) => v.clientEventId == x.clientEventId) ? x.asFailed(why) : x];
          continue;
        } catch (_) {
          continue;
        }
        final next = <ServeEvent>[];
        for (final x in state) {
          final r = results[x.clientEventId];
          if (r == null) {
            next.add(x);
          } else if (r.outcome == 'SERVED' || r.outcome == 'DUPLICATE') {
            sentAny = true; // stored on the server: drop it from the device
          } else if (r.outcome == 'REFUSED') {
            next.add(x.asFailed(r.message ?? 'Could not be recorded'));
          } else {
            next.add(x);
          }
        }
        state = next;
      }
      await _persist();
    } finally {
      _flushing = false;
    }
    if (sentAny) ref.invalidate(serveRegisterProvider);
    return sentAny;
  }
}

final serveQueueProvider = NotifierProvider<ServeQueueNotifier, List<ServeEvent>>(ServeQueueNotifier.new);

/// Key: `programmeId|date|slotId`.
final serveRegisterProvider = FutureProvider.autoDispose.family<ServeRegister, String>((ref, key) {
  final p = key.split('|');
  return ref.watch(mealServingRepositoryProvider).register(p[0], p[1], p[2]);
});
