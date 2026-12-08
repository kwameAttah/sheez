import { onSchedule } from 'firebase-functions/v2/scheduler';
import { logger } from 'firebase-functions/v2';

/**
 * Scheduled sweep of abandoned pay-online orders.
 *
 * A customer who picks "pay online" gets an order created before Paystack opens
 * (the payment can't be initialized without one). Until the money lands that
 * order is hidden from every staff surface — but if they close the Paystack tab
 * and never come back, nothing would ever clean it up. This cancels those.
 *
 * Runs every 15 minutes and pokes the server's internal endpoint, which walks all
 * tenants. All the logic lives in the server (Cloud Run); this function is just
 * the timer + a shared-secret call — same shape as payout-sweep.
 *
 * Cancelling is not a deadline the customer can lose their food to: a late
 * payment still revives a swept order (see paymentReleasePatch in
 * delivery-order.service.ts), so this is tidy-up, not enforcement.
 *
 * Config (function env vars):
 *   - PAYOUT_SWEEP_SECRET — the shared internal-endpoint secret, reused (one
 *     secret guards all internal scheduler routes). This function no-ops if unset.
 *   - ABANDONED_ORDER_SWEEP_URL — override the endpoint; defaults to the hosting rewrite.
 *   - ABANDONED_ORDER_TTL_MINUTES — grace period before an unpaid order is
 *     cancelled. Defaults to 30 (the server defaults to the same).
 */
export const abandonedOrderSweep = onSchedule(
  {
    schedule: 'every 15 minutes',
    region: 'us-central1',
    timeoutSeconds: 300,
    memory: '256MiB',
    // Injected from Cloud Secret Manager into process.env at runtime; must match
    // the server's PAYOUT_SWEEP_SECRET. Survives redeploys — unlike a manually
    // gcloud-set env var.
    secrets: ['PAYOUT_SWEEP_SECRET'],
  },
  async () => {
    const secret = process.env.PAYOUT_SWEEP_SECRET;
    if (!secret) {
      logger.warn('abandoned-order-sweep: PAYOUT_SWEEP_SECRET not set; skipping');
      return;
    }
    const url =
      process.env.ABANDONED_ORDER_SWEEP_URL ||
      'https://sheez-app.web.app/api/internal/orders/expire-awaiting-payment';
    const olderThanMinutes = Number(process.env.ABANDONED_ORDER_TTL_MINUTES) || 30;

    try {
      const resp = await fetch(url, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-payout-secret': secret },
        body: JSON.stringify({ olderThanMinutes }),
      });
      const text = await resp.text();
      if (!resp.ok) {
        logger.error('abandoned-order-sweep: server returned an error', {
          status: resp.status,
          body: text.slice(0, 500),
        });
        return;
      }
      logger.info('abandoned-order-sweep: done', { body: text.slice(0, 1000) });
    } catch (err) {
      logger.error('abandoned-order-sweep: request failed', { error: String(err) });
    }
  },
);
