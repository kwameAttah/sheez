import crypto from 'crypto';

/**
 * Pure helpers for MULTI-DAY private pre-order batches. A batch is N
 * delivery_orders (one per delivery day) sharing a `batchId` and paid with a
 * single Paystack charge whose reference is `ORDB-{batchId}-{ts}` — distinct
 * from the single-order `ORD-{orderNumber}-{ts}` format so both the server
 * verify path and the client `?payref=` handler can branch on the prefix.
 * No firebase imports: everything here is unit-testable with tsx.
 */

export const BATCH_REF_PREFIX = 'ORDB';

/** Dash-free (hex) so `reference.split('-')` stays unambiguous. */
export function newBatchId(): string {
  return crypto.randomBytes(10).toString('hex');
}

export function makeBatchReference(batchId: string): string {
  return `${BATCH_REF_PREFIX}-${batchId}-${Date.now()}`;
}

/** `ORDB-{batchId}-{ts}` → batchId; anything else (incl. `ORD-…`) → null. */
export function parseBatchReference(reference: string): string | null {
  const parts = reference.split('-');
  if (parts.length < 3 || parts[0] !== BATCH_REF_PREFIX) return null;
  return parts[1] || null;
}

/** ['2026-07-06','2026-07-10'] → 'Mon, 6 Jul & Fri, 10 Jul' (en-GB, UTC). */
export function formatDeliveryDates(dates: Array<string | null | undefined>): string {
  const formatted = dates
    .filter((d): d is string => !!d)
    .map((date) => {
      const parsed = new Date(`${date}T00:00:00Z`);
      if (Number.isNaN(parsed.getTime())) return date;
      return parsed.toLocaleDateString('en-GB', {
        weekday: 'short',
        day: 'numeric',
        month: 'short',
        timeZone: 'UTC',
      });
    });
  if (formatted.length <= 1) return formatted[0] ?? '';
  return `${formatted.slice(0, -1).join(', ')} & ${formatted[formatted.length - 1]}`;
}

/** Cents-safe grand total across shaped orders (whose `total` is a GHS number). */
export function sumOrderTotals(orders: Array<{ total: unknown }>): number {
  const cents = orders.reduce((sum, o) => sum + Math.round(Number(o.total) * 100), 0);
  return cents / 100;
}
