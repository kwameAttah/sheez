import { onSchedule } from 'firebase-functions/v2/scheduler';
import { logger } from 'firebase-functions/v2';

/**
 * Scheduled ledger auto-posting (Finance accounting, feature
 * `finance_accounting` — OFF by default).
 *
 * Every 15 minutes, pokes the server's internal sweep, which brings each
 * opted-in store's ledger up to date: sales and voids, till closes and
 * expenses become journals. All the accounting logic stays in the server; this
 * is just the timer + a shared-secret call (same shape as payoutSweep).
 *
 * A store with any source that could not post (logged in `ledger_exceptions`)
 * makes the run log at ERROR, so a log-based metric can page on it — a ledger
 * that silently stops posting is the failure that matters.
 *
 * Config: reuses PAYOUT_SWEEP_SECRET from Secret Manager (the server accepts
 * LEDGER_SWEEP_SECRET, falling back to PAYOUT_SWEEP_SECRET), so no new secret
 * is needed. LEDGER_SWEEP_URL overrides the endpoint.
 */
export const ledgerSweep = onSchedule(
  {
    schedule: 'every 15 minutes',
    region: 'us-central1',
    timeoutSeconds: 300,
    memory: '256MiB',
    secrets: ['PAYOUT_SWEEP_SECRET'],
  },
  async () => {
    const secret = process.env.LEDGER_SWEEP_SECRET || process.env.PAYOUT_SWEEP_SECRET;
    if (!secret) {
      logger.warn('ledger-sweep: no sweep secret set; skipping');
      return;
    }
    const url =
      process.env.LEDGER_SWEEP_URL || 'https://sheez-app.web.app/api/internal/accounting/sweep';
    try {
      const resp = await fetch(url, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-ledger-secret': secret },
        body: '{}',
      });
      const text = await resp.text();
      if (!resp.ok) {
        logger.error('ledger-sweep: server returned an error', { status: resp.status, body: text.slice(0, 500) });
        return;
      }
      let summary: { tenants?: number; failed?: number } | null = null;
      try {
        summary = JSON.parse(text)?.data ?? null;
      } catch {
        // not JSON — fall through
      }
      if (summary && (summary.failed ?? 0) > 0) {
        logger.error('ledger-sweep: some stores have postings that failed', {
          body: text.slice(0, 2000),
          hint: 'Open Accounting → Overview for the store: each failure says what to fix.',
        });
        return;
      }
      logger.info('ledger-sweep: done', { body: text.slice(0, 1000) });
    } catch (err) {
      logger.error('ledger-sweep: request failed', { error: String(err) });
    }
  },
);
