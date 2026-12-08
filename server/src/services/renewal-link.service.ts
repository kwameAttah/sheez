import crypto from 'crypto';
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { AppError } from '../middleware/errorHandler.js';
import { tenantStorage } from '../lib/tenant-context.js';
import {
  deriveBillingState,
  renewalTermMonths,
  type TenantBillingFields,
} from '../lib/billing-state.js';
import { tenantSubscriptionService } from './subscription.service.js';

/**
 * The link a lapsed store gets by SMS: `/renew/{token}` — pay the subscription
 * without signing in.
 *
 * A login wall is the wrong gate here. The message lands on the owner's phone,
 * they have seconds of attention, and the one thing we want them to do is pay;
 * `billing.view` (which the tenant Subscription page needs) is also held by only
 * some of a shop's users. So the unguessable token IS the gate, exactly as it is
 * for `/apply/{token}` and `/p/{slug}/{token}`.
 *
 * That is safe because of what the link can do, not because of who holds it:
 * it can read the store's NAME and what it owes, and it can pay that bill. It
 * cannot read the shop's data, and paying someone else's subscription harms
 * nobody. Everything else about the money path is the ordinary one — the same
 * `initRenewal` → Paystack → `charge.success` webhook → `applyRenewal` the
 * in-app button uses — so a payment through this link reactivates the account
 * by the same code that has always done it.
 *
 * The token is DURABLE and reused across reminders: the link in the first SMS
 * must still work when the owner digs it out a week later. `revoke()` retires
 * one and mints the next.
 */

const TOKENS = 'renewal_links';
/** Reverse index so a tenant reuses its token instead of minting a new one per SMS. */
const INDEX = 'renewal_link_index';

interface TokenDoc {
  tenantId: string;
  createdAt?: FirebaseFirestore.Timestamp;
  revokedAt?: FirebaseFirestore.Timestamp | null;
  lastOpenedAt?: FirebaseFirestore.Timestamp | null;
  openCount?: number;
}

interface TenantSlice {
  name: string;
  slug: string;
  status: string;
  ownerEmail?: string | null;
  isPlatform?: boolean;
  billing?: TenantBillingFields | null;
}

/**
 * The host the link points at. `sheez-app` and NOT the bare
 * `sheez-app.web.app`: only sheez-app carries this repo's `/api/**` → Cloud
 * Run rewrite, and the bare host is the retired React shell (see CLAUDE.md).
 */
export function platformAppUrl(): string {
  return (process.env.PLATFORM_APP_URL || 'https://sheez-app.web.app').replace(/\/+$/, '');
}

/** 12 chars of base64url — 72 bits, unguessable, and short enough for one SMS. */
function mintToken(): string {
  return crypto.randomBytes(9).toString('base64url');
}

function tokens() {
  return appDb().collection(TOKENS);
}
function index() {
  return appDb().collection(INDEX);
}
function tenants() {
  return appDb().collection('tenants');
}

