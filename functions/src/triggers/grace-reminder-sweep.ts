import { onSchedule } from 'firebase-functions/v2/scheduler';
import { logger } from 'firebase-functions/v2';

/**
 * Scheduled grace-period SMS reminders.
 *
 * Runs once a day and pokes the server's internal sweep endpoint, which texts
 * every store whose trial/subscription has lapsed but whose access is not yet
 * paused. All the logic (who is due, what it says, the log, the money link)
 * stays in the server (Cloud Run); this function is just the timer plus a
 * shared-secret call — same shape as `payoutSweep`.
 *
 * ONCE A DAY, deliberately. The cadence the operator configures is measured in
 * days, and the server claims each send per tenant per UTC day, so a more
 * frequent timer would buy nothing and every extra run is a chance to text a
 * shop owner twice about the same debt.
 *
 * 07:00 Africa/Accra: early enough that the owner sees it during the working
 * day, late enough that it is not a 3am buzz. Ghana is UTC+0 year-round, so the
 * UTC day the server counts in and the local day the owner lives in agree.
 *
 * Severity is the alerting contract, as it is for the payout sweep: a run in
 * which any store could NOT be told (send failed, no phone number on file, no
 * renewal price set) logs at ERROR, so `severity>=ERROR` finds it and a
 * log-based metric can page on it. A store silently losing access because
 * nobody ever recorded its phone number is exactly the failure this feature
 * exists to prevent.
 *
 * Config (function env vars):
 *   - GRACE_SWEEP_SECRET — must match the server's; falls back to
 *     PAYOUT_SWEEP_SECRET, which is already deployed. No secret = no-op.
 *   - GRACE_SWEEP_URL — override the endpoint; defaults to the hosting rewrite.
 */
export const graceReminderSweep = onSchedule(
  {
    schedule: '0 7 * * *',
    timeZone: 'Africa/Accra',
    region: 'us-central1',
    timeoutSeconds: 540,
    memory: '256MiB',
    secrets: ['PAYOUT_SWEEP_SECRET'],
  },
  async () => {
    const secret = process.env.GRACE_SWEEP_SECRET || process.env.PAYOUT_SWEEP_SECRET;
    if (!secret) {
      logger.warn('grace-sweep: no GRACE_SWEEP_SECRET/PAYOUT_SWEEP_SECRET set; skipping');
      return;
    }
    const url =
      process.env.GRACE_SWEEP_URL ||
      'https://sheez-app.web.app/api/internal/subscription/grace-sweep';

    try {
      const resp = await fetch(url, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-grace-secret': secret },
        body: '{}',
      });
      const text = await resp.text();
      if (!resp.ok) {
        logger.error('grace-sweep: server returned an error', {
          status: resp.status,
          body: text.slice(0, 500),
        });
        return;
      }

      let summary: any = null;
      try {
        summary = JSON.parse(text)?.data;
      } catch {
        // Not JSON — fall through to the info log below.
      }

      if (summary && summary.enabled === false) {
        logger.info('grace-sweep: reminders are switched off in the console; nothing sent');
        return;
      }

      // Stores we could not reach. `failed` is the provider refusing; the
      // blocked reasons are ours — a store with no phone number or no renewal
      // price gets no warning at all before its access is paused.
      const results: Array<{ tenantId: string; status: string; reason?: string }> =
        summary?.results ?? [];
      const unreachable = results.filter(
        (r) =>
          r.status === 'FAILED' ||
          r.reason === 'no_phone_number' ||
          r.reason === 'no_renewal_price' ||
          r.reason === 'gateway_unavailable',
      );
      if (unreachable.length > 0) {
        logger.error('grace-sweep: stores in grace could NOT be told', {
          sent: summary?.sent,
          failed: summary?.failed,
          unreachable,
          hint:
            'no_phone_number = add a phone to the store record (System > Stores); ' +
            'no_renewal_price = set a monthly price on its subscription line; ' +
            'provider_rejected = check the sender ID is registered with the active SMS provider.',
        });
        return;
      }
      logger.info('grace-sweep: done', {
        sent: summary?.sent,
        skipped: summary?.skipped,
        processed: summary?.processed,
      });
    } catch (err) {
      logger.error('grace-sweep: request failed', { error: String(err) });
    }
  },
);
