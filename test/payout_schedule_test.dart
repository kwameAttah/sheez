import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/payouts/application/payout_schedule.dart';
import 'package:foodbase_mobile/src/features/payouts/data/payout_repository.dart';

PayoutConfig cfg({
  bool enabled = true,
  bool withMomo = true,
  String cadence = 'EVERY_N_HOURS',
  int everyHours = 6,
  int hourOfDay = 0,
  int minPayoutCents = 1000,
  DateTime? lastSweepAt,
}) =>
    PayoutConfig.fromJson({
      'enabled': enabled,
      'schedule': {
        'cadence': cadence,
        'everyHours': everyHours,
        'hourOfDay': hourOfDay,
      },
      'platformFeePercent': 0,
      'minPayoutCents': minPayoutCents,
      'lastSweepAt': lastSweepAt?.toIso8601String(),
      if (withMomo)
        'momo': {
          'network': 'MTN',
          'phone': '0553617445',
          'accountName': 'Vanessa Ackom-Mensah',
          'recipientCode': 'RCP_x',
        },
    });

PayoutBalance bal(int pendingCents) => PayoutBalance.fromJson({
      'pendingCents': pendingCents,
      'lifetimePaidCents': 0,
    });

void main() {
  group('payoutScheduleLabel — never shows a date that would be a lie', () {
    test('payouts off says so, even with money pending', () {
      expect(
        payoutScheduleLabel(cfg(enabled: false), bal(5000)),
        'Automatic payouts are off.',
      );
    });

    test('no momo number on file asks for one', () {
      expect(
        payoutScheduleLabel(cfg(withMomo: false), bal(5000)),
        contains('Add your mobile-money number'),
      );
    });

    test('nothing pending does not promise a payout', () {
      expect(
        payoutScheduleLabel(cfg(), bal(0)),
        'Nothing waiting. Payouts run every 6 hours.',
      );
    });

    // The live Smoovie case: GH₵14.70 owed against a GH₵10 minimum would pay out,
    // but a shop sitting BELOW the minimum must not be told a date — it will not go
    // out on that date, and the shop would (rightly) think it had been cheated.
    test('below the minimum explains the wait instead of naming a date', () {
      final label = payoutScheduleLabel(cfg(minPayoutCents: 5000), bal(1470));
      expect(label, contains('Waiting to reach the GH₵50.00 minimum'));
      expect(label, contains('GH₵14.70 so far'));
      expect(label, isNot(contains('Next payout')));
    });
  });

  group('nextSweepAt — mirrors the server computeNextSweep', () {
    test('EVERY_N_HOURS counts from the last sweep', () {
      final last = DateTime.utc(2026, 7, 13, 16, 29);
      final next = nextSweepAt(
        cfg(everyHours: 6, lastSweepAt: last),
        now: DateTime.utc(2026, 7, 13, 18),
      );
      expect(next, DateTime.utc(2026, 7, 13, 22, 29));
    });

    // Never swept = no anchor to count from. The server would sweep it on the next
    // run, so we must not invent an instant.
    test('EVERY_N_HOURS with no previous sweep has no nameable instant', () {
      expect(nextSweepAt(cfg(lastSweepAt: null)), isNull);
      expect(
        payoutScheduleLabel(cfg(lastSweepAt: null), bal(2000)),
        'Goes out with the next run (every 6 hours).',
      );
    });

    test('DAILY before the hour is today; after it, tomorrow', () {
      expect(
        nextSweepAt(
          cfg(cadence: 'DAILY', hourOfDay: 9),
          now: DateTime.utc(2026, 7, 14, 6),
        ),
        DateTime.utc(2026, 7, 14, 9),
      );
      expect(
        nextSweepAt(
          cfg(cadence: 'DAILY', hourOfDay: 9),
          now: DateTime.utc(2026, 7, 14, 10),
        ),
        DateTime.utc(2026, 7, 15, 9),
      );
    });

    // A schedule whose moment has passed with no sweep (the shop was below the
    // minimum, or the gateway was unfunded) must not render as a past date.
    test('an overdue sweep reads as due now, not as a stale date', () {
      final label = payoutScheduleLabel(
        cfg(everyHours: 6, lastSweepAt: DateTime.utc(2026, 7, 10)),
        bal(2000),
        now: DateTime.utc(2026, 7, 14),
      );
      expect(label, 'Due now — goes out with the next run.');
    });
  });
}
