import { FieldValue } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';
import type { CutoffRule } from './private-link.service.js';

/**
 * Tenant-level configuration for the private (link-only) pre-ordering module.
 * Lives in its own settings doc (`settings/private_ordering`) rather than the
 * large `settings/store` doc. The module is opt-in: `enabled` defaults to false
 * so existing tenants are untouched until an admin switches it on.
 */

export interface RefundPolicy {
  /** Refund % when the customer cancels before the day's cancel cutoff. */
  beforeCutoffPct: number;
  /** Refund % after the cancel cutoff (until selfCancelUntil). */
  afterCutoffPct: number;
  /** Latest moment a customer may self-cancel at all, relative to delivery day. */
  selfCancelUntil: CutoffRule;
  /**
   * When on, a self-cancelling customer may choose STORE CREDIT (spendable on a
   * later order) instead of a cash refund — worth `storeCreditPct`% of what they
   * paid, independent of the cash-refund percentages above. Lets the shop keep the
   * customer's money in the business while waiving the cancellation penalty.
   */
  storeCreditEnabled?: boolean;
  /** % of the amount paid granted as store credit when the customer picks it. */
  storeCreditPct?: number;
}

/**
 * Admin-built checkout form. Name + phone are hard-wired (phone drives the
 * tracking SMS; name identifies the customer) and address is auto-required for
 * delivery orders — the builder controls everything else: the optional
 * built-in fields and any number of custom questions.
 */
export interface CheckoutCustomField {
  id: string;
  label: string;
  type: 'TEXT' | 'NUMBER' | 'SELECT' | 'CHECKBOX';
  required: boolean;
  /** SELECT choices; ignored for other types. */
  options?: string[];
  enabled: boolean;
  sortOrder: number;
}

export interface CheckoutFormConfig {
  email: { enabled: boolean; required: boolean };
  notes: { enabled: boolean; required: boolean };
  /** Whether the customer picks a delivery ZONE at checkout (delivery only). */
  deliveryZone: { enabled: boolean; required: boolean };
  customFields: CheckoutCustomField[];
}

/**
 * One post-order notification channel. `enabled` is the tenant's on/off switch;
 * a send still needs the channel's gateway configured (Hubtel for SMS, Resend
 * for email) and enough wallet balance. `template` is the customizable message
 * (null = use the built-in default); it supports the same {{variables}} as the
 * SMS order templates ({{customer_name}}, {{order_number}}, {{track_url}},
 * {{delivery_date}}, {{total}}, {{store_name}}, {{payment_method}}).
 */
export interface NotificationChannel {
  enabled: boolean;
  template: string | null;
}

export interface NotificationsConfig {
  sms: NotificationChannel;
  email: NotificationChannel;
}

/** Longest a custom message template may be (~4 SMS parts). */
const MAX_TEMPLATE_LEN = 640;

export interface PrivateOrderingConfig {
  enabled: boolean;
  payLaterEnabled: boolean;
  /** Also requires the tenant's Paystack keys to resolve (see routes). */
  onlinePayEnabled: boolean;
  refundPolicy: RefundPolicy;
  checkoutForm: CheckoutFormConfig;
  /** Post-order customer notifications (order confirmation + tracking link). */
  notifications: NotificationsConfig;
  /**
   * How many hours before a pre-order's delivery day begins to auto-fire it onto
   * the LIVE Kitchen Display board. Pre-orders are day-granular, so this is
   * measured against midnight of `deliveryDate`: 0 = fire at the start of the
   * delivery day, 12 = midday the day before, 24 = a full day ahead. The kitchen
   * always sees every day's pre-orders in the Scheduled view regardless of this —
   * this only controls when they additionally surface on the live board (with the
   * new-order sound alert). Capped at 168h (7 days).
   */
  preorderKitchenLeadHours: number;
}

const DEFAULTS: PrivateOrderingConfig = {
  enabled: false,
  payLaterEnabled: true,
  onlinePayEnabled: false,
  refundPolicy: {
    beforeCutoffPct: 100,
    afterCutoffPct: 0,
    // Self-cancel closes at midnight going into the delivery day.
    selfCancelUntil: { daysBefore: 0, time: '00:00' },
    // Store-credit alternative is opt-in; when enabled it defaults to full value.
    storeCreditEnabled: false,
    storeCreditPct: 100,
  },
  checkoutForm: {
    email: { enabled: false, required: false },
    notes: { enabled: true, required: false },
    // Shown + required for delivery by default (the pre-existing behaviour).
    deliveryZone: { enabled: true, required: true },
    customFields: [],
  },
  notifications: {
    // SMS confirmations flow once the tenant's SMS gateway + wallet are set up;
    // a send still needs balance. Email stays off until Resend is configured.
    sms: { enabled: true, template: null },
    email: { enabled: false, template: null },
  },
  // Fire pre-orders onto the live kitchen board at the start of their delivery day.
  preorderKitchenLeadHours: 0,
};

const TIME_RE = /^([01]\d|2[0-3]):[0-5]\d$/;

/**
 * Shared checkout-form validation — used for the tenant default form here and
 * for per-link overrides in privateLinkService.
 */
export function assertValidCheckoutForm(form: CheckoutFormConfig) {
  const seen = new Set<string>();
  for (const field of form.customFields ?? []) {
    if (!field.id || seen.has(field.id)) {
      throw new AppError(400, 'Each custom field needs a unique id');
    }
    seen.add(field.id);
    if (!field.label?.trim()) {
      throw new AppError(400, 'Each custom field needs a label');
    }
    if (!['TEXT', 'NUMBER', 'SELECT', 'CHECKBOX'].includes(field.type)) {
      throw new AppError(400, `Unknown field type: ${field.type}`);
    }
    if (field.type === 'SELECT' && !(field.options ?? []).some((o) => o.trim())) {
      throw new AppError(400, `Dropdown "${field.label}" needs at least one option`);
    }
  }
  if ((form.customFields ?? []).length > 20) {
    throw new AppError(400, 'A checkout form supports at most 20 custom fields');
  }
}

