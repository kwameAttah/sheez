import crypto from 'crypto';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';
import {
  assertValidCheckoutForm,
  type CheckoutFormConfig,
} from './private-order-config.service.js';

/**
 * Private ordering links — unguessable, shareable URLs through which selected
 * customers pre-order food for specific days. A link carries its own weekday
 * availability template (order/cancel cutoffs + optional per-day menu); specific
 * dates can be overridden via the `date_overrides` subcollection.
 */

export const WEEKDAY_KEYS = ['SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT'] as const;
export type WeekdayKey = (typeof WEEKDAY_KEYS)[number];

export interface CutoffRule {
  /** How many days before the delivery day the cutoff falls (0 = same day). */
  daysBefore: number;
  /** Local (Africa/Accra == UTC) time of day, 'HH:mm'. */
  time: string;
}

export interface DayRule {
  enabled: boolean;
  orderCutoff: CutoffRule;
  cancelCutoff: CutoffRule;
  /** Product ids offered on this day; null = the full active menu. */
  menuProductIds: string[] | null;
}

export type WeekdayAvailability = Record<WeekdayKey, DayRule>;

/** A per-date override: any subset of the day rule, or a hard close. */
export interface DateOverride extends Partial<DayRule> {
  closed?: boolean;
}

export interface PrivateLinkDoc {
  name: string;
  token: string;
  isActive: boolean;
  branchId: string | null;
  availability: WeekdayAvailability;
  /** Per-link checkout form; null/absent = use the tenant default form. */
  checkoutForm?: CheckoutFormConfig | null;
  createdById: string;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

export interface PrivateLink extends Omit<PrivateLinkDoc, 'createdAt' | 'updatedAt'> {
  id: string;
  createdAt: Date;
  updatedAt: Date;
}

const DEFAULT_DAY_RULE: DayRule = {
  enabled: true,
  // Pre-order by 6pm the day before; cancel until noon the day before.
  orderCutoff: { daysBefore: 1, time: '18:00' },
  cancelCutoff: { daysBefore: 1, time: '12:00' },
  menuProductIds: null,
};

export function defaultAvailability(): WeekdayAvailability {
  const availability = {} as WeekdayAvailability;
  for (const key of WEEKDAY_KEYS) {
    availability[key] = {
      ...DEFAULT_DAY_RULE,
      orderCutoff: { ...DEFAULT_DAY_RULE.orderCutoff },
      cancelCutoff: { ...DEFAULT_DAY_RULE.cancelCutoff },
    };
  }
  return availability;
}

const TIME_RE = /^([01]\d|2[0-3]):[0-5]\d$/;
const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

function assertCutoff(rule: CutoffRule, label: string) {
  if (!Number.isInteger(rule.daysBefore) || rule.daysBefore < 0 || rule.daysBefore > 30) {
    throw new AppError(400, `${label}: daysBefore must be an integer between 0 and 30`);
  }
  if (!TIME_RE.test(rule.time)) {
    throw new AppError(400, `${label}: time must be HH:mm (24h)`);
  }
}

export function assertValidDayRule(rule: DayRule) {
  assertCutoff(rule.orderCutoff, 'Order cutoff');
  assertCutoff(rule.cancelCutoff, 'Cancel cutoff');
}

export function assertValidDate(date: string) {
  if (!DATE_RE.test(date) || Number.isNaN(Date.parse(`${date}T00:00:00Z`))) {
    throw new AppError(400, 'Date must be YYYY-MM-DD');
  }
}

function links() {
  return getTenantRoot().collection('private_links');
}

/** URL-safe slug from a link name: lowercased, non-alphanumerics collapsed to
 * single hyphens, trimmed, capped. Falls back to 'link' when empty. */
export function slugifyLinkName(name: string): string {
  const s = name
    .toLowerCase()
    .normalize('NFKD')
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 48);
  return s || 'link';
}

/** A readable-but-unguessable link token: `slugify(name)-<8 hex>`. The random
 * suffix keeps a private link unguessable AND guarantees uniqueness; we re-roll
 * on the (astronomically unlikely) collision so no two links ever clash. */
export async function generateLinkToken(name: string): Promise<string> {
  const base = slugifyLinkName(name);
  for (let i = 0; i < 5; i++) {
    const token = `${base}-${crypto.randomBytes(4).toString('hex')}`;
    const existing = await links().where('token', '==', token).limit(1).get();
    if (existing.empty) return token;
  }
  return `${base}-${crypto.randomBytes(8).toString('hex')}`;
}

function toDto(id: string, data: PrivateLinkDoc): PrivateLink {
  return {
    id,
    name: data.name,
    token: data.token,
    isActive: data.isActive,
    branchId: data.branchId ?? null,
    availability: data.availability,
    checkoutForm: data.checkoutForm ?? null,
    createdById: data.createdById,
    createdAt: data.createdAt?.toDate?.() ?? new Date(0),
    updatedAt: data.updatedAt?.toDate?.() ?? new Date(0),
  };
}

