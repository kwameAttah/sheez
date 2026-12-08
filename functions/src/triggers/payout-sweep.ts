import { onSchedule } from 'firebase-functions/v2/scheduler';
import { logger } from 'firebase-functions/v2';

/**
 * Scheduled payout sweep.
 *
 * Runs hourly and pokes the server's internal sweep endpoint, which transfers
 * each due tenant's accumulated central-account balance to the owner's momo.
 * All the money logic (key resolution, decryption, ledger) stays in the server
 * (Cloud Run); this function is just the timer + a shared-secret call.
 *
 * Severity is the alerting contract: a run in which any tenant is `blocked` (the
 * central Paystack balance cannot fund the transfer) or `failed` logs at ERROR, so
 * `severity>=ERROR` in Logs Explorer finds it and a log-based metric can page on it.
 * Only a clean run logs at INFO.
 *
 * Config (function env vars):
 *   - PAYOUT_SWEEP_SECRET — must match the server's value; the call is rejected
 *     without it (and this function no-ops if it is unset).
 *   - PAYOUT_SWEEP_URL — override the endpoint; defaults to the hosting rewrite.
 */
export const payoutSweep = onSchedule(
  {
    schedule: 'every 60 minutes',
    region: 'us-central1',
    timeoutSeconds: 300,
    memory: '256MiB',
    // Injected from Cloud Secret Manager into process.env at runtime; must
    // match the server's PAYOUT_SWEEP_SECRET (set 2026-07-07). Survives
    // redeploys — unlike a manually gcloud-set env var.
    secrets: ['PAYOUT_SWEEP_SECRET'],
  },
  async () => {
    const secret = process.env.PAYOUT_SWEEP_SECRET;
    if (!secret) {
      logger.warn('payout-sweep: PAYOUT_SWEEP_SECRET not set; skipping');
      return;
    }
    const url =
      process.env.PAYOUT_SWEEP_URL ||
      'https://sheez-app.web.app/api/internal/payout/sweep';

    try {
      const resp = await fetch(url, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-payout-secret': secret },
        body: '{}',
      });
      const text = await resp.text();
      if (!resp.ok) {
        logger.error('payout-sweep: server returned an error', {
          status: resp.status,
          body: text.slice(0, 500),
        });
        return;
      }

      // A sweep in which shops are owed money and CANNOT be paid is an error, even
      // though the HTTP call succeeded. Logging that at INFO (as this did) is how a
      // gateway with an empty balance failed every payout for a day while every
      // dashboard stayed green. `blocked` = the central Paystack balance could not
      // fund them; `failed` = Paystack rejected them.
      let summary: any = null;
      try {
        summary = JSON.parse(text)?.data;
      } catch {
        // Not JSON — fall through to the info log below.
      }
      if (summary && ((summary.blocked ?? 0) > 0 || (summary.failed ?? 0) > 0)) {
        logger.error('payout-sweep: tenants could not be paid', {
          blocked: summary.blocked,
          failed: summary.failed,
          swept: summary.swept,
          gateway: summary.gateway,
          hint:
            'The central Paystack balance may be empty: Paystack Ghana auto-settles collections to the bank ' +
            'unless the business is on "Manual payouts", and transfers spend the balance (amount + GH₵1 fee).',
        });
        return;
      }
      logger.info('payout-sweep: done', { body: text.slice(0, 1000) });
    } catch (err) {
      logger.error('payout-sweep: request failed', { error: String(err) });
    }
  },
);
