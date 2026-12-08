import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { tenantStorage } from '../lib/tenant-context.js';
import { toCents } from '../lib/money.js';
import { dialablePhone, usableCustomerName } from '../lib/marketplace-contact.js';
import { OrderChannel, PaymentMethod } from '../constants/enums.js';
import { customerService } from './customer.service.js';
import { deliveryOrderService } from './delivery-order.service.js';
import { deliveryZoneService } from './delivery-zone.service.js';
import { marketplaceService, parseMarketplaceItemId } from './marketplace.service.js';
import { publicOrderTypeError, publicPaymentMethodError } from './storefront-rules.js';

/**
 * ORDERS THAT ARRIVE FROM ASETENA.
 *
 * A customer orders banku on WhatsApp; Asetena writes the order to its own
 * database (it is the system of record) and then pushes it here. What lands in
 * the shop is NOT a new kind of order: it is an ordinary ONLINE delivery order,
 * created through `deliveryOrderService.create` exactly like one placed on the
 * shop's own storefront. It therefore appears in the cashier's Online Orders tab
 * at the POS, rings the new-order alarm, reaches the kitchen display, decrements
 * stock, and settles at the register — with no surface knowing or caring where
 * it came from.
 *
 * "Obeys all the rules" is the whole design, and the rules are not re-stated
 * here — they are CALLED:
 *   - `publicOrderTypeError` / `publicPaymentMethodError` (services/storefront-rules)
 *     — the same backstops the storefront uses, so a shop that has switched
 *     delivery off, or requires prepayment, refuses a WhatsApp order too;
 *   - `marketplaceService.resolveOrderableItems` — inactive, gift-only,
 *     private-only and staff-hidden items are unbuyable even by id;
 *   - `deliveryOrderService.create` — pricing, tax, the zone minimum, stock and
 *     kitchen dispatch all stay in the one place that already gets them right.
 *
 * THE SERVER OWNS THE PRICE. Asetena sends `unitPricePesewas` for what it quoted
 * the customer, and we ignore it for money: every line is priced from the shop's
 * own product doc. A quote that has gone stale is reported back in the result
 * (`quotedTotalPesewas` vs `totalPesewas`) rather than silently honoured or
 * silently rejected — the customer is already waiting on WhatsApp, and Asetena
 * can tell them the price moved.
 *
 * PAYMENT. Money does not move through this integration yet (§8 of the vendor
 * guide), so the order is created unpaid and pay-on-delivery: `paymentMethod:
 * CASH`, `awaitingPayment` false. That last one matters — an `awaitingPayment`
 * order is deliberately invisible to every staff surface until Paystack
 * confirms, and a WhatsApp order nobody is going to pay online with would sit
 * unseen until the sweep cancelled it 30 minutes later.
 */

/**
 * takenById for marketplace orders — the same trick the public storefront plays
 * with `PUBLIC`: a constant sentinel, so creating an order needs no user lookup
 * and the POS can tell at a glance who took it.
 */
export const MARKETPLACE_ORDER_TAKEN_BY = 'ASETENA';

/** Marker collection making a retried push idempotent. */
function externalOrders(tenantId: string) {
  return appDb().collection('tenants').doc(tenantId).collection('external_orders');
}

/** Firestore Timestamps and plain millis both turn up on these documents. */
function toMillis(value: unknown): number | undefined {
  if (!value) return undefined;
  if (typeof value === 'number') return value;
  const ts = value as { toMillis?: () => number };
  return typeof ts.toMillis === 'function' ? ts.toMillis() : undefined;
}

/** Firestore doc ids may not contain '/' and are capped; keys are ours anyway. */
function safeKey(key: string): string {
  return key.replace(/[^A-Za-z0-9._:-]/g, '_').slice(0, 200);
}

/**
 * How long a claimed-but-unfinished push blocks a retry.
 *
 * The claim is written before the order, so a crash between the two would
 * otherwise wedge that order forever. After this window a retry takes the claim
 * over — long enough that a slow-but-alive first attempt (the budget is 8s)
 * cannot be double-written, short enough that Asetena's next retry succeeds.
 */
const CLAIM_STALE_MS = 90_000;

