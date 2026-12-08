import { AppError } from '../middleware/errorHandler.js';
import {
  privateLinkService,
  WEEKDAY_KEYS,
  type CutoffRule,
  type DateOverride,
  type DayRule,
  type PrivateLink,
} from './private-link.service.js';
import type { PrivateOrderingConfig } from './private-order-config.service.js';

/**
 * Pure cutoff math for private pre-ordering. Ghana is UTC+0 and the codebase
 * already treats server-UTC as local time (see kds.service / customer.service),
 * so 'YYYY-MM-DD' + 'HH:mm' resolve with plain UTC arithmetic.
 */

export interface DayAvailability {
  date: string;
  /** Day enabled and its order cutoff not yet passed. */
  orderable: boolean;
  /** Disabled weekday or an explicit closed override. */
  closed: boolean;
  orderCutoffAt: Date;
  cancelCutoffAt: Date;
  /** Present only when the day restricts the menu. */
  menuProductIds: string[] | null;
}

function parseDate(date: string): { y: number; m: number; d: number } {
  const [y, m, d] = date.split('-').map(Number);
  return { y, m, d };
}

/** The absolute moment a {daysBefore, 'HH:mm'} rule resolves to for a delivery date. */
export function cutoffAt(date: string, rule: CutoffRule): Date {
  const { y, m, d } = parseDate(date);
  const [hh, mm] = rule.time.split(':').map(Number);
  return new Date(Date.UTC(y, m - 1, d - rule.daysBefore, hh, mm));
}

/** Weekday rule merged with any per-date override. */
export function resolveDayRule(
  link: PrivateLink,
  date: string,
  override?: DateOverride
): { rule: DayRule; closed: boolean } {
  const weekday = WEEKDAY_KEYS[new Date(`${date}T00:00:00Z`).getUTCDay()];
  const base = link.availability[weekday];
  const rule: DayRule = {
    enabled: override?.enabled ?? base.enabled,
    orderCutoff: override?.orderCutoff ?? base.orderCutoff,
    cancelCutoff: override?.cancelCutoff ?? base.cancelCutoff,
    menuProductIds:
      override?.menuProductIds !== undefined ? override.menuProductIds : base.menuProductIds,
  };
  return { rule, closed: override?.closed === true || !rule.enabled };
}

function dayAvailability(
  link: PrivateLink,
  date: string,
  now: Date,
  override?: DateOverride
): DayAvailability {
  const { rule, closed } = resolveDayRule(link, date, override);
  const orderCutoffAt = cutoffAt(date, rule.orderCutoff);
  return {
    date,
    closed,
    orderable: !closed && now < orderCutoffAt,
    orderCutoffAt,
    cancelCutoffAt: cutoffAt(date, rule.cancelCutoff),
    menuProductIds: rule.menuProductIds,
  };
}

export interface CancelQuote {
  allowed: boolean;
  reason: string | null;
  refundPct: number;
  refundCents: number;
  /** Latest self-cancel moment for this order's delivery day. */
  deadline: Date;
  phase: 'FULL' | 'PARTIAL' | 'CLOSED';
  /** Whether the customer may take store credit instead of a cash refund. */
  storeCreditEnabled: boolean;
  /** Store-credit value on offer (storeCreditPct% of amount paid), in cents. */
  storeCreditCents: number;
}

export const privateAvailabilityService = {
  /** All days of a 'YYYY-MM' month with their orderability + cutoffs. */
  async getMonthAvailability(
    link: PrivateLink,
    month: string,
    now: Date = new Date()
  ): Promise<DayAvailability[]> {
    if (!/^\d{4}-(0[1-9]|1[0-2])$/.test(month)) {
      throw new AppError(400, 'Month must be YYYY-MM');
    }
    const [y, m] = month.split('-').map(Number);
    const daysInMonth = new Date(Date.UTC(y, m, 0)).getUTCDate();
    const first = `${month}-01`;
    const last = `${month}-${String(daysInMonth).padStart(2, '0')}`;
    const overrides = await privateLinkService.listOverrides(link.id, first, last);

    const days: DayAvailability[] = [];
    for (let d = 1; d <= daysInMonth; d++) {
      const date = `${month}-${String(d).padStart(2, '0')}`;
      days.push(dayAvailability(link, date, now, overrides[date]));
    }
    return days;
  },

  /** Effective availability for one delivery date (loads its override). */
  async getDayAvailability(
    link: PrivateLink,
    date: string,
    now: Date = new Date()
  ): Promise<DayAvailability> {
    const overrides = await privateLinkService.listOverrides(link.id, date, date);
    return dayAvailability(link, date, now, overrides[date]);
  },

  /** Throws a friendly 400 unless `date` can still be ordered for. */
  async assertOrderable(link: PrivateLink, date: string, now: Date = new Date()) {
    const day = await this.getDayAvailability(link, date, now);
    if (day.closed) {
      throw new AppError(400, 'Ordering is not available for the selected day.');
    }
    if (!day.orderable) {
      throw new AppError(
        400,
        'The order deadline for the selected day has passed. Please pick another day.'
      );
    }
    return day;
  },

  /**
   * What a self-cancellation is worth right now. Before the day's cancel cutoff
   * the policy's full percentage applies; between the cutoff and the policy's
   * hard self-cancel deadline the reduced percentage applies; past the deadline
   * self-cancel is closed (the store can still cancel from the admin side).
   */
  async getCancelQuote(
    config: PrivateOrderingConfig,
    link: PrivateLink,
    order: { deliveryDate: string; amountPaidCents: number },
    now: Date = new Date()
  ): Promise<CancelQuote> {
    const day = await this.getDayAvailability(link, order.deliveryDate, now);
    const deadline = cutoffAt(order.deliveryDate, config.refundPolicy.selfCancelUntil);
    const storeCreditEnabled = config.refundPolicy.storeCreditEnabled === true;
    const storeCreditCents = storeCreditEnabled
      ? Math.round((order.amountPaidCents * (config.refundPolicy.storeCreditPct ?? 0)) / 100)
      : 0;

    if (now >= deadline) {
      return {
        allowed: false,
        reason: 'The cancellation window for this order has closed.',
        refundPct: 0,
        refundCents: 0,
        deadline,
        phase: 'CLOSED',
        storeCreditEnabled,
        storeCreditCents: 0,
      };
    }

    const beforeCutoff = now < day.cancelCutoffAt;
    const refundPct = beforeCutoff
      ? config.refundPolicy.beforeCutoffPct
      : config.refundPolicy.afterCutoffPct;
    return {
      allowed: true,
      reason: null,
      refundPct,
      refundCents: Math.round((order.amountPaidCents * refundPct) / 100),
      deadline,
      phase: beforeCutoff ? 'FULL' : 'PARTIAL',
      storeCreditEnabled,
      storeCreditCents,
    };
  },
};