/** Validate the notification channels — each template capped at MAX_TEMPLATE_LEN. */
export function assertValidNotifications(notifications: NotificationsConfig) {
  for (const channel of [notifications.sms, notifications.email]) {
    if (!channel) continue;
    if (channel.template != null && channel.template.length > MAX_TEMPLATE_LEN) {
      throw new AppError(400, `A message template can be at most ${MAX_TEMPLATE_LEN} characters`);
    }
  }
}

function configRef() {
  return getTenantRoot().collection('settings').doc('private_ordering');
}

function assertPct(value: number, label: string) {
  if (!Number.isFinite(value) || value < 0 || value > 100) {
    throw new AppError(400, `${label} must be between 0 and 100`);
  }
}

export const privateOrderConfigService = {
  /** Effective config with defaults filled in for missing/legacy docs. */
  async get(): Promise<PrivateOrderingConfig> {
    const snap = await configRef().get();
    const stored = snap.exists ? (snap.data() as Partial<PrivateOrderingConfig>) : {};
    return {
      enabled: stored.enabled === true,
      payLaterEnabled: stored.payLaterEnabled !== false,
      onlinePayEnabled: stored.onlinePayEnabled === true,
      refundPolicy: {
        ...DEFAULTS.refundPolicy,
        ...(stored.refundPolicy ?? {}),
        selfCancelUntil: {
          ...DEFAULTS.refundPolicy.selfCancelUntil,
          ...(stored.refundPolicy?.selfCancelUntil ?? {}),
        },
      },
      checkoutForm: {
        email: { ...DEFAULTS.checkoutForm.email, ...(stored.checkoutForm?.email ?? {}) },
        notes: { ...DEFAULTS.checkoutForm.notes, ...(stored.checkoutForm?.notes ?? {}) },
        deliveryZone: {
          ...DEFAULTS.checkoutForm.deliveryZone,
          ...(stored.checkoutForm?.deliveryZone ?? {}),
        },
        customFields: (stored.checkoutForm?.customFields ?? []).slice().sort(
          (a, b) => (a.sortOrder ?? 0) - (b.sortOrder ?? 0)
        ),
      },
      notifications: {
        sms: {
          ...DEFAULTS.notifications.sms,
          ...(stored.notifications?.sms ?? {}),
        },
        email: {
          ...DEFAULTS.notifications.email,
          ...(stored.notifications?.email ?? {}),
        },
      },
      preorderKitchenLeadHours:
        typeof stored.preorderKitchenLeadHours === 'number'
          ? stored.preorderKitchenLeadHours
          : DEFAULTS.preorderKitchenLeadHours,
    };
  },

  async update(input: Partial<PrivateOrderingConfig>): Promise<PrivateOrderingConfig> {
    // Keep at least one payment option available so a pre-order customer is never
    // dead-ended (the customer checkout rejects a disabled method server-side).
    if (input.payLaterEnabled !== undefined || input.onlinePayEnabled !== undefined) {
      const current = await this.get();
      const payLater = input.payLaterEnabled ?? current.payLaterEnabled;
      const online = input.onlinePayEnabled ?? current.onlinePayEnabled;
      if (!payLater && !online) {
        throw new AppError(
          400,
          'At least one payment option must be enabled (pay later or online payment).'
        );
      }
    }
    if (input.refundPolicy) {
      assertPct(input.refundPolicy.beforeCutoffPct, 'Refund % before cutoff');
      assertPct(input.refundPolicy.afterCutoffPct, 'Refund % after cutoff');
      if (input.refundPolicy.storeCreditPct !== undefined) {
        assertPct(input.refundPolicy.storeCreditPct, 'Store credit %');
      }
      const until = input.refundPolicy.selfCancelUntil;
      if (
        !Number.isInteger(until.daysBefore) ||
        until.daysBefore < 0 ||
        until.daysBefore > 30 ||
        !TIME_RE.test(until.time)
      ) {
        throw new AppError(400, 'Self-cancel deadline must be 0-30 days before with an HH:mm time');
      }
    }
    if (input.checkoutForm) assertValidCheckoutForm(input.checkoutForm);
    if (input.notifications) assertValidNotifications(input.notifications);
    if (input.preorderKitchenLeadHours !== undefined) {
      const h = input.preorderKitchenLeadHours;
      if (!Number.isFinite(h) || h < 0 || h > 168) {
        throw new AppError(400, 'Kitchen lead time must be between 0 and 168 hours');
      }
    }
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.enabled !== undefined) patch.enabled = input.enabled;
    if (input.payLaterEnabled !== undefined) patch.payLaterEnabled = input.payLaterEnabled;
    if (input.onlinePayEnabled !== undefined) patch.onlinePayEnabled = input.onlinePayEnabled;
    if (input.refundPolicy !== undefined) patch.refundPolicy = input.refundPolicy;
    if (input.checkoutForm !== undefined) patch.checkoutForm = input.checkoutForm;
    if (input.notifications !== undefined) patch.notifications = input.notifications;
    if (input.preorderKitchenLeadHours !== undefined) {
      patch.preorderKitchenLeadHours = Math.round(input.preorderKitchenLeadHours);
    }
    await configRef().set(patch, { merge: true });
    return this.get();
  },
};