export interface MarketplaceOrderItemInput {
  menuItemId: string;
  quantity: number;
  name?: string;
  unitPricePesewas?: number;
}

export interface MarketplaceOrderInput {
  vendorId?: string;
  externalId: string;
  idempotencyKey?: string;
  code?: string | null;
  source?: string | null;
  customerProfileId?: string | null;
  /**
   * The customer's real name and number, per §8 of the vendor spec. REQUIRED
   * here: a shop that cannot ring the person it is delivering to cannot fulfil
   * the order (see lib/marketplace-contact.ts).
   */
  customerName?: string | null;
  customerPhone?: string | null;
  items: MarketplaceOrderItemInput[];
  deliveryNote?: string | null;
  delivery?: {
    label?: string | null;
    area?: string | null;
    region?: string | null;
    point?: { lat?: number | null; lng?: number | null } | null;
    source?: string | null;
  } | null;
  totals?: { totalPesewas?: number | null; deliveryFeePesewas?: number | null } | null;
}

/** The order as it was actually written — priced by us, not by the caller. */
export interface MarketplaceOrderRecord {
  orderId: string;
  orderNumber: string;
  status: string;
  vendorId: string;
  /** What the shop will actually collect, priced from its own menu. */
  totalPesewas: number;
  subtotalPesewas: number;
  deliveryFeePesewas: number;
  /** Present only when Asetena's quote no longer matches the shop's prices. */
  quotedTotalPesewas?: number;
  priceChanged?: boolean;
}

/** Where a marketplace order has got to, in the shop's own vocabulary. */
export interface MarketplaceOrderStatus {
  found: boolean;
  externalId: string;
  orderId?: string;
  orderNumber?: string;
  /** DeliveryOrderStatus: PENDING, CONFIRMED, PREPARING, READY, DISPATCHED, DELIVERED, CANCELLED. */
  status?: string;
  /**
   * KitchenStatus, when this shop runs a kitchen display. Absent when it does
   * not -- an order there is stamped SERVED at creation and the counter drives
   * the delivery status directly, so a missing kitchen stage means "no kitchen"
   * rather than "not started".
   */
  kitchenStatus?: string | null;
  updatedAt?: number;
  deliveredAt?: number;
}

/**
 * One shape for both outcomes, not a discriminated union: this repo compiles
 * with `strictNullChecks: false`, where narrowing on an `accepted` flag does
 * nothing and every downstream field access would need a cast.
 *
 * `error` is always a sentence a model can act on — never a code or a stack
 * trace, because it reaches a customer on WhatsApp reworded.
 */
export interface MarketplaceOrderOutcome {
  accepted: boolean;
  order?: MarketplaceOrderRecord;
  error?: string;
  /** The push may succeed if tried again (a race, or a transient failure). */
  retryable?: boolean;
  /** This exact externalId had already been placed; `order` is the original. */
  duplicate?: boolean;
}