/** The 7 UTC dates of the week beginning at `weekStart` (inclusive, YYYY-MM-DD). */
function weekDates(weekStart: string): string[] {
  const [y, m, d] = weekStart.split('-').map(Number);
  return Array.from({ length: 7 }, (_, i) => {
    const dt = new Date(Date.UTC(y, m - 1, d + i));
    const yy = dt.getUTCFullYear();
    const mm = String(dt.getUTCMonth() + 1).padStart(2, '0');
    const dd = String(dt.getUTCDate()).padStart(2, '0');
    return `${yy}-${mm}-${dd}`;
  });
}

export const privateLinkService = {
  async list(): Promise<PrivateLink[]> {
    const snap = await links().orderBy('createdAt', 'desc').get();
    return snap.docs.map((d) => toDto(d.id, d.data() as PrivateLinkDoc));
  },

  async getById(id: string): Promise<PrivateLink> {
    const doc = await links().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Private link not found');
    return toDto(doc.id, doc.data() as PrivateLinkDoc);
  },

  /** Resolve an ACTIVE link by its URL token. Returns null when unknown/disabled. */
  async getByToken(token: string): Promise<PrivateLink | null> {
    if (!token) return null;
    const snap = await links().where('token', '==', token).limit(1).get();
    if (snap.empty) return null;
    const doc = snap.docs[0];
    const data = doc.data() as PrivateLinkDoc;
    if (!data.isActive) return null;
    return toDto(doc.id, data);
  },

  async create(input: { name: string; branchId?: string | null }, createdById: string) {
    const name = input.name.trim();
    if (!name) throw new AppError(400, 'Link name is required');
    const ref = links().doc();
    await ref.set({
      name,
      token: await generateLinkToken(name),
      isActive: true,
      branchId: input.branchId ?? null,
      availability: defaultAvailability(),
      createdById,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    return this.getById(ref.id);
  },

  async update(
    id: string,
    input: {
      name?: string;
      isActive?: boolean;
      branchId?: string | null;
      availability?: WeekdayAvailability;
      /** null clears the override back to the tenant default form. */
      checkoutForm?: CheckoutFormConfig | null;
    }
  ) {
    const ref = links().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Private link not found');

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      const name = input.name.trim();
      if (!name) throw new AppError(400, 'Link name is required');
      patch.name = name;
    }
    if (input.isActive !== undefined) patch.isActive = input.isActive;
    if (input.branchId !== undefined) patch.branchId = input.branchId ?? null;
    if (input.availability !== undefined) {
      for (const key of WEEKDAY_KEYS) {
        const rule = input.availability[key];
        if (!rule) throw new AppError(400, `Availability is missing ${key}`);
        assertValidDayRule(rule);
      }
      patch.availability = input.availability;
    }
    if (input.checkoutForm !== undefined) {
      if (input.checkoutForm !== null) assertValidCheckoutForm(input.checkoutForm);
      patch.checkoutForm = input.checkoutForm;
    }
    await ref.update(patch);
    return this.getById(id);
  },

  /**
   * Set / replace / clear a per-date override. `override: null` clears the date
   * back to its weekday rule. Cutoff fields, when present, are validated.
   */
  async setOverride(linkId: string, date: string, override: DateOverride | null) {
    assertValidDate(date);
    const linkRef = links().doc(linkId);
    const linkDoc = await linkRef.get();
    if (!linkDoc.exists) throw new AppError(404, 'Private link not found');

    const ref = linkRef.collection('date_overrides').doc(date);
    if (override === null) {
      await ref.delete();
      return { date, cleared: true };
    }
    if (override.orderCutoff) assertCutoff(override.orderCutoff, 'Order cutoff');
    if (override.cancelCutoff) assertCutoff(override.cancelCutoff, 'Cancel cutoff');
    await ref.set({
      ...override,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return { date, cleared: false, override };
  },

  /** Overrides within [from, to] (inclusive, YYYY-MM-DD doc ids). */
  async listOverrides(linkId: string, from: string, to: string) {
    assertValidDate(from);
    assertValidDate(to);
    const snap = await links()
      .doc(linkId)
      .collection('date_overrides')
      .where('__name__', '>=', from)
      .where('__name__', '<=', to)
      .get();
    const overrides: Record<string, DateOverride> = {};
    for (const doc of snap.docs) {
      const { updatedAt: _updatedAt, ...rest } = doc.data() as DateOverride & {
        updatedAt?: Timestamp;
      };
      overrides[doc.id] = rest;
    }
    return overrides;
  },

  /**
   * Copy every per-date override from one 7-day week onto another, preserving the
   * day offset (source day i → target day i, for i in 0..6). Week starts are
   * inclusive 'YYYY-MM-DD'; dates advance in UTC to match the availability math. A
   * target date whose source day has no override is left untouched.
   */
  async duplicateWeek(linkId: string, fromWeekStart: string, toWeekStart: string) {
    assertValidDate(fromWeekStart);
    assertValidDate(toWeekStart);
    const linkDoc = await links().doc(linkId).get();
    if (!linkDoc.exists) throw new AppError(404, 'Private link not found');

    const fromDates = weekDates(fromWeekStart);
    const toDates = weekDates(toWeekStart);
    const overrides = await this.listOverrides(linkId, fromDates[0], fromDates[6]);

    let copied = 0;
    for (let i = 0; i < 7; i++) {
      const override = overrides[fromDates[i]];
      if (override === undefined) continue;
      await this.setOverride(linkId, toDates[i], override);
      copied++;
    }
    return { copied };
  },
};
