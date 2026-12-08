import { FieldValue } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';

/**
 * Tenant-level Terms of Service + Refund Policy shown to customers on every
 * storefront (the public `/order` store and the link-only `/p/` pre-order page).
 *
 * Lives in its own settings doc (`settings/storefront_terms`) rather than the
 * large `settings/store` doc. Opt-in: `enabled` defaults to false so existing
 * tenants' checkouts are byte-identical until an admin turns it on. The default
 * text IS seeded on read, though — so the moment an admin opens the editor they
 * start from a sensible policy rather than a blank box, and turning it on is one
 * tap + save.
 *
 * `version` ties each customer acceptance (recorded on the order) to the exact
 * text they agreed to: it is bumped whenever the text changes.
 */

export interface StorefrontTerms {
  enabled: boolean;
  /** The full Terms of Service + Refund Policy text (plain text / simple markup). */
  termsText: string;
  /** Monotonic; bumped on every text change. Stamped onto accepting orders. */
  version: number;
}

/** Longest the policy text may be. Generous — a full ToS is a few KB. */
const MAX_TERMS_LEN = 20000;

/**
 * Pre-seeded default policy. `{Store Name}` / `{Store Phone}` are literal
 * placeholders the owner replaces in the editor. Written for a Ghana food shop
 * collecting online via Paystack.
 */
export const DEFAULT_TERMS_TEXT = `Terms of Service & Refund Policy

By placing an order with {Store Name}, you agree to the following terms.

1. Orders & Payment
   • All prices are shown in the local currency and include applicable taxes unless stated otherwise. Online payments are processed securely via Paystack.
   • Your order is confirmed only after payment is received (for prepaid orders) or accepted by the store (for pay-on-delivery/pickup orders).

2. Fulfilment
   • We prepare your order as soon as it is confirmed. Delivery times and pickup windows are estimates and may vary with demand and location.
   • Please provide accurate contact and delivery details. We are not responsible for delays or failed delivery caused by incorrect information.

3. Refunds & Cancellations
   • Prepared food items are made to order and cannot be returned once preparation has begun.
   • You may cancel and request a full refund only before we begin preparing your order. Contact us immediately on {Store Phone} to cancel.
   • If an order cannot be fulfilled by us (e.g. an item is unavailable), you will be refunded in full to your original payment method.
   • If there is a genuine problem with your order (wrong or missing items, quality issue), contact us within 24 hours with your order number and we will make it right — a replacement or a partial/full refund at our discretion.
   • Approved refunds are returned to your original payment method within 5–10 business days.

4. Contact
   • Questions about an order or a refund? Reach us on {Store Phone}.`;

const DEFAULTS: StorefrontTerms = {
  enabled: false,
  termsText: DEFAULT_TERMS_TEXT,
  version: 0,
};

function configRef() {
  return getTenantRoot().collection('settings').doc('storefront_terms');
}

export const storefrontTermsService = {
  /** Effective terms with defaults filled in for missing/legacy docs. */
  async get(): Promise<StorefrontTerms> {
    const snap = await configRef().get();
    const stored = snap.exists ? (snap.data() as Partial<StorefrontTerms>) : {};
    return {
      enabled: stored.enabled === true,
      // A tenant that has never saved (or saved an empty string) sees the seed.
      termsText:
        typeof stored.termsText === 'string' && stored.termsText.trim()
          ? stored.termsText
          : DEFAULTS.termsText,
      version: Number.isFinite(stored.version) ? (stored.version as number) : DEFAULTS.version,
    };
  },

  async update(input: { enabled?: boolean; termsText?: string }): Promise<StorefrontTerms> {
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };

    if (input.enabled !== undefined) patch.enabled = input.enabled;

    if (input.termsText !== undefined) {
      const text = input.termsText.trim();
      if (!text) {
        throw new AppError(400, 'The terms text cannot be empty.');
      }
      if (text.length > MAX_TERMS_LEN) {
        throw new AppError(400, `The terms text can be at most ${MAX_TERMS_LEN} characters.`);
      }
      const current = await this.get();
      patch.termsText = text;
      // Bump the version only when the text actually changed, so re-saving the
      // same policy (e.g. just toggling `enabled`) doesn't invalidate acceptances.
      if (text !== current.termsText) {
        patch.version = current.version + 1;
      }
    }

    await configRef().set(patch, { merge: true });
    return this.get();
  },
};