function normalizeArea(value: string | null | undefined): string {
  return (value ?? '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
}

/**
 * EVERY OUTCOME IS LOGGED, ESPECIALLY THE REFUSALS.
 *
 * A refusal is a 200 with an `error` sentence — deliberately, because an MCP
 * `isError` reads to the model as "the tool broke" and makes it retry. The cost
 * of that choice is that the partner's own trace says "ok" for an order the shop
 * never received, and on 2026-08-11 that is exactly what happened: an order was
 * refused, Asetena recorded the push as `ok`, the POS stayed empty, and we had
 * NOTHING — no log line, no document — to say why.
 *
 * So: one line per attempt, refusals at ERROR so a log-based metric can page on
 * them. Never log the whole payload (it carries a delivery address).
 */
function logOutcome(
  stage: string,
  input: MarketplaceOrderInput,
  outcome: MarketplaceOrderOutcome,
  vendorId?: string,
) {
  const base = {
    stage,
    vendorId: vendorId ?? input.vendorId ?? null,
    externalId: input.externalId,
    code: input.code ?? null,
    items: input.items?.length ?? 0,
  };
  if (outcome.accepted) {
    console.log(
      `[marketplace] order accepted ${JSON.stringify({ ...base, orderNumber: outcome.order?.orderNumber, duplicate: !!outcome.duplicate })}`,
    );
  } else {
    console.error(
      `[marketplace] ORDER REFUSED ${JSON.stringify({ ...base, reason: outcome.error })}`,
    );
  }
}

export const marketplaceOrderService = {
  /**
   * Place one Asetena order against one store.
   *
   * Never throws for an expected refusal — a thrown stack trace reaches a
   * customer on WhatsApp as "something went wrong". Returns either the created
   * order or a sentence explaining what to do instead.
   */
  async place(input: MarketplaceOrderInput): Promise<MarketplaceOrderOutcome> {
    const outcome = await this.attempt(input);
    logOutcome('place_order', input, outcome);
    return outcome;
  },

  /** The attempt itself. Every exit is logged by `place` above. */
  async attempt(input: MarketplaceOrderInput): Promise<MarketplaceOrderOutcome> {
    const externalId = (input.externalId || input.idempotencyKey || '').trim();
    if (!externalId) {
      return { accepted: false, error: 'externalId is required so a retry cannot place the order twice.' };
    }
    if (!input.items?.length) {
      return { accepted: false, error: 'An order needs at least one item.' };
    }

    // ── Who is the rider looking for, and what do they ring? ────────────────
    //
    // Refused BEFORE the idempotency claim: a push with no contact details never
    // reached a kitchen, so it should not hold a claim while the agent goes and
    // asks. The corrected retry comes back under the SAME externalId and places
    // the order once, which is the whole point of the claim.
    //
    // Both messages tell the agent exactly what to do next and that the id is
    // reusable — a refusal a model cannot act on becomes "the restaurant is
    // unavailable" to the customer, which is a lie.
    const customerName = usableCustomerName(input.customerName);
    if (!customerName) {
      return {
        accepted: false,
        error:
          "This restaurant needs the customer's name before it can send a rider. Ask what name the rider should ask for, then place the order again with the same externalId.",
      };
    }
    const customerPhone = dialablePhone(input.customerPhone);
    if (!customerPhone) {
      return {
        accepted: false,
        error: input.customerPhone
          ? "That phone number is not one this restaurant can call. Send the customer's number in full (e.g. 233201110001), then place the order again with the same externalId."
          : 'This restaurant needs a phone number it can call on delivery. Send the customer\'s number with the order and place it again with the same externalId.',
      };
    }

    // ── Which store? ────────────────────────────────────────────────────────
    // Asetena's order payload carries menu item ids but not always a vendor, so
    // fall back to the store baked into the item id (`{tenantId}:{productId}`).
    // Every line must belong to the SAME store: one order is one kitchen.
    const fromItems = new Set(
      input.items
        .map((i) => parseMarketplaceItemId(String(i.menuItemId ?? ''))?.tenantId)
        .filter((t): t is string => !!t),
    );
    if (fromItems.size > 1) {
      return {
        accepted: false,
        error: 'Those items belong to different vendors. Place one order per vendor.',
      };
    }
    const itemTenant = fromItems.size === 1 ? [...fromItems][0]! : '';
    const claimedVendorId = input.vendorId?.trim() ?? '';
    if (!claimedVendorId && !itemTenant) {
      return {
        accepted: false,
        error: 'vendorId is required — pass the id from list_vendors or search_menu_by_dish.',
      };
    }

    // RESOLVE THE STORE BEFORE JUDGING WHETHER THE ITEMS BELONG TO IT.
    //
    // The caller's `vendorId` is whatever THEY store for this restaurant, which
    // is not always the id we published: a partner that namespaces vendors
    // across platforms sends something like `sheez_<ourId>`. Comparing that
    // string against the tenant baked into the item ids rejected an order whose
    // items were plainly ours — "Those items do not belong to that vendor" for a
    // vendor that WAS the vendor (2026-08-11, order ASE-73HD).
    //
    // So: try the id they sent (doc id or slug), and fall back to the tenant the
    // ITEM IDS name. The items are ours and self-identifying; they are better
    // evidence of which kitchen this order is for than a foreign id string.
    const vendor =
      (claimedVendorId ? await marketplaceService.getDiscoverableVendor(claimedVendorId) : null) ??
      (itemTenant ? await marketplaceService.getDiscoverableVendor(itemTenant) : null);
    if (!vendor) {
      return {
        accepted: false,
        error: 'That vendor is not taking orders right now. Search again for another one nearby.',
      };
    }
    // Now the check can be made against something real: every item must belong
    // to the store we resolved, whatever the caller called it.
    if (itemTenant && itemTenant !== vendor.tenant.id && itemTenant !== vendor.tenant.slug) {
      return { accepted: false, error: 'Those items do not belong to that vendor.' };
    }
    // From here on use the canonical doc id, whatever the caller sent.
    const tenantId = vendor.tenant.id;
    const tenantSlug = vendor.tenant.slug;

    // ── Idempotency ─────────────────────────────────────────────────────────
    const claim = await this.claim(tenantId, externalId);
    if (claim.kind === 'existing') {
      return { accepted: true, order: claim.order, duplicate: true };
    }
    if (claim.kind === 'in_flight') {
      return {
        accepted: false,
        error: 'That order is already being placed. Wait a moment and check again before retrying.',
        retryable: true,
      };
    }

    try {
      const result = await this.write(tenantId, tenantSlug, externalId, input);
      if (result.accepted && result.order) {
        await externalOrders(tenantId)
          .doc(safeKey(externalId))
          .set({ order: result.order, completedAt: FieldValue.serverTimestamp() }, { merge: true });
      } else {
        await this.recordRefusal(tenantId, externalId, input, result.error);
      }
      return result;
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      await this.recordRefusal(tenantId, externalId, input, message);
      return {
        accepted: false,
        error: `Could not place the order with this vendor: ${message}`,
        retryable: true,
      };
    }
  },

  /**
   * Keep the refused attempt, but release its claim.
   *
   * This used to `delete()` the marker, on the reasoning that a refusal is not
   * a placed order and a corrected retry must not be met with "already being
   * placed". That half was right and is preserved — clearing `claimedAt` frees
   * the key immediately. Deleting the DOCUMENT was wrong: it erased the only
   * evidence that Asetena had tried at all, which is how a real refused order
   * (2026-08-11) became undiagnosable — the partner's trace said `ok`, the POS
   * was empty, and nothing here disagreed.
   *
   * Never throws: failing to write the audit trail must not turn a clean
   * refusal into a 500.
   */
  async recordRefusal(
    tenantId: string,
    externalId: string,
    input: MarketplaceOrderInput,
    reason?: string,
  ) {
    try {
      await externalOrders(tenantId).doc(safeKey(externalId)).set(
        {
          externalId,
          code: input.code ?? null,
          source: input.source ?? null,
          refusedAt: FieldValue.serverTimestamp(),
          refusedReason: reason ?? null,
          refusedItemIds: (input.items ?? []).map((i) => String(i.menuItemId)).slice(0, 40),
          // Frees the key so a corrected retry claims it (see `claim`).
          claimedAt: null,
        },
        { merge: true },
      );
    } catch (err) {
      console.error('[marketplace] could not record refusal:', err);
    }
  },

  /**
   * Claim `externalId` for this push, or report that it is already taken.
   *
   * The read and the write are one transaction, so two retries racing each other
   * — which is exactly what a timeout produces — cannot both decide they are
   * first. This is the guarantee that a customer is not charged for, and a
   * kitchen does not cook, the same order twice.
   */
  /**
   * Where an order got to, by the id the partner gave us when placing it.
   *
   * The pull half of fulfilment. A partner that cannot receive our push -- or
   * missed one, which is the normal case for any webhook -- asks this instead,
   * and gets the same answer the push would have carried.
   *
   * `vendorId` is optional and worth passing: with it this is one document
   * read, without it a collection-group query across every tenant's claims.
   */
  async status(externalId: string, vendorId?: string): Promise<MarketplaceOrderStatus> {
    const key = safeKey(String(externalId ?? '').trim());
    if (!key) return { found: false, externalId };

    let tenantId = vendorId?.trim() || '';
    let claim: FirebaseFirestore.DocumentData | undefined;

    if (tenantId) {
      const doc = await externalOrders(tenantId).doc(key).get();
      claim = doc.exists ? doc.data() : undefined;
    } else {
      const snap = await appDb()
        .collectionGroup('external_orders')
        .where('externalId', '==', String(externalId).trim())
        .limit(1)
        .get();
      if (!snap.empty) {
        claim = snap.docs[0]!.data();
        // .../tenants/{tenantId}/external_orders/{key}
        tenantId = snap.docs[0]!.ref.parent.parent?.id ?? '';
      }
    }

    const orderId = claim?.order?.orderId as string | undefined;
    if (!orderId || !tenantId) return { found: false, externalId };

    const order = await tenantStorage.run({ tenantId, tenantSlug: '' }, () =>
      deliveryOrderService.getById(orderId),
    );
    if (!order) return { found: false, externalId };

    return {
      found: true,
      externalId,
      orderId,
      orderNumber: order.orderNumber,
      status: order.status,
      kitchenStatus: order.kitchenStatus ?? null,
      updatedAt: toMillis(order.updatedAt),
      ...(order.deliveredAt ? { deliveredAt: toMillis(order.deliveredAt) } : {}),
    };
  },

  async claim(
    tenantId: string,
    externalId: string,
  ): Promise<{ kind: 'claimed' | 'in_flight' | 'existing'; order?: MarketplaceOrderRecord }> {
    const ref = externalOrders(tenantId).doc(safeKey(externalId));
    return appDb().runTransaction(async (t) => {
      const snap = await t.get(ref);
      const data = snap.data() as
        | { order?: MarketplaceOrderRecord; claimedAt?: Timestamp }
        | undefined;
      if (data?.order) return { kind: 'existing' as const, order: data.order };
      const claimedAt = data?.claimedAt?.toMillis?.() ?? 0;
      if (claimedAt && Date.now() - claimedAt < CLAIM_STALE_MS) {
        return { kind: 'in_flight' as const };
      }
      t.set(
        ref,
        { externalId, claimedAt: FieldValue.serverTimestamp() },
        { merge: true },
      );
      return { kind: 'claimed' as const };
    });
  },

  /** The order itself, inside the vendor's tenant context. */
  async write(
    vendorId: string,
    tenantSlug: string,
    externalId: string,
    input: MarketplaceOrderInput,
  ): Promise<MarketplaceOrderOutcome> {
    const config = await marketplaceService.getConfig(vendorId);

    // Item resolution happens OUTSIDE the tenant scope below because it opens
    // its own; it is also the check that makes hidden items unbuyable.
    const resolved = await marketplaceService.resolveOrderableItems(
      vendorId,
      tenantSlug,
      input.items.map((i) => String(i.menuItemId ?? '')),
    );
    if (resolved.error) return { accepted: false, error: resolved.error };

    return tenantStorage.run({ tenantId: vendorId, tenantSlug }, async () => {
      // The shop's own rules, in the shop's own words.
      const typeErr = await publicOrderTypeError('DELIVERY');
      if (typeErr) return { accepted: false, error: typeErr };
      // Unpaid on arrival (§8: money is not moving through this integration
      // yet), so this is the pay-on-delivery gate — a shop that requires
      // prepayment for delivery cannot accept a WhatsApp order today.
      const payErr = await publicPaymentMethodError('CASH', 'DELIVERY');
      if (payErr) return { accepted: false, error: payErr };

      // ── Where is it going? ────────────────────────────────────────────────
      // Asetena speaks in place names, not our zone ids, so match its area or
      // label to an active zone by name. On a match the shop's own fee and
      // minimum apply, exactly as if the customer had picked it at checkout.
      // With no match we charge the fee we published to the marketplace — the
      // number this customer was actually quoted.
      const label = input.delivery?.label?.trim() || null;
      const area = input.delivery?.area?.trim() || null;
      let deliveryZoneId: string | undefined;
      const zones = await deliveryZoneService.listActivePublic();
      if (zones.length) {
        const wanted = [area, label].map(normalizeArea).filter(Boolean);
        const match = zones.find((z) => wanted.includes(normalizeArea(z.name)));
        if (match) deliveryZoneId = match.id;
      }

      // ── Who is it for? ───────────────────────────────────────────────────
      // Validated in `attempt()` before the claim was taken, so both are real
      // here; re-derived rather than threaded through the signature because both
      // helpers are pure and this keeps the one definition of "usable contact".
      //
      // The profile id is still the primary identity — it is what keeps a
      // returning WhatsApp customer on ONE record (their history, their tier)
      // even if their number changes, and it is how every order placed before
      // contact details were required is filed. See
      // `findOrCreateForMarketplace`, which upgrades such a record in place
      // rather than minting a second one.
      const profileId = input.customerProfileId?.trim() ?? '';
      const customer = await customerService.findOrCreateForMarketplace({
        profileId,
        phone: dialablePhone(input.customerPhone)!,
        name: usableCustomerName(input.customerName)!,
        defaultAddress: label ?? undefined,
      });

      const point = input.delivery?.point;
      const hasPoint =
        typeof point?.lat === 'number' && typeof point?.lng === 'number';
      // `deriveFulfillmentType` reads the fulfilment type back out of these
      // notes by substring, so a drop-off called "Pickup Junction" would file a
      // delivery as a takeaway. Strip the two tokens it looks for from anything
      // a customer typed; our own "Order Type: DELIVERY" is added after.
      const safeText = (s: string) => s.replace(/\b(PICKUP|DINE_IN)\b/gi, '');
      const internalNotes = [
        `Asetena order${input.code ? ` ${safeText(input.code)}` : ''} — WhatsApp marketplace`,
        label ? `Drop-off: ${safeText(label)}` : null,
        input.delivery?.region ? `Region: ${safeText(input.delivery.region)}` : null,
        hasPoint ? `Pin: ${point!.lat}, ${point!.lng}` : null,
        'Order Type: DELIVERY',
      ]
        .filter(Boolean)
        .join(' · ');

      const order = await deliveryOrderService.create({
        customerId: customer.id,
        // §7: `delivery` is null more often than you would expect — a customer
        // can order without ever naming an area. Fall back to the note rather
        // than rejecting an order the customer has already placed.
        deliveryAddress: label || input.deliveryNote?.trim() || 'DELIVERY (WhatsApp)',
        landmark: input.deliveryNote?.trim() || undefined,
        deliveryZoneId,
        // ONLINE, not a new channel of its own: that single value is what puts
        // the order in the cashier's Online Orders tab and keeps every existing
        // report, filter and count correct without knowing Asetena exists.
        channel: OrderChannel.ONLINE,
        paymentMethod: PaymentMethod.CASH,
        internalNotes,
        items: input.items.map((i) => ({
          productId: resolved.productIds.get(String(i.menuItemId))!,
          quantity: Math.max(1, Math.round(Number(i.quantity) || 1)),
        })),
        takenById: MARKETPLACE_ORDER_TAKEN_BY,
        deliveryFeeCentsOverride: deliveryZoneId ? undefined : config.deliveryFeePesewas ?? undefined,
        external: { source: input.source?.trim() || 'asetena-whatsapp', orderId: externalId, code: input.code ?? null },
      });

      // Back to integer pesewas via the string-parsing converter — `* 100` on a
      // JS float is how a total quietly loses a pesewa.
      const quoted = input.totals?.totalPesewas ?? null;
      const totalPesewas = toCents(order!.total);
      const subtotalPesewas = toCents(order!.subtotal);
      const deliveryFeePesewas = toCents(order!.deliveryFee);

      return {
        accepted: true,
        order: {
          orderId: order!.id,
          orderNumber: order!.orderNumber,
          status: order!.status,
          vendorId,
          totalPesewas,
          subtotalPesewas,
          deliveryFeePesewas,
          // The quote is REPORTED, never enforced and never silently honoured.
          // The customer is already waiting; Asetena can tell them the price
          // moved, which is better than an order that fails or a shop that is
          // paid yesterday's price.
          ...(quoted !== null && quoted !== totalPesewas
            ? { quotedTotalPesewas: quoted, priceChanged: true }
            : {}),
        },
      };
    });
  },
};

/** Exported for the pin test. */
export { externalOrders as marketplaceExternalOrders };