export const renewalLinkService = {
  /**
   * This tenant's renewal link, minting one on first use. Idempotent: the
   * reverse-index doc is the single source of "which token is live", so two
   * concurrent sends can't hand out two different links.
   */
  async urlFor(tenantId: string): Promise<{ token: string; url: string }> {
    const idxRef = index().doc(tenantId);
    const existing = await idxRef.get();
    const live = existing.exists ? (existing.data()?.token as string | undefined) : undefined;
    if (live) {
      // Trust the index only if the token itself is still valid — a revoke
      // clears both, but a half-finished one must not hand out a dead link.
      const tok = await tokens().doc(live).get();
      if (tok.exists && !(tok.data() as TokenDoc).revokedAt) {
        return { token: live, url: `${platformAppUrl()}/renew/${live}` };
      }
    }

    const token = mintToken();
    await tokens().doc(token).set({
      tenantId,
      createdAt: FieldValue.serverTimestamp(),
      revokedAt: null,
      lastOpenedAt: null,
      openCount: 0,
    });
    await idxRef.set({ tenantId, token, updatedAt: FieldValue.serverTimestamp() });
    return { token, url: `${platformAppUrl()}/renew/${token}` };
  },

  /** Retire the current link and mint the next one. Returns the new link. */
  async rotate(tenantId: string): Promise<{ token: string; url: string }> {
    const idxRef = index().doc(tenantId);
    const existing = await idxRef.get();
    const live = existing.exists ? (existing.data()?.token as string | undefined) : undefined;
    if (live) {
      await tokens().doc(live).set({ revokedAt: FieldValue.serverTimestamp() }, { merge: true });
    }
    await idxRef.delete();
    return this.urlFor(tenantId);
  },

  /**
   * Resolve a token to its tenant. Throws the SAME 404 for an unknown token, a
   * revoked one and a dead tenant — a probe must not be able to tell them apart.
   */
  async resolve(token: string): Promise<{ tenantId: string; tenant: TenantSlice }> {
    const snap = await tokens().doc(token).get();
    if (!snap.exists) throw new AppError(404, 'This renewal link is not valid.');
    const doc = snap.data() as TokenDoc;
    if (doc.revokedAt) throw new AppError(404, 'This renewal link is not valid.');

    const tSnap = await tenants().doc(doc.tenantId).get();
    if (!tSnap.exists) throw new AppError(404, 'This renewal link is not valid.');
    const tenant = tSnap.data() as TenantSlice;
    if (tenant.isPlatform) throw new AppError(404, 'This renewal link is not valid.');
    if (tenant.status === 'ARCHIVED') throw new AppError(404, 'This renewal link is not valid.');

    return { tenantId: doc.tenantId, tenant };
  },

  /**
   * What the page shows: who this is for and what they owe. Deliberately thin —
   * a store name, the dates, and the amount. No customers, no sales, no staff.
   */
  async status(token: string) {
    const { tenantId, tenant } = await this.resolve(token);
    // Note the token click, so staff can see a reminder landed even when the
    // payment doesn't follow. Best-effort — never fail the page on it.
    tokens()
      .doc(token)
      .set(
        { lastOpenedAt: FieldValue.serverTimestamp(), openCount: FieldValue.increment(1) },
        { merge: true },
      )
      .catch(() => undefined);

    const billing = tenant.billing ?? null;
    const nowMs = Date.now();
    const state = deriveBillingState(billing, nowMs);
    const monthlyPriceCents = billing?.monthlyPriceCents ?? null;
    // What the checkout below will charge: the minimum term, or on an
    // extension enough months to clear what is owed (`initRenewal` agrees).
    const termMonths = renewalTermMonths(billing, nowMs);
    const amountCents =
      monthlyPriceCents != null && monthlyPriceCents > 0 ? monthlyPriceCents * termMonths : null;

    return {
      storeName: tenant.name,
      mode: billing?.mode ?? 'SUBSCRIPTION',
      currency: 'GHS',
      amountCents,
      termMonths,
      monthlyPriceCents,
      expiresAt: billing?.expiresAt ? new Date(billing.expiresAt.toMillis()).toISOString() : null,
      graceEndsAt: state.graceEndsAtMs ? new Date(state.graceEndsAtMs).toISOString() : null,
      daysLeft: state.daysLeft,
      configured: state.configured,
      inGrace: state.inGrace,
      blocked: state.blocked,
      /** True once the line is paid up again — the page flips to "you're all set". */
      current: state.configured && !state.inGrace && !state.blocked,
      ownerEmail: tenant.ownerEmail ?? null,
      tenantId,
    };
  },

  /**
   * Start the Paystack checkout for this link. Reuses `initRenewal` verbatim —
   * the price, the term, the payment doc and the metadata the webhook needs all
   * come from the one implementation, so a link payment and an in-app payment
   * are the same transaction in every respect but who clicked.
   */
  async startCheckout(token: string, input: { email?: string | null }) {
    const { tenantId, tenant } = await this.resolve(token);
    const email = (input.email || tenant.ownerEmail || '').trim().toLowerCase();
    if (!email || !email.includes('@')) {
      throw new AppError(400, 'An email address is required for the payment receipt.');
    }
    return tenantStorage.run({ tenantId, tenantSlug: tenant.slug }, () =>
      tenantSubscriptionService.initRenewal({
        email,
        // Paystack returns the payer here with ?reference=…; the page verifies.
        callbackUrl: `${platformAppUrl()}/renew/${token}`,
        // Nobody is signed in. The payment doc records who to credit, and this
        // marks HOW it was paid so a support question has an answer.
        userId: 'renewal-link',
      }),
    );
  },

  /**
   * Confirm and apply. `expectedTenantId` pins the reference to THIS link's
   * tenant, so a reference lifted from somewhere else 404s rather than
   * extending the wrong store.
   */
  async verify(token: string, reference: string) {
    const { tenantId } = await this.resolve(token);
    const result = await tenantSubscriptionService.verifyRenewal(reference, {
      expectedTenantId: tenantId,
    });
    const status = await this.status(token);
    return { ...result, status };
  },
};
