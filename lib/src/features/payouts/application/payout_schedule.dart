import '../../../core/utils/formatters.dart';
import '../data/payout_repository.dart';

/// When does the shop's money next go out?
///
/// This is computed from the live schedule, NOT read from the server's stored
/// `nextSweepAt`, and that is deliberate. `nextSweepAt` is written only inside a
/// successful capture transaction, which means it is:
///
///   * null until the shop's very first payout actually goes out,
///   * never rewritten when a sweep skips (below the minimum, gateway unfunded),
///   * never recomputed when platform staff change the cadence.
///
/// Showing it to a shop owner would routinely say "next payout: 3 days ago". So we
/// mirror the server's `computeNextSweep()` here, and in every case where a date
/// would be a lie, we say the true thing instead — "waiting to reach the minimum",
/// "payouts are off" — because a wrong date about someone's money is worse than no
/// date at all.
String payoutScheduleLabel(
  PayoutConfig cfg,
  PayoutBalance balance, {
  DateTime? now,
}) {
  final at = now ?? DateTime.now();
  final pending = balance.pendingCents;

  if (!cfg.enabled) return 'Automatic payouts are off.';
  if (cfg.momo == null) {
    return 'Add your mobile-money number below to start receiving payouts.';
  }

  final cadence = cfg.schedule.cadence == 'EVERY_N_HOURS'
      ? 'every ${cfg.schedule.everyHours} hours'
      : 'once a day';

  if (pending <= 0) return 'Nothing waiting. Payouts run $cadence.';
  if (pending < cfg.minPayoutCents) {
    return 'Waiting to reach the ${money(cfg.minPayoutCents)} minimum — '
        '${money(pending)} so far. Payouts run $cadence.';
  }

  final next = nextSweepAt(cfg, now: at);
  if (next == null) return 'Goes out with the next run ($cadence).';
  if (!next.isAfter(at)) return 'Due now — goes out with the next run.';
  return 'Next payout: ${Formatters.dateTime(next)}';
}

/// Mirrors the server's `computeNextSweep` (payout.service.ts).
///
/// Null means "we cannot name an instant" — an EVERY_N_HOURS shop that has never
/// been swept has no anchor to count from, so its money simply goes out on the next
/// scheduled run. `hourOfDay` is UTC (Accra == UTC), so the daily branch is built in
/// UTC and converted to local only at formatting time.
DateTime? nextSweepAt(PayoutConfig cfg, {DateTime? now}) {
  final at = (now ?? DateTime.now()).toUtc();

  if (cfg.schedule.cadence == 'EVERY_N_HOURS') {
    final last = cfg.lastSweepAt;
    if (last == null) return null;
    return last.toUtc().add(Duration(hours: cfg.schedule.everyHours));
  }

  final todayAtHour = DateTime.utc(at.year, at.month, at.day, cfg.schedule.hourOfDay);
  return at.isBefore(todayAtHour)
      ? todayAtHour
      : todayAtHour.add(const Duration(days: 1));
}

String money(int cents) => 'GH₵${(cents / 100).toStringAsFixed(2)}';
