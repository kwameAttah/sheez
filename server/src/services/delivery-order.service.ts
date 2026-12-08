import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import {
  DeliveryOrderStatus,
  OrderChannel,
  PaymentMethod,
  PaymentStatus,
  StockAdjustmentType,
  type PrivateRefundStatus,
} from '../constants/enums.js';
import {
  getTenantRoot,
  getTenantId,
  getBranchId,
  tenantStorage,
  DEFAULT_BRANCH_ID,
} from '../lib/tenant-context.js';
import { appDb } from '../lib/firestore.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';
import { assertKitchenFinished } from '../lib/kitchen-gate.js';
import { couponService } from './coupon.service.js';
import { billingContextService } from './billing-context.service.js';
import { featureFlagService } from './feature-flag.service.js';
import { kitchenEnabledAt } from './kitchen-routing.js';
import { branchService } from './branch.service.js';
import { getStockMode, productStockRef, productTracksStock } from './stock-mode.js';
import { settingsService } from './settings.service.js';
import { ingredientConsumptionService } from './ingredient-consumption.service.js';
import { deliverySmsService } from './delivery-sms.service.js';
import { notifyOrderStage, type OrderReceipt } from './marketplace-notify.service.js';

export interface OrderItemInput {
  productId: string;
  quantity: number;
  notes?: string;
  modifiers?: Array<{ modifierId: string; groupId: string }>;
}

export interface CreateDeliveryOrderInput {
  customerId: string;
  deliveryAddress: string;
  landmark?: string;
  deliveryZoneId?: string;
  channel?: OrderChannel;
  paymentMethod?: PaymentMethod;
  customerNotes?: string;
  internalNotes?: string;
  isScheduled?: boolean;
  scheduledFor?: string;
  items: OrderItemInput[];
  takenById: string;
  couponCode?: string;
  // Private (link-only) pre-orders: the link the order came through and the
  // delivery day it was placed for ('YYYY-MM-DD', cheap equality/range queries).
  privateLinkId?: string;
  deliveryDate?: string;
  // Multi-day checkout: the id shared by every per-day order created together
  // (paid with one gateway charge, confirmed with one summary message).
  batchId?: string;
  // Answers to the admin-built checkout form (label snapshotted so renames
  // don't rewrite history).
  formResponses?: Array<{ id: string; label: string; value: string | number | boolean }>;
  // The customer chose to pay online and hasn't yet. Keeps the order off EVERY
  // staff surface (and off the cashier's alarm) until Paystack confirms — see
  // `awaitingPayment` on DeliveryOrderDoc.
  awaitingPayment?: boolean;
  // The customer accepted the storefront Terms of Service + Refund Policy at
  // checkout. Present only when the tenant has terms enabled; `version` is the
  // policy version they agreed to. Snapshotted for the dispute/audit trail.
  termsAcceptance?: { version: number };
  // Delivery fee for an order that carries no zone of ours.
  //
  // ONLY for orders that arrive from an external marketplace (Asetena), where
  // the fee the customer was quoted came from OUR published marketplace listing
  // rather than from a zone the customer picked. Without it the order would be
  // written with a zero delivery fee and the rider would collect less than the
  // customer agreed to pay. Ignored whenever `deliveryZoneId` is set — a real
  // zone always wins, because the zone IS the fee (and the minimum) the shop set
  // for that area.
  deliveryFeeCentsOverride?: number;
  // Where a non-Sheez order came from, so it can be recognised, reconciled
  // and (above all) not placed twice. Absent on every order this system has ever
  // written, and Firestore's `==` never matches a missing field, so no existing
  // read, report or query changes.
  external?: {
    source: string;
    orderId: string;
    code?: string | null;
  };
}

export interface UpdateDeliveryOrderInput {
  status?: DeliveryOrderStatus;
  driverId?: string;
  paymentStatus?: PaymentStatus;
  amountPaid?: number;
  customerNotes?: string;
  internalNotes?: string;
  cancelReason?: string;
}

export interface DeliveryOrderListParams {
  status?: DeliveryOrderStatus;
  customerId?: string;
  driverId?: string;
  isGiftOrder?: boolean;
  startDate?: string;
  endDate?: string;
  // Filter on the day the food is FOR (private orders' `deliveryDate`, gift
  // orders' `giftDetail.deliveryDate`) rather than when the order was placed.
  deliveryDateStart?: string;
  deliveryDateEnd?: string;
  page?: number;
  limit?: number;
}

export interface DeliveryOrderDoc {
  orderNumber: string;
  customerId: string;
  customerName: string | null;
  customerPhone: string | null;
  deliveryAddress: string;
  landmark: string | null;
  deliveryZoneId: string | null;
  deliveryZoneName: string | null;
  channel: OrderChannel;
  subtotalCents: number;
  deliveryFeeCents: number;
  taxCents: number;
  totalCents: number;
  amountPaidCents: number;
  couponId: string | null;
  couponCode: string | null;
  couponDiscountCents: number;
  paymentMethod: PaymentMethod;
  paymentStatus: PaymentStatus;
  // The customer picked "pay online" and the money has NOT landed yet.
  //
  // Distinct from `paymentStatus: PENDING`, which is also the correct resting
  // state of a legitimate cash / pay-on-delivery / pay-later order that staff
  // MUST see. This flag means only "we are waiting on Paystack", and while it is
  // true the order is excluded from every staff-facing read — POS, kitchen,
  // delivery, driver pools, counts and money totals — so the cashier is never
  // even alerted to an order nobody has paid for. Cleared by markPaidByNumber /
  // markBatchPaid the moment payment is confirmed. Abandoned orders are
  // auto-cancelled by expireAwaitingPayment().
  //
  // Read it as `!== true`, never `=== false`: orders created before this field
  // existed don't carry it and must stay visible.
  awaitingPayment?: boolean;
  // Online processing fee added on top of `totalCents` when the customer paid
  // online (platform revenue — NOT part of the order/goods total). Set at
  // /payments/initialize; the customer is charged `totalCents + processingFeeCents`.
  processingFeeCents?: number;
  // Which Paystack account collected this online payment: 'CENTRAL' (platform
  // gateway — fee is captured automatically) or 'OWN' (tenant's own account —
  // fee lands with the tenant and is reconciled out-of-band). Null for cash.
  processingFeeMode?: 'CENTRAL' | 'OWN' | null;
  // Paystack transaction reference persisted at /payments/initialize, so a
  // webhook (or a retry) can reconcile the order without re-parsing the number.
  paymentReference?: string | null;
  customerNotes: string | null;
  internalNotes: string | null;
  cancelReason: string | null;
  isScheduled: boolean;
  scheduledFor: Timestamp | null;
  isGiftOrder: boolean;
  giftDetail?: {
    senderName: string;
    senderPhone: string;
    receiverName: string;
    receiverPhone: string;
    cardMessage: string | null;
    occasion: string | null;
    deliveryDate: Timestamp | null;
  } | null;
  // Private (link-only) pre-orders. `deliveryDate` is the 'YYYY-MM-DD' the food
  // is for; refund* track the customer-cancel refund lifecycle (Paystack money
  // back), separate from paymentStatus so a failed refund can be retried.
  privateLinkId?: string | null;
  isPrivateOrder?: boolean;
  deliveryDate?: string | null;
  batchId?: string | null;
  formResponses?: Array<{ id: string; label: string; value: string | number | boolean }> | null;
  refundStatus?: PrivateRefundStatus | null;
  refundCents?: number | null;
  refundReference?: string | null;
  refundedAt?: Timestamp | null;
  refundFailReason?: string | null;
  // ── Abandoned-checkout recovery (see abandoned-checkout.service.ts) ────────
  // Where this abandoned pay-online order sits in the shop's follow-up pipeline.
  // DELIBERATELY separate from `status`: the sweep auto-cancels an unpaid order
  // after 30 minutes to free its held coupon, and if that also moved the card to
  // CANCELLED then every lead would land there within half an hour and the board
  // would tell the shop nothing. Only a person moves this.
  //
  // Absent on every order ever written before this field existed — and
  // Firestore's `==` never matches a missing field — so the default lives in
  // `toRecoveryDto()` on read (no field = NEW). No backfill, no index.
  recoveryStage?: 'NEW' | 'CONTACTED' | 'CANCELLED';
  recoveryNote?: string | null;
  recoveryUpdatedAt?: Timestamp | null;
  recoveryUpdatedById?: string | null;
  // Stamped when a human lifted the `awaitingPayment` veil by hand (the shop
  // called the customer and chose to honour the order). Distinguishes a
  // recovered order from one Paystack actually paid for, which is the whole
  // reason its `paymentStatus` stays PENDING.
  recoveryReleasedAt?: Timestamp | null;
  recoveryReleasedById?: string | null;
  // ── External marketplace provenance (Asetena) ─────────────────────────────
  // Set only on orders pushed in from an outside marketplace. The order is an
  // ordinary ONLINE order in every other respect — it sits in the cashier's
  // Online Orders tab, reaches the kitchen, decrements stock and settles at the
  // register exactly like a storefront order — so nothing reads these to decide
  // behaviour. They exist to recognise the order (`externalCode` is the short
  // code the customer can quote on WhatsApp) and to make a retried push
  // idempotent (`externalOrderId`). Absent on every order written before this
  // shipped, which is exactly why nothing else had to change.
  externalSource?: string | null;
  externalOrderId?: string | null;
  externalCode?: string | null;
  status: DeliveryOrderStatus;
  kitchenStatus: string;
  kitchenSentAt: Timestamp | null;
  kitchenReadyAt: Timestamp | null;
  // Set when the order is settled & closed at the POS register (converted to a
  // `sales` doc). Used to (a) drop it from the cashier's open-orders list and
  // (b) exclude it from delivery-revenue aggregations so it isn't counted
  // twice (the linked sale carries the revenue).
  settledSaleId: string | null;
  settledReceiptNumber: string | null;
  driverId: string | null;
  driverName: string | null;
  branchId: string;
  takenById: string;
  takenByName: string | null;
  preparingAt: Timestamp | null;
  readyAt: Timestamp | null;
  dispatchedAt: Timestamp | null;
  deliveredAt: Timestamp | null;
  // Set once stock has been decremented for a non-POS-settled delivery (the
  // POS-settle path decrements via the linked sale instead). Guards against
  // double-decrementing when an order re-enters DELIVERED.
  stockApplied?: boolean;
  stockAppliedAt?: Timestamp | null;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface OrderItemDoc {
  productId: string;
  productName: string;
  productSku: string | null;
  productCategoryId: string | null;
  productCategoryName: string | null;
  productCategoryColor: string | null;
  quantity: number;
  unitPriceCents: number;
  totalCents: number;
  notes: string | null;
  modifiers: unknown[] | null;
  modifierTotalCents: number;
  giftPackageId: string | null;
  giftPackageName: string | null;
  createdAt: Timestamp;
}

export function deliveryOrders() {
  return getTenantRoot().collection('delivery_orders');
}
function customers() {
  return getTenantRoot().collection('customers');
}
function products() {
  return getTenantRoot().collection('products');
}
function deliveryZones() {
  return getTenantRoot().collection('delivery_zones');
}
function modifierGroups() {
  return getTenantRoot().collection('modifier_groups');
}
function settingsRef() {
  return getTenantRoot().collection('settings').doc('store');
}
export function statusHistory() {
  return getTenantRoot().collection('delivery_order_status_history');
}
function users() {
  return getTenantRoot().collection('users');
}
function stockAdjustments() {
  return getTenantRoot().collection('stock_adjustments');
}

async function userName(userId: string | null) {
  if (!userId) return null;
  const doc = await users().doc(userId).get();
  if (!doc.exists) return null;
  return (doc.data() as { name: string }).name;
}

async function generateOrderNumber(): Promise<string> {
  for (let i = 0; i < 10; i++) {
    const candidate = `#${Math.floor(100000 + Math.random() * 900000)}`;
    const existing = await deliveryOrders()
      .where('orderNumber', '==', candidate)
      .limit(1)
      .get();
    if (existing.empty) return candidate;
  }
  return `#${Date.now().toString().slice(-6)}`;
}

export async function loadItems(orderId: string) {
  const snap = await deliveryOrders()
    .doc(orderId)
    .collection('items')
    .orderBy('createdAt', 'asc')
    .get();
  return snap.docs.map((d) => {
    const data = d.data() as OrderItemDoc;
    return {
      id: d.id,
      productId: data.productId,
      productName: data.productName,
      productSku: data.productSku,
      quantity: data.quantity,
      unitPrice: fromCents(data.unitPriceCents),
      total: fromCents(data.totalCents),
      notes: data.notes,
      modifiers: data.modifiers,
      modifierTotal: fromCents(data.modifierTotalCents),
      giftPackageId: data.giftPackageId,
      product: {
        id: data.productId,
        name: data.productName,
        sku: data.productSku,
        category: data.productCategoryId
          ? {
              id: data.productCategoryId,
              name: data.productCategoryName,
              color: data.productCategoryColor,
            }
          : null,
      },
      giftPackage: data.giftPackageId
        ? { id: data.giftPackageId, name: data.giftPackageName }
        : null,
    };
  });
}

/**
 * Fulfillment intent for a delivery order. Public-storefront orders encode it in
 * `deliveryAddress` ('PICKUP' / 'DINE_IN') plus an internal note; everything else
 * is a real delivery. Mirrors the public order-tracking derivation, mapped to the
 * POS `OrderType` vocabulary (PICKUP → TAKE_AWAY) so the cashier's settle flow can
 * pre-select it directly.
 */
export function deriveFulfillmentType(
  deliveryAddress: string,
  internalNotes: string | null
): 'DELIVERY' | 'TAKE_AWAY' | 'DINE_IN' {
  if (deliveryAddress === 'DINE_IN' || internalNotes?.includes('DINE_IN')) {
    return 'DINE_IN';
  }
  if (deliveryAddress === 'PICKUP' || internalNotes?.includes('PICKUP')) {
    return 'TAKE_AWAY';
  }
  return 'DELIVERY';
}

export function shapeOrder(
  id: string,
  data: DeliveryOrderDoc,
  items: Awaited<ReturnType<typeof loadItems>>
) {
  return {
    id,
    orderNumber: data.orderNumber,
    customerId: data.customerId,
    customer: { id: data.customerId, name: data.customerName, phone: data.customerPhone },
    deliveryAddress: data.deliveryAddress,
    landmark: data.landmark,
    deliveryZoneId: data.deliveryZoneId,
    deliveryZone: data.deliveryZoneId
      ? { id: data.deliveryZoneId, name: data.deliveryZoneName }
      : null,
    channel: data.channel,
    orderType: deriveFulfillmentType(data.deliveryAddress, data.internalNotes),
    subtotal: fromCents(data.subtotalCents),
    deliveryFee: fromCents(data.deliveryFeeCents),
    tax: fromCents(data.taxCents),
    total: fromCents(data.totalCents),
    processingFee: fromCents(data.processingFeeCents ?? 0),
    amountPaid: fromCents(data.amountPaidCents),
    couponId: data.couponId,
    couponCode: data.couponCode,
    couponDiscount: fromCents(data.couponDiscountCents),
    paymentMethod: data.paymentMethod,
    paymentStatus: data.paymentStatus,
    // "Chose to pay online, hasn't paid yet" — NOT the same as a legitimate
    // pay-later order, which also rests at paymentStatus PENDING. Exposed so the
    // customer's own tracking page can tell the two apart (staff surfaces filter
    // these orders out entirely, so they never see it).
    awaitingPayment: data.awaitingPayment === true,
    customerNotes: data.customerNotes,
    internalNotes: data.internalNotes,
    cancelReason: data.cancelReason,
    isScheduled: data.isScheduled,
    scheduledFor: data.scheduledFor?.toDate() ?? null,
    isGiftOrder: data.isGiftOrder,
    giftDetail: data.giftDetail
      ? { ...data.giftDetail, deliveryDate: data.giftDetail.deliveryDate?.toDate() ?? null }
      : null,
    privateLinkId: data.privateLinkId ?? null,
    isPrivateOrder: data.isPrivateOrder === true,
    deliveryDate: data.deliveryDate ?? null,
    batchId: data.batchId ?? null,
    formResponses: data.formResponses ?? null,
    refundStatus: data.refundStatus ?? null,
    refundAmount: data.refundCents != null ? fromCents(data.refundCents) : null,
    refundReference: data.refundReference ?? null,
    refundedAt: data.refundedAt?.toDate() ?? null,
    refundFailReason: data.refundFailReason ?? null,
    // Store credit issued when this order was cancelled (null = none).
    storeCreditAmount:
      (data as any).storeCreditCents != null ? fromCents((data as any).storeCreditCents) : null,
    paymentReference: data.paymentReference ?? null,
    // Marketplace provenance. Exposed so the cashier can SEE that an order came
    // from WhatsApp and quote its short code back to the customer — until now
    // the only trace was a line in `internalNotes` that the app never reads, so
    // an Asetena order was indistinguishable from a storefront one at the till.
    externalSource: data.externalSource ?? null,
    externalCode: data.externalCode ?? null,
    status: data.status,
    kitchenStatus: data.kitchenStatus,
    kitchenSentAt: data.kitchenSentAt?.toDate() ?? null,
    kitchenReadyAt: data.kitchenReadyAt?.toDate() ?? null,
    settledSaleId: data.settledSaleId ?? null,
    settledReceiptNumber: data.settledReceiptNumber ?? null,
    driverId: data.driverId,
    driver: data.driverId ? { id: data.driverId, name: data.driverName } : null,
    takenById: data.takenById,
    takenBy: { id: data.takenById, name: data.takenByName },
    preparingAt: data.preparingAt?.toDate() ?? null,
    readyAt: data.readyAt?.toDate() ?? null,
    dispatchedAt: data.dispatchedAt?.toDate() ?? null,
    deliveredAt: data.deliveredAt?.toDate() ?? null,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    items,
  };
}

// Forward-only status lifecycle. A transition is legal when it advances the
// order (rank increases), cancels an active order, or is a no-op (same status —
// e.g. re-assigning a driver on an already-DISPATCHED order). Terminal states
// (DELIVERED / CANCELLED) can't change. This still permits the legitimate
// forward jumps the app performs (assignDriver: any active → DISPATCHED).
const STATUS_RANK: Record<DeliveryOrderStatus, number> = {
  [DeliveryOrderStatus.PENDING]: 0,
  [DeliveryOrderStatus.CONFIRMED]: 1,
  [DeliveryOrderStatus.PREPARING]: 2,
  [DeliveryOrderStatus.READY]: 3,
  [DeliveryOrderStatus.DISPATCHED]: 4,
  [DeliveryOrderStatus.DELIVERED]: 5,
  [DeliveryOrderStatus.CANCELLED]: 99,
};

/**
 * A private pre-order whose delivery day hasn't arrived. These stay OFF the
 * instant-fulfillment surfaces (Delivery Orders list, driver assignment) until
 * their day — they're managed from the Private Orders page. UTC == Accra, so a
 * plain ISO date compare is the local calendar compare.
 */
export function isFuturePrivateOrder(
  data: Pick<DeliveryOrderDoc, 'isPrivateOrder' | 'deliveryDate'>,
  todayIso: string
): boolean {
  return data.isPrivateOrder === true && !!data.deliveryDate && data.deliveryDate > todayIso;
}

/**
 * An order the customer chose to pay online but hasn't paid for yet. It is not a
 * real order until the money lands, so it is excluded from EVERY staff-facing
 * read — lists, counts, money totals, the kitchen and the cashier's new-order
 * alarm. Staff never learn it existed; if the customer walks away it is
 * auto-cancelled by expireAwaitingPayment().
 *
 * Compares `!== true` on purpose: orders written before this field existed have
 * no `awaitingPayment` at all and must keep showing up.
 */
export function isAwaitingPayment(data: Pick<DeliveryOrderDoc, 'awaitingPayment'>): boolean {
  return data.awaitingPayment === true;
}

/** cancelReason stamped by expireAwaitingPayment() — the marker that says WE
 *  cancelled this for going quiet, so a late payment may safely revive it. */
export const PAYMENT_ABANDONED_REASON = 'Payment not completed';

/** cancelReason stamped by dismissOnline() — the cashier cleared an unpaid
 *  online order the customer walked away from. The marker is what lets
 *  reopenOnlineDismissed() safely revive THIS kind of cancel (an Undo) without
 *  ever reviving an order a human deliberately cancelled for real. */
export const POS_DISMISSED_REASON = 'Removed at POS — no longer needed';

/**
 * The patch that makes a pay-online order real, once its money has landed:
 * lifts the `awaitingPayment` veil so staff finally see it, and un-cancels it if
 * the sweep had already written it off.
 *
 * The revival is the important half. A webhook can arrive late, or a customer
 * can wander back and pay after the 30-minute cutoff. Leaving a *paid* order
 * cancelled would mean taking someone's money and showing staff nothing — which
 * is this very bug pointing the other way. We only revive orders WE cancelled
 * (matched on cancelReason), never one a human deliberately killed.
 */
function paymentReleasePatch(data: DeliveryOrderDoc): Record<string, unknown> {
  if (!isAwaitingPayment(data)) return {};
  const patch: Record<string, unknown> = { awaitingPayment: false };
  if (
    data.status === DeliveryOrderStatus.CANCELLED &&
    data.cancelReason === PAYMENT_ABANDONED_REASON
  ) {
    patch.status = DeliveryOrderStatus.PENDING;
    patch.cancelReason = null;
  }
  return patch;
}

/**
 * Everything that turns a hidden pay-online order into a real, staff-visible
 * order — lifting the `awaitingPayment` veil, reviving it if the sweep already
 * wrote it off, and putting it in front of the kitchen — but NOT recording any
 * payment.
 *
 * Two callers reach this state and they must not drift apart:
 *   - markPaidByNumber(), when Paystack confirms the money, and
 *   - abandonedCheckoutService.release(), when a shop rings the customer back
 *     and chooses to honour an abandoned order (money collected at the counter).
 * Keeping the reveal in one place is what stops a future change to kitchen
 * dispatch from applying to one path and silently not the other.
 *
 * Private pre-orders never join the kitchen queue here — the food is for a
 * future day, and update()'s status hook dispatches them at CONFIRMED/PREPARING.
 */
export async function buildRevealPatch(
  data: DeliveryOrderDoc
): Promise<Record<string, unknown>> {
  const reveal = paymentReleasePatch(data);
  if (data.isPrivateOrder) return reveal;
  // Respect the kitchen toggle: an order only joins the KDS queue when the
  // kitchen display is on; otherwise it is closed out from the cashier's Online
  // Orders tab (kitchenStatus = SERVED).
  const kitchenEnabled = await kitchenEnabledAt(data.branchId, data.takenById);
  return {
    ...reveal,
    kitchenStatus: kitchenEnabled ? 'NEW' : 'SERVED',
    kitchenSentAt: kitchenEnabled ? FieldValue.serverTimestamp() : null,
  };
}

function todayIsoDate(): string {
  return new Date().toISOString().slice(0, 10);
}

function assertValidDeliveryTransition(
  cur: DeliveryOrderStatus,
  next: DeliveryOrderStatus
) {
  if (cur === next) return;
  if (
    cur === DeliveryOrderStatus.DELIVERED ||
    cur === DeliveryOrderStatus.CANCELLED
  ) {
    throw new AppError(
      400,
      `Order is already ${cur.toLowerCase()} and cannot change status`
    );
  }
  if (next === DeliveryOrderStatus.CANCELLED) return; // cancel from any active state
  if (STATUS_RANK[next] <= STATUS_RANK[cur]) {
    throw new AppError(
      400,
      `Cannot move a ${cur.toLowerCase()} order to ${next.toLowerCase()}`
    );
  }
}

export const deliveryOrderService = {
  async list(params: DeliveryOrderListParams = {}) {
    const {
      status,
      customerId,
      driverId,
      isGiftOrder,
      startDate,
      endDate,
      deliveryDateStart,
      deliveryDateEnd,
      page = 1,
      limit = 50,
    } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = deliveryOrders();
    // Scope to the active branch when multi-branch is on (tenant-wide otherwise).
    const branchId = await branchService.resolveReportBranch();
    if (branchId) q = q.where('branchId', '==', branchId);
    if (status) q = q.where('status', '==', status);
    if (customerId) q = q.where('customerId', '==', customerId);
    if (driverId) q = q.where('driverId', '==', driverId);
    if (isGiftOrder !== undefined) q = q.where('isGiftOrder', '==', isGiftOrder);
    if (startDate) q = q.where('createdAt', '>=', Timestamp.fromDate(new Date(startDate)));
    if (endDate) q = q.where('createdAt', '<=', Timestamp.fromDate(new Date(endDate)));

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('createdAt', 'desc').offset(skip).limit(limit).get();
    // Future-dated private pre-orders are managed from the Private Orders page
    // and only join this list on their delivery day. Filtered in code (like
    // listOpenOnline) — the count above may over-report while pre-orders are
    // pending, which is acceptable for pagination.
    const today = todayIsoDate();
    // Delivery-day range filtered in code too: private orders keep an ISO string
    // (`deliveryDate`), gift orders a Timestamp (`giftDetail.deliveryDate`) — a
    // Firestore range across both would need an orderBy swap plus a family of
    // composite indexes per field type.
    const orderDeliveryDay = (d: DeliveryOrderDoc): string | null =>
      d.deliveryDate ??
      (d.giftDetail?.deliveryDate
        ? d.giftDetail.deliveryDate.toDate().toISOString().slice(0, 10)
        : null);
    const visible = docsSnap.docs.filter((doc) => {
      const data = doc.data() as DeliveryOrderDoc;
      if (isAwaitingPayment(data)) return false;
      if (isFuturePrivateOrder(data, today)) return false;
      if (deliveryDateStart || deliveryDateEnd) {
        const day = orderDeliveryDay(data);
        if (!day) return false;
        if (deliveryDateStart && day < deliveryDateStart) return false;
        if (deliveryDateEnd && day > deliveryDateEnd) return false;
      }
      return true;
    });
    const enriched = await Promise.all(
      visible.map(async (d) =>
        shapeOrder(d.id, d.data() as DeliveryOrderDoc, await loadItems(d.id))
      )
    );
    return {
      data: enriched,
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getById(id: string, opts?: { assertBranch?: boolean }) {
    const doc = await deliveryOrders().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Delivery order not found');
    const data = doc.data() as DeliveryOrderDoc;
    // Block cross-branch reads of a single record when multi-branch is on
    // (no-op when off). Only enforced for direct external reads — internal
    // post-mutation reads (create/update return this.getById) pass through so
    // public-storefront orders, which carry no branch membership, still work.
    if (opts?.assertBranch) await branchService.assertCanAccessBranch(data.branchId);
    const items = await loadItems(id);
    return shapeOrder(doc.id, data, items);
  },

  async getByOrderNumber(orderNumber: string) {
    const snap = await deliveryOrders()
      .where('orderNumber', '==', orderNumber)
      .limit(1)
      .get();
    if (snap.empty) throw new AppError(404, 'Delivery order not found');
    const doc = snap.docs[0];
    const items = await loadItems(doc.id);
    return shapeOrder(doc.id, doc.data() as DeliveryOrderDoc, items);
  },

  async create(input: CreateDeliveryOrderInput) {
    const customerDoc = await customers().doc(input.customerId).get();
    if (!customerDoc.exists) throw new AppError(404, 'Customer not found');
    const customer = customerDoc.data() as { name: string; phone: string };

    let deliveryFeeCents = 0;
    let deliveryZoneName: string | null = null;
    let minOrderCents = 0;
    if (input.deliveryZoneId) {
      const zoneDoc = await deliveryZones().doc(input.deliveryZoneId).get();
      if (!zoneDoc.exists) throw new AppError(400, 'Selected delivery zone not found');
      const zone = zoneDoc.data() as {
        name: string;
        deliveryFeeCents: number;
        minOrderAmountCents?: number;
        isActive?: boolean;
      };
      if (zone.isActive === false) {
        throw new AppError(400, 'Selected delivery zone is no longer available');
      }
      deliveryFeeCents = zone.deliveryFeeCents;
      deliveryZoneName = zone.name;
      minOrderCents = zone.minOrderAmountCents ?? 0;
    } else if (
      typeof input.deliveryFeeCentsOverride === 'number' &&
      Number.isInteger(input.deliveryFeeCentsOverride) &&
      input.deliveryFeeCentsOverride > 0
    ) {
      // Marketplace order with no zone of ours — charge the fee we published to
      // the marketplace, which is the number the customer was quoted. See the
      // field's comment on CreateDeliveryOrderInput.
      deliveryFeeCents = input.deliveryFeeCentsOverride;
    }

    const allModifierGroupIds = Array.from(
      new Set(input.items.flatMap((item) => (item.modifiers || []).map((m) => m.groupId)))
    );
    const allModifierIds = input.items
      .flatMap((item) => (item.modifiers || []).map((m) => m.modifierId))
      .filter(Boolean);
    const groupSnaps =
      allModifierGroupIds.length > 0
        ? await modifierGroups().firestore.getAll(
            ...allModifierGroupIds.map((id) => modifierGroups().doc(id))
          )
        : [];
    const modifierMap = new Map<
      string,
      { id: string; name: string; priceAdjustmentCents: number; groupName: string }
    >();
    for (const gs of groupSnaps) {
      if (!gs.exists) continue;
      const gdata = gs.data() as {
        name: string;
        modifiers: Array<{ id: string; name: string; priceAdjustmentCents: number; isActive: boolean }>;
      };
      for (const m of gdata.modifiers) {
        if (allModifierIds.includes(m.id) && m.isActive) {
          modifierMap.set(m.id, {
            id: m.id,
            name: m.name,
            priceAdjustmentCents: m.priceAdjustmentCents,
            groupName: gdata.name,
          });
        }
      }
    }

    let subtotalCents = 0;
    interface BuiltItem {
      productId: string;
      productName: string;
      productSku: string | null;
      productCategoryId: string | null;
      productCategoryName: string | null;
      productCategoryColor: string | null;
      quantity: number;
      unitPriceCents: number;
      totalCents: number;
      notes: string | null;
      modifiers: Array<{ groupName: string; modifierName: string; priceAdjustmentCents: number }> | null;
      modifierTotalCents: number;
    }
    const itemsData: BuiltItem[] = [];

    for (const item of input.items) {
      const productDoc = await products().doc(item.productId).get();
      if (!productDoc.exists) throw new AppError(404, `Product not found: ${item.productId}`);
      const product = productDoc.data() as {
        name: string;
        sku: string | null;
        isActive: boolean;
        sellingPriceCents: number;
        categoryId: string | null;
        categoryName: string | null;
        categoryColor: string | null;
      };
      if (!product.isActive) {
        throw new AppError(400, `Product is not active: ${product.name}`);
      }

      let modifierTotalCents = 0;
      let modifiersSnapshot: BuiltItem['modifiers'] = null;
      if (item.modifiers && item.modifiers.length > 0) {
        modifiersSnapshot = [];
        for (const sel of item.modifiers) {
          const mod = modifierMap.get(sel.modifierId);
          if (!mod) continue;
          modifierTotalCents += mod.priceAdjustmentCents;
          modifiersSnapshot.push({
            groupName: mod.groupName,
            modifierName: mod.name,
            priceAdjustmentCents: mod.priceAdjustmentCents,
          });
        }
      }

      const unitPriceCents = product.sellingPriceCents + modifierTotalCents;
      const totalCents = unitPriceCents * item.quantity;
      subtotalCents += totalCents;
      itemsData.push({
        productId: item.productId,
        productName: product.name,
        productSku: product.sku,
        productCategoryId: product.categoryId,
        productCategoryName: product.categoryName,
        productCategoryColor: product.categoryColor,
        quantity: item.quantity,
        unitPriceCents,
        totalCents,
        notes: item.notes ?? null,
        modifiers: modifiersSnapshot,
        modifierTotalCents,
      });
    }

    if (minOrderCents > 0 && subtotalCents < minOrderCents) {
      throw new AppError(
        400,
        `Minimum order for ${deliveryZoneName} is ${fromCents(minOrderCents).toFixed(2)} ` +
          `(your subtotal is ${fromCents(subtotalCents).toFixed(2)})`
      );
    }

    const settingsSnap = await settingsRef().get();
    const taxRate = settingsSnap.exists
      ? (settingsSnap.data() as { taxEnabled: boolean; taxRate: number }).taxEnabled
        ? (settingsSnap.data() as { taxRate: number }).taxRate
        : 0
      : 0;

    let couponDiscountCents = 0;
    let couponItemDiscountCents = 0;
    let couponDeliveryDiscountCents = 0;
    let couponValidation: Awaited<ReturnType<typeof couponService.validate>> | null = null;
    if (input.couponCode) {
      try {
        const productIds = input.items.map((i) => i.productId);
        const result = await couponService.validate({
          code: input.couponCode,
          channel: 'ONLINE',
          // Pass the customer so customer-targeted / per-customer coupons are
          // actually enforced on the storefront (not just phone/global).
          customerId: input.customerId,
          cartSubtotal: fromCents(subtotalCents),
          deliveryFee: fromCents(deliveryFeeCents),
          cartItemCount: input.items.reduce((s, i) => s + i.quantity, 0),
          cartProductIds: productIds,
          cartCategoryIds: [
            ...new Set(
              itemsData
                .map((li) => li.productCategoryId)
                .filter((id): id is string => !!id)
            ),
          ],
          cartItems: itemsData.map((li) => ({
            productId: li.productId,
            categoryId: li.productCategoryId,
            lineTotal: fromCents(li.totalCents),
            quantity: li.quantity,
          })),
        });
        if (result.valid) {
          couponDiscountCents = toCents(result.discountAmount ?? 0);
          couponItemDiscountCents = toCents(result.itemDiscount ?? 0);
          couponDeliveryDiscountCents = toCents(result.deliveryDiscount ?? 0);
          couponValidation = result;
        }
      } catch {
        // public storefront — silently skip invalid coupons
      }
    }

    const taxableCents = subtotalCents - couponItemDiscountCents;
    const taxCents = Math.round((taxableCents * taxRate) / 100);
    const totalCents = taxableCents + (deliveryFeeCents - couponDeliveryDiscountCents) + taxCents;

    const orderNumber = await generateOrderNumber();
    const takenByName = await userName(input.takenById);
    const ref = deliveryOrders().doc();

    // Mirror the POS rule: when the kitchen display is turned off for this
    // tenant, orders skip the KDS (kitchenStatus = SERVED) and are handled
    // entirely from the cashier's Online Orders tab instead of a kitchen queue.
    // A branch can also switch its own kitchen display off (kitchen-routing.ts).
    const kitchenEnabled = await kitchenEnabledAt(getBranchId(), input.takenById);

    // Waiting on Paystack: the order must not reach the kitchen — or any other
    // staff surface — until the money lands.
    const awaitingPayment = input.awaitingPayment === true;

    // Two different reasons the kitchen must not see an order at creation:
    //   - we're waiting on Paystack (it isn't a real order until it's paid for), or
    //   - it's a private pre-order — the food is for a future day, and the admin
    //     dispatches it by moving the order to CONFIRMED/PREPARING on that day.
    // Decided here, inside the transaction that writes the doc. Callers used to
    // undo `kitchenStatus: 'NEW'` with a follow-up update(), which left a window
    // where an unpaid order was live on the KDS — and stranded it there for good
    // if that second write failed.
    const deferKitchen = awaitingPayment || !!input.privateLinkId;

    await ref.firestore.runTransaction(async (t) => {
      t.set(ref, {
        orderNumber,
        customerId: input.customerId,
        customerName: customer.name,
        customerPhone: customer.phone,
        deliveryAddress: input.deliveryAddress,
        landmark: input.landmark ?? null,
        deliveryZoneId: input.deliveryZoneId ?? null,
        deliveryZoneName,
        channel: input.channel || OrderChannel.PHONE,
        subtotalCents,
        deliveryFeeCents,
        taxCents,
        totalCents,
        amountPaidCents: 0,
        couponId: couponValidation?.couponId ?? null,
        couponCode: couponValidation?.code ?? null,
        couponDiscountCents,
        paymentMethod: input.paymentMethod || PaymentMethod.CASH,
        paymentStatus: PaymentStatus.PENDING,
        awaitingPayment,
        customerNotes: input.customerNotes ?? null,
        internalNotes: input.internalNotes ?? null,
        cancelReason: null,
        isScheduled: input.isScheduled ?? false,
        scheduledFor: input.scheduledFor ? Timestamp.fromDate(new Date(input.scheduledFor)) : null,
        isGiftOrder: false,
        privateLinkId: input.privateLinkId ?? null,
        isPrivateOrder: !!input.privateLinkId,
        deliveryDate: input.deliveryDate ?? null,
        batchId: input.batchId ?? null,
        formResponses: input.formResponses ?? null,
        // Terms of Service + Refund Policy acceptance snapshot (null when the
        // tenant has terms disabled). `termsAcceptedAt` is the server time the
        // order — and thus the acceptance — was recorded.
        termsAccepted: input.termsAcceptance ? true : null,
        termsAcceptedAt: input.termsAcceptance ? FieldValue.serverTimestamp() : null,
        termsVersion: input.termsAcceptance ? input.termsAcceptance.version : null,
        // External-marketplace provenance (Asetena). `externalOrderId` is what
        // makes a retried push idempotent — see marketplaceOrderService.
        externalSource: input.external?.source ?? null,
        externalOrderId: input.external?.orderId ?? null,
        externalCode: input.external?.code ?? null,
        status: DeliveryOrderStatus.PENDING,
        kitchenStatus: deferKitchen ? null : kitchenEnabled ? 'NEW' : 'SERVED',
        kitchenSentAt: !deferKitchen && kitchenEnabled ? FieldValue.serverTimestamp() : null,
        kitchenReadyAt: null,
        settledSaleId: null,
        settledReceiptNumber: null,
        driverId: null,
        driverName: null,
        // Public-storefront orders run outside the authenticated branch chain,
        // so getBranchId() falls back to the default "Main" branch there.
        branchId: getBranchId(),
        takenById: input.takenById,
        takenByName,
        preparingAt: null,
        readyAt: null,
        dispatchedAt: null,
        deliveredAt: null,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });

      for (const item of itemsData) {
        const itemRef = ref.collection('items').doc();
        t.set(itemRef, {
          ...item,
          giftPackageId: null,
          giftPackageName: null,
          createdAt: FieldValue.serverTimestamp(),
        });
      }

      const histRef = statusHistory().doc();
      t.set(histRef, {
        orderId: ref.id,
        status: DeliveryOrderStatus.PENDING,
        notes: null,
        changedById: input.takenById,
        changedAt: FieldValue.serverTimestamp(),
      });
    });

    // Coupon redemption happens AFTER the order transaction commits, in its own
    // transaction (couponService.redeem opens one when passed no `tx`).
    //
    // It used to run inside the transaction above, which never actually worked:
    // redeem() reads the coupon doc, and Firestore requires every read in a
    // transaction to precede every write — so redeeming after the order/item/
    // history writes threw "transactions require all reads to be executed before
    // all writes" and failed the whole order. Any order carrying a valid coupon
    // 500'd. (pos.service.ts:902 still has the same bug on the POS sale path.)
    //
    // ...and only for orders that are real the moment they're created. A
    // pay-online order isn't real until Paystack confirms, so redeeming now would
    // let an abandoned checkout permanently consume the customer's coupon and a
    // slot of its usage cap — markPaidByNumber/markBatchPaid redeem it instead,
    // via redeemCouponForOrder().
    if (couponValidation?.couponId && !awaitingPayment) {
      await this.redeemCouponNow({
        orderId: ref.id,
        orderNumber,
        couponId: couponValidation.couponId,
        couponCode: input.couponCode,
        customerId: input.customerId,
        discountCents: couponDiscountCents,
        userId: input.takenById,
      });
    }

    // "We have your order." The first stage of the same journey a storefront
    // customer watches on the tracking page — guarded on `awaitingPayment` for
    // the same reason the kitchen is: an order nobody has paid for is not one
    // anybody should be told about yet.
    if (!awaitingPayment) {
      notifyOrderStage(
        {
          externalOrderId: input.external?.orderId ?? null,
          externalCode: input.external?.code ?? null,
        },
        DeliveryOrderStatus.PENDING,
      );
    }

    return this.getById(ref.id);
  },

  /**
   * Redeem a coupon against an order, outside any caller transaction.
   *
   * Never throws. A coupon that hit its usage cap between validation and here
   * must not fail an order the customer has already committed to (and, on the
   * payment path, already been charged for) — the discount was priced in either
   * way. We log and move on.
   */
  async redeemCouponNow(input: {
    orderId: string;
    orderNumber: string;
    couponId: string;
    couponCode?: string;
    customerId: string;
    discountCents: number;
    userId: string;
  }) {
    try {
      await couponService.redeem({
        couponId: input.couponId,
        deliveryOrderId: input.orderId,
        customerId: input.customerId,
        discountAmount: fromCents(input.discountCents),
      });
      this.debitCouponRedemption(
        input.orderId,
        input.orderNumber,
        input.couponCode,
        input.userId
      );
    } catch (err) {
      console.error(`Coupon redeem failed for order ${input.orderNumber}:`, err);
    }
  },

  /**
   * Bill the tenant's credit wallet for a coupon redemption. Fire-and-forget:
   * a billing hiccup must never fail the order or the payment that triggered it.
   */
  debitCouponRedemption(
    orderId: string,
    orderNumber: string,
    couponCode: string | undefined,
    userId: string
  ) {
    billingContextService
      .debitIfCredit(
        getTenantId(),
        'COUPON_REDEMPTION',
        `Coupon redeemed: ${couponCode} on ${orderNumber}`,
        orderId,
        userId
      )
      .catch((err) => console.error('Credit debit failed for delivery coupon redemption:', err));
  },

  /**
   * Redeem the coupon held on a pay-online order, now that the money has landed.
   * `create()` deliberately skipped this so an abandoned checkout couldn't burn
   * the coupon (see the comment there).
   *
   * The `awaitingPayment` guard is the other half of that contract and has to
   * stay: create() redeems iff NOT awaiting payment, so this must redeem iff it
   * WAS. Without it, marking a cash order paid would redeem a coupon that was
   * already burned at creation.
   */
  async redeemCouponForOrder(orderId: string, data: DeliveryOrderDoc) {
    if (!data.couponId || !isAwaitingPayment(data)) return;
    await this.redeemCouponNow({
      orderId,
      orderNumber: data.orderNumber,
      couponId: data.couponId,
      couponCode: data.couponCode ?? undefined,
      customerId: data.customerId,
      discountCents: data.couponDiscountCents ?? 0,
      userId: data.takenById,
    });
  },

  async update(id: string, input: UpdateDeliveryOrderInput, userId: string) {
    const ref = deliveryOrders().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Delivery order not found');
    const cur = doc.data() as DeliveryOrderDoc;

    if (input.status !== undefined && input.status !== cur.status) {
      assertValidDeliveryTransition(cur.status, input.status);
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.status !== undefined) {
      patch.status = input.status;
      if (input.status === DeliveryOrderStatus.PREPARING) {
        patch.preparingAt = patch.preparingAt ?? FieldValue.serverTimestamp();
      }
      if (input.status === DeliveryOrderStatus.READY) {
        patch.readyAt = FieldValue.serverTimestamp();
      }
      if (input.status === DeliveryOrderStatus.DISPATCHED) {
        patch.dispatchedAt = FieldValue.serverTimestamp();
      }
      if (input.status === DeliveryOrderStatus.DELIVERED) {
        patch.deliveredAt = FieldValue.serverTimestamp();
      }
      // Private pre-orders hold off the kitchen at creation (kitchenStatus null,
      // like the Paystack-defer path) so food ordered for a future day doesn't
      // hit the KDS days early. First advance to CONFIRMED/PREPARING dispatches
      // it, respecting the tenant's kitchen toggle (mirrors markPaidByNumber).
      if (
        cur.privateLinkId &&
        cur.kitchenStatus == null &&
        (input.status === DeliveryOrderStatus.CONFIRMED ||
          input.status === DeliveryOrderStatus.PREPARING)
      ) {
        const kitchenEnabled = await kitchenEnabledAt(cur.branchId, cur.takenById);
        patch.kitchenStatus = kitchenEnabled ? 'NEW' : 'SERVED';
        patch.kitchenSentAt = kitchenEnabled ? FieldValue.serverTimestamp() : null;
      }
    }
    if (input.driverId !== undefined) {
      patch.driverId = input.driverId;
      patch.driverName = await userName(input.driverId);
    }
    if (input.paymentStatus !== undefined) patch.paymentStatus = input.paymentStatus;
    if (input.amountPaid !== undefined) patch.amountPaidCents = toCents(input.amountPaid);
    if (input.customerNotes !== undefined) patch.customerNotes = input.customerNotes ?? null;
    if (input.internalNotes !== undefined) patch.internalNotes = input.internalNotes ?? null;
    if (input.cancelReason !== undefined) patch.cancelReason = input.cancelReason ?? null;

    await ref.update(patch);

    if (input.status && input.status !== cur.status) {
      await statusHistory().add({
        orderId: id,
        status: input.status,
        notes: input.cancelReason ?? null,
        changedById: userId,
        changedAt: FieldValue.serverTimestamp(),
      });
    }

    // On cancel, void coupon redemption + refund credits.
    if (input.status === DeliveryOrderStatus.CANCELLED) {
      try {
        await couponService.voidRedemption(undefined, id);
      } catch (err) {
        console.error('Failed to void coupon redemption on cancel:', err);
      }
      if (cur.couponId) {
        const tenantId = getTenantId();
        billingContextService
          .refundIfCredit(
            tenantId,
            'COUPON_REDEMPTION',
            `Refund coupon cancel: ${cur.orderNumber}`,
            id,
            userId
          )
          .catch((err) => console.error('Credit refund failed:', err));
      }
    }

    // A delivery closed outside the POS register never decremented stock. When
    // it first transitions to DELIVERED (and wasn't POS-settled), record the
    // movement now. Best-effort: the delivery physically happened, so a hiccup
    // here must not block the status update — `stockApplied` lets it retry.
    if (
      input.status === DeliveryOrderStatus.DELIVERED &&
      cur.status !== DeliveryOrderStatus.DELIVERED
    ) {
      try {
        await this.applyDeliveredStock(id, userId);
      } catch (err) {
        console.error('Failed to apply delivered stock decrement:', err);
      }
    }

    // Notify the customer when the order is dispatched / delivered. Gated by the
    // deliveryStatusSmsEnabled admin setting; fire-and-forget so a notification
    // never blocks (or fails) the status update.
    if (
      input.status &&
      input.status !== cur.status &&
      (input.status === DeliveryOrderStatus.DISPATCHED ||
        input.status === DeliveryOrderStatus.DELIVERED)
    ) {
      deliverySmsService
        .sendStatusUpdate(
          {
            id,
            orderNumber: cur.orderNumber,
            customerName: cur.customerName,
            customerPhone: cur.customerPhone,
            totalCents: cur.totalCents,
          },
          input.status,
          userId,
        )
        .catch((err) => console.error('Delivery status SMS failed:', err));
    }

    // Marketplace orders came from a partner who has a customer waiting on the
    // other end of a chat. This is one of SEVEN writers that move an online
    // order and they all report through `notifyOrderStage` — see the comment on
    // it for why that consolidation mattered.
    //
    // Note it reads the FLAT fields. `external` is the shape of create()'s
    // INPUT; what lands on the document is `externalOrderId` / `externalCode`
    // (see DeliveryOrderDoc). Reading `cur.external` compiled, type-checked and
    // was silently always undefined — so the push this block exists for never
    // fired once.
    if (input.status !== undefined && input.status !== cur.status) {
      notifyOrderStage(cur, input.status);
    }

    return this.getById(id);
  },

  /**
   * Decrement stock for a delivery that closed OUTSIDE the POS register. The
   * POS-settle path (settleOnlineOrder) already decrements + sets
   * `settledSaleId`, so those — plus gift orders and already-applied orders —
   * are skipped. Idempotent via the persisted `stockApplied` flag.
   *
   * Mirrors the sale decrement (SHARED → `products.quantity`; PER_BRANCH →
   * `product_stock/{branchId}__{productId}`) but against the ORDER's branch (like
   * the void path) and WITHOUT an availability check: the goods have already
   * left, so we record the movement — even into negative, which surfaces an
   * oversell to reconcile — rather than block a status update for a delivery
   * that physically happened.
   */
  async applyDeliveredStock(orderId: string, userId: string) {
    const orderRef = deliveryOrders().doc(orderId);
    const stockMode = await getStockMode();
    // Untracked products/tenants record no stock movement on delivery; the order
    // is still marked stockApplied so it isn't retried.
    const stockTrackingEnabled = await settingsService.isStockTrackingEnabled();
    // Captured from the tx so kitchen-batch consumption fires only when this call
    // actually applied stock (first DELIVERED transition, not settled/gift/retry).
    // A const holder (not a closure-mutated `let`) so TS narrowing stays sound.
    const applied: {
      items: Array<{ productId: string; quantity: number }> | null;
      orderNumber: string;
    } = { items: null, orderNumber: '' };
    await orderRef.firestore.runTransaction(async (t) => {
      applied.items = null; // reset — the tx can retry
      const orderSnap = await t.get(orderRef);
      if (!orderSnap.exists) return;
      const order = orderSnap.data() as DeliveryOrderDoc;
      if (order.settledSaleId || order.stockApplied || order.isGiftOrder) return;

      // Reads before writes (Firestore requirement).
      const itemsSnap = await t.get(orderRef.collection('items'));
      const items = itemsSnap.docs
        .map((d) => d.data() as OrderItemDoc)
        .filter((i) => i.productId); // skip gift / non-catalog lines
      if (items.length === 0) {
        t.update(orderRef, {
          stockApplied: true,
          stockAppliedAt: FieldValue.serverTimestamp(),
        });
        return;
      }

      const branchId = order.branchId ?? DEFAULT_BRANCH_ID;
      const stockRefs = items.map((i) =>
        stockMode === 'PER_BRANCH'
          ? productStockRef(i.productId, branchId)
          : products().doc(i.productId)
      );
      const stockSnaps = await Promise.all(stockRefs.map((r) => t.get(r)));
      // PER_BRANCH stock docs carry no `trackStock` flag — read the catalog docs to
      // resolve it; in SHARED the stock ref already IS the catalog doc.
      const catalogSnaps =
        stockMode === 'PER_BRANCH'
          ? await Promise.all(items.map((i) => t.get(products().doc(i.productId))))
          : stockSnaps;

      for (let i = 0; i < items.length; i++) {
        const item = items[i];
        const snap = stockSnaps[i];
        // Skip stock movement for untracked products/tenants.
        const cat = catalogSnaps[i]?.exists
          ? (catalogSnaps[i].data() as { trackStock?: boolean })
          : {};
        if (!productTracksStock(stockTrackingEnabled, cat)) continue;
        // SHARED keeps stock on the catalog doc; if the product was deleted there
        // is nothing to decrement. PER_BRANCH can still write its own stock doc.
        if (stockMode === 'SHARED' && !snap.exists) continue;
        const prevQty = snap.exists
          ? (snap.data() as { quantity?: number }).quantity ?? 0
          : 0;
        const newQty = prevQty - item.quantity;
        if (stockMode === 'PER_BRANCH') {
          t.set(
            stockRefs[i],
            {
              branchId,
              productId: item.productId,
              quantity: newQty,
              updatedAt: FieldValue.serverTimestamp(),
            },
            { merge: true }
          );
        } else {
          t.update(stockRefs[i], {
            quantity: newQty,
            updatedAt: FieldValue.serverTimestamp(),
          });
        }
        const adjRef = stockAdjustments().doc();
        t.set(adjRef, {
          type: StockAdjustmentType.SALE,
          branchId,
          quantity: -item.quantity,
          previousQty: prevQty,
          newQty,
          reason: null,
          reference: order.orderNumber,
          productId: item.productId,
          productName: item.productName,
          productSku: item.productSku ?? null,
          userId,
          createdAt: FieldValue.serverTimestamp(),
        });
      }

      t.update(orderRef, {
        stockApplied: true,
        stockAppliedAt: FieldValue.serverTimestamp(),
      });
      applied.items = items.map((i) => ({ productId: i.productId, quantity: i.quantity }));
      applied.orderNumber = order.orderNumber;
    });

    // Kitchen batch consumption (fire-and-forget). Shares the ORDER__{id} key
    // with the POS settle path, so whichever closure runs first wins and the
    // other is a no-op.
    if (applied.items) {
      ingredientConsumptionService.consumeSafe(
        { type: 'ORDER', id: orderId, reference: applied.orderNumber },
        applied.items,
        userId
      );
    }
  },

  async assignDriver(orderId: string, driverId: string, userId: string) {
    return this.update(
      orderId,
      { status: DeliveryOrderStatus.DISPATCHED, driverId },
      userId
    );
  },

  async cancel(id: string, reason: string, userId: string) {
    return this.update(
      id,
      { status: DeliveryOrderStatus.CANCELLED, cancelReason: reason },
      userId
    );
  },

  // ─── Aliases / extras the routes call ───────────────────────────────
  // These are thin wrappers around the core methods so the route handlers
  // continue to compile and behave reasonably.

  /** Update an order's status, recording the actor (+ optional note / cancel reason). */
  async updateStatus(
    id: string,
    status: DeliveryOrderStatus,
    userId: string,
    notes?: string,
    cancelReason?: string
  ) {
    return this.update(
      id,
      { status, cancelReason: cancelReason ?? notes },
      userId
    );
  },

  /** All non-terminal orders awaiting driver assignment. */
  async getActiveOrders() {
    let q: FirebaseFirestore.Query = deliveryOrders();
    // Scope to the active branch when multi-branch is on (tenant-wide otherwise).
    const branchId = await branchService.resolveReportBranch();
    if (branchId) q = q.where('branchId', '==', branchId);
    const snap = await q
      .where('status', 'in', [
        DeliveryOrderStatus.PENDING,
        DeliveryOrderStatus.CONFIRMED,
        DeliveryOrderStatus.PREPARING,
        DeliveryOrderStatus.READY,
        DeliveryOrderStatus.DISPATCHED,
      ])
      .orderBy('createdAt', 'desc')
      .get();
    // Pre-orders join the driver-assignment pool on their delivery day.
    const today = todayIsoDate();
    const visible = snap.docs.filter((d) => {
      const data = d.data() as DeliveryOrderDoc;
      return !isAwaitingPayment(data) && !isFuturePrivateOrder(data, today);
    });
    return Promise.all(
      visible.map(async (d) =>
        shapeOrder(d.id, d.data() as DeliveryOrderDoc, await loadItems(d.id))
      )
    );
  },

  /** Driver's currently-assigned, in-flight orders. */
  async getDriverActiveOrders(driverId: string) {
    // Equality-only query with in-code filtering (like listOpenOnline) — avoids
    // the {driverId, status, createdAt} composite index the previous status-in
    // query required, and lets a driver see assigned work before dispatch.
    const ACTIVE = new Set<DeliveryOrderStatus>([
      DeliveryOrderStatus.PENDING,
      DeliveryOrderStatus.CONFIRMED,
      DeliveryOrderStatus.PREPARING,
      DeliveryOrderStatus.READY,
      DeliveryOrderStatus.DISPATCHED,
    ]);
    const snap = await deliveryOrders().where('driverId', '==', driverId).get();
    const today = todayIsoDate();
    const visible = snap.docs
      .filter((d) => {
        const data = d.data() as DeliveryOrderDoc;
        return (
          ACTIVE.has(data.status) &&
          !isAwaitingPayment(data) &&
          !isFuturePrivateOrder(data, today)
        );
      })
      .sort(
        (a, b) =>
          ((b.data() as DeliveryOrderDoc).createdAt?.toMillis() ?? 0) -
          ((a.data() as DeliveryOrderDoc).createdAt?.toMillis() ?? 0)
      );
    return Promise.all(
      visible.map(async (d) =>
        shapeOrder(d.id, d.data() as DeliveryOrderDoc, await loadItems(d.id))
      )
    );
  },

  /** Mark an order delivered + record cash collection. */
  async markDelivered(id: string, userId: string, amountPaid?: number) {
    return this.update(
      id,
      {
        status: DeliveryOrderStatus.DELIVERED,
        ...(amountPaid !== undefined ? { amountPaid, paymentStatus: 'COMPLETED' as PaymentStatus } : {}),
      },
      userId
    );
  },

  /** Record a payment against an existing order. */
  async recordPayment(
    id: string,
    amount: number,
    _paymentMethod: PaymentMethod,
    userId: string
  ) {
    return this.update(
      id,
      { amountPaid: amount, paymentStatus: 'COMPLETED' as PaymentStatus },
      userId
    );
  },

  /**
   * Open online orders for the cashier's POS "Online Orders" tab: placed
   * through the public storefront (channel ONLINE), still active (not
   * cancelled/delivered) and not yet settled at the register. Newest first.
   * Filtered/sorted in code to avoid needing a composite index.
   */
  async listOpenOnline() {
    // Scope to the active branch when multi-branch is on (tenant-wide otherwise).
    // Filtered in code (like status/settled below) to avoid a composite index.
    const branchScope = await branchService.resolveReportBranch();
    const snap = await deliveryOrders()
      .where('channel', '==', OrderChannel.ONLINE)
      .get();
    const open = snap.docs
      .filter((d) => {
        const data = d.data() as DeliveryOrderDoc;
        return (
          (!branchScope || data.branchId === branchScope) &&
          // Private pre-orders never surface at the register — their payment
          // and fulfillment are managed from the Private Orders page.
          data.isPrivateOrder !== true &&
          // Not paid for yet (customer is mid-Paystack, or walked away). This
          // list is polled every 12s to ring the cashier's new-order alarm, so
          // excluding it here is what keeps staff from ever being alerted to an
          // order nobody has paid for.
          !isAwaitingPayment(data) &&
          data.status !== DeliveryOrderStatus.CANCELLED &&
          data.status !== DeliveryOrderStatus.DELIVERED &&
          !data.settledSaleId
        );
      })
      .sort(
        (a, b) =>
          ((b.data() as DeliveryOrderDoc).createdAt?.toMillis?.() ?? 0) -
          ((a.data() as DeliveryOrderDoc).createdAt?.toMillis?.() ?? 0)
      );
    return Promise.all(
      open.map(async (d) =>
        shapeOrder(d.id, d.data() as DeliveryOrderDoc, await loadItems(d.id))
      )
    );
  },

  /**
   * The shop has seen the order and is taking it on: PENDING → CONFIRMED.
   *
   * Called when the cashier taps "Accept & open in register". Until now that was
   * a purely client-side act — the order went into the cart and the delivery
   * pipeline stayed on PENDING until the settle jumped it straight to DELIVERED
   * — so CONFIRMED was a status the storefront tracking page drew a step for and
   * nothing ever set. A customer watching that page (or waiting on WhatsApp)
   * could not tell "nobody has looked at this yet" from "it is being made".
   *
   * Deliberately narrow:
   *   - only ever PENDING → CONFIRMED, so re-opening an order the kitchen has
   *     already moved to PREPARING cannot drag it backwards (update() would
   *     refuse anyway; returning early keeps it out of the audit trail too);
   *   - `kitchenStatus` is NOT touched. Accepting at the register is the counter
   *     acknowledging the order, not the kitchen starting it.
   *
   * Idempotent: accepting twice is a no-op, because the cashier re-focusing a
   * tab must not write a second history row or push a second notification.
   */
  async acceptOnline(id: string, userId: string) {
    const doc = await deliveryOrders().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Online order not found');
    const cur = doc.data() as DeliveryOrderDoc;
    if (cur.status !== DeliveryOrderStatus.PENDING) return this.getById(id);
    return this.update(id, { status: DeliveryOrderStatus.CONFIRMED }, userId);
  },

  /**
   * Close an already-paid online order from the cashier's Online Orders tab
   * WITHOUT creating a sale (its revenue was already captured online, e.g.
   * Paystack — counting a POS sale too would double it). Marks it
   * delivered/collected and clears it from the KDS.
   *
   * "Clears it from the KDS" is the reason this asks the same question the
   * register's settle does (assertKitchenFinished): a prepaid order still has to
   * be COOKED, and marking it collected while the kitchen ticket is NEW closes an
   * order the kitchen never made.
   */
  async completeOnline(
    id: string,
    userId: string,
    opts?: { closeUnfinishedKitchen?: boolean }
  ) {
    const ref = deliveryOrders().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Online order not found');
    const cur = doc.data() as DeliveryOrderDoc;
    if (cur.status === DeliveryOrderStatus.CANCELLED) {
      throw new AppError(409, 'Order was cancelled');
    }
    if (cur.settledSaleId) {
      throw new AppError(409, 'Order already settled at POS');
    }
    assertKitchenFinished(
      await featureFlagService.isEnabled('kitchen_orders', { userId: cur.takenById }),
      cur.kitchenStatus,
      opts?.closeUnfinishedKitchen
    );
    await ref.update({
      status: DeliveryOrderStatus.DELIVERED,
      deliveredAt: cur.deliveredAt ?? FieldValue.serverTimestamp(),
      kitchenStatus: 'SERVED',
      updatedAt: FieldValue.serverTimestamp(),
    });
    await statusHistory().add({
      orderId: id,
      status: DeliveryOrderStatus.DELIVERED,
      notes: 'Collected & closed at POS',
      changedById: userId,
      changedAt: FieldValue.serverTimestamp(),
    });
    // Closed without a POS sale, so decrement stock here (idempotent + skips
    // anything already settled at the register).
    try {
      await this.applyDeliveredStock(id, userId);
    } catch (err) {
      console.error('Failed to apply delivered stock decrement:', err);
    }
    // Prepaid and collected: the money moved online, so there is no POS receipt
    // number to quote — but the customer still gets told what they paid, from
    // the order's own figures. (This close writes the document directly rather
    // than through update(), which is exactly why it has to report for itself.)
    notifyOrderStage(cur, DeliveryOrderStatus.DELIVERED, {
      receipt: await this.buildOrderReceipt(id, cur),
    });
    return this.getById(id);
  },

  /**
   * The order's own money, shaped for the partner's chat receipt.
   *
   * Used for a close that produced no sale (`completeOnline`); the register's
   * settle builds its receipt from the sale it just wrote, which is the more
   * accurate record when the cashier edited the order at the counter.
   *
   * Never throws: a receipt is a courtesy on a path that has already taken the
   * money and handed over the food.
   */
  async buildOrderReceipt(
    id: string,
    order: DeliveryOrderDoc,
  ): Promise<OrderReceipt | null> {
    try {
      const items = await loadItems(id);
      return {
        receiptNumber: null,
        currency: 'GHS',
        // GHS cents ARE pesewas — read the stored *Cents integers straight out.
        lines: items.map((i) => ({
          name: i.productName,
          quantity: i.quantity,
          totalPesewas: toCents(i.total),
        })),
        subtotalPesewas: order.subtotalCents ?? 0,
        discountPesewas: order.couponDiscountCents ?? 0,
        taxPesewas: order.taxCents ?? 0,
        deliveryFeePesewas: order.deliveryFeeCents ?? 0,
        totalPesewas: order.totalCents ?? 0,
        paymentMethod: String(order.paymentMethod ?? ''),
        amountPaidPesewas: order.amountPaidCents ?? order.totalCents ?? 0,
        changePesewas: 0,
      };
    } catch (err) {
      console.error(`Receipt for order ${id} could not be built:`, err);
      return null;
    }
  },

  /**
   * Remove an UNPAID online order from the cashier's Online Orders tab — the
   * customer placed it (pay on collection / delivery) and walked away, so it
   * would otherwise sit on the list forever. This is a "soft delete": the order
   * is CANCELLED (not destroyed), which is exactly what drops it from the POS
   * list, the KDS and the active/driver pools while keeping a full record in the
   * Delivery Orders history. Reversible via reopenOnlineDismissed() (the Undo).
   *
   * `pos.access`-gated so a cashier can clear these without the delivery.*
   * permissions — the same reason settle/complete live under /pos.
   *
   * Refuses PAID orders on purpose: money that already changed hands has to go
   * through the proper cancel-and-refund flow (Delivery Orders / admin), never a
   * casual POS dismiss. The tenant's complaint is specifically about unpaid
   * orders, so this covers it without ever silently dropping a paid order.
   */
  async dismissOnline(id: string, userId: string) {
    const ref = deliveryOrders().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Online order not found');
    const cur = doc.data() as DeliveryOrderDoc;
    if (cur.settledSaleId) {
      throw new AppError(409, 'Order already settled at POS');
    }
    if (cur.status === DeliveryOrderStatus.CANCELLED) {
      throw new AppError(409, 'Order is already removed');
    }
    if (cur.status === DeliveryOrderStatus.DELIVERED) {
      throw new AppError(409, 'Order was already completed');
    }
    // Money already changed hands → this is not the right tool. Block prepaid
    // (COMPLETED) and any partial collection; those need a refund, not a dismiss.
    if (cur.paymentStatus === PaymentStatus.COMPLETED || cur.amountPaidCents > 0) {
      throw new AppError(
        409,
        'This order is already paid. Cancel and refund it from Delivery Orders instead.'
      );
    }
    // Reuse the shared cancel path so coupon void + credit refund + status
    // history all happen exactly as they do for any other cancellation. No stock
    // to restore: an unpaid, unsettled order never decremented any.
    return this.cancel(id, POS_DISMISSED_REASON, userId);
  },

  /**
   * Undo dismissOnline() — bring a just-removed unpaid online order back onto the
   * cashier's list. Deliberately narrow: it only revives an order that WE marked
   * CANCELLED via the POS dismiss (matched on cancelReason) and that hasn't been
   * settled since, so it can never resurrect an order a human cancelled for real
   * or one already turned into a sale. Mirrors the "only revive what we cancelled"
   * rule in paymentReleasePatch().
   *
   * Note: the dismiss voided any coupon redemption (via the cancel path); this
   * restore does not re-apply it. A coupon-bearing order removed in error is
   * better re-keyed than silently re-redeemed against usage limits — an
   * acceptable edge for an immediate "oops" Undo.
   */
  async reopenOnlineDismissed(id: string, userId: string) {
    const ref = deliveryOrders().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Online order not found');
    const cur = doc.data() as DeliveryOrderDoc;
    if (cur.settledSaleId) {
      throw new AppError(409, 'Order already settled at POS');
    }
    if (
      cur.status !== DeliveryOrderStatus.CANCELLED ||
      cur.cancelReason !== POS_DISMISSED_REASON
    ) {
      throw new AppError(409, 'This order can no longer be restored');
    }
    await ref.update({
      status: DeliveryOrderStatus.PENDING,
      cancelReason: null,
      updatedAt: FieldValue.serverTimestamp(),
    });
    await statusHistory().add({
      orderId: id,
      status: DeliveryOrderStatus.PENDING,
      notes: 'Restored at POS',
      changedById: userId,
      changedAt: FieldValue.serverTimestamp(),
    });
    return this.getById(id);
  },

  /**
   * Cancel pay-online orders whose customer never paid — they closed the Paystack
   * tab, or the payment failed and they walked away. Without this they'd sit
   * hidden forever, holding an order number and a coupon.
   *
   * Run from the scheduled sweep (`POST /api/internal/orders/expire-awaiting-payment`).
   * Idempotent, and safe to run often: a late payment can still revive a swept
   * order (see paymentReleasePatch), so the cutoff is a tidy-up, not a deadline
   * that can cost a paying customer their food.
   *
   * `awaitingPayment` is a single-field equality query (auto-indexed) and the age
   * cutoff is applied in code — deliberately, so this needs no composite index.
   */
  async expireAwaitingPayment(olderThanMinutes = 30) {
    const snap = await deliveryOrders().where('awaitingPayment', '==', true).get();
    const cutoffMs = Date.now() - olderThanMinutes * 60_000;
    let expired = 0;
    for (const doc of snap.docs) {
      const data = doc.data() as DeliveryOrderDoc;
      if (data.status === DeliveryOrderStatus.CANCELLED) continue;
      // A doc whose createdAt hasn't resolved yet is brand new — leave it be.
      const createdMs = data.createdAt?.toMillis?.();
      if (!createdMs || createdMs > cutoffMs) continue;
      await doc.ref.update({
        status: DeliveryOrderStatus.CANCELLED,
        cancelReason: PAYMENT_ABANDONED_REASON,
        updatedAt: FieldValue.serverTimestamp(),
      });
      await statusHistory().add({
        orderId: doc.id,
        status: DeliveryOrderStatus.CANCELLED,
        notes: PAYMENT_ABANDONED_REASON,
        changedById: 'SYSTEM',
        changedAt: FieldValue.serverTimestamp(),
      });
      expired++;
    }
    return { scanned: snap.size, expired };
  },

  /**
   * expireAwaitingPayment() across every active tenant. The scheduled sweep hits
   * an internal route that sits OUTSIDE the tenant middleware, so it has no
   * tenant context of its own and has to enter one per tenant — same shape as
   * payoutService.sweepAllDueTenants(). One tenant's failure never stops the rest.
   */
  async expireAwaitingPaymentAllTenants(olderThanMinutes = 30) {
    const snap = await appDb().collection('tenants').get();
    let expired = 0;
    let failed = 0;
    for (const doc of snap.docs) {
      const status = (doc.data() as { status?: string }).status;
      if (status === 'SUSPENDED' || status === 'ARCHIVED') continue;
      try {
        const r = await tenantStorage.run({ tenantId: doc.id, tenantSlug: '' }, () =>
          this.expireAwaitingPayment(olderThanMinutes)
        );
        expired += r.expired;
      } catch (err) {
        failed++;
        console.error('[orders] expire sweep failed for tenant', doc.id, err);
      }
    }
    return { tenants: snap.size, expired, failed };
  },

  /**
   * Patch the refund lifecycle on a private pre-order (customer cancel flow).
   * `refundStatus: 'REFUNDED'` also flips paymentStatus so money-state reads
   * stay consistent with the POS vocabulary.
   */
  async setRefundState(
    id: string,
    state: {
      refundStatus: PrivateRefundStatus;
      refundCents?: number;
      refundReference?: string | null;
      refundFailReason?: string | null;
    }
  ) {
    const patch: Record<string, unknown> = {
      refundStatus: state.refundStatus,
      updatedAt: FieldValue.serverTimestamp(),
    };
    if (state.refundCents !== undefined) patch.refundCents = state.refundCents;
    if (state.refundReference !== undefined) patch.refundReference = state.refundReference;
    if (state.refundFailReason !== undefined) patch.refundFailReason = state.refundFailReason;
    if (state.refundStatus === 'REFUNDED') {
      patch.paymentStatus = PaymentStatus.REFUNDED;
      patch.refundedAt = FieldValue.serverTimestamp();
    }
    await deliveryOrders().doc(id).update(patch);
    return this.getById(id);
  },

  /**
   * Record that a cancelled order was resolved with STORE CREDIT (issued to the
   * customer's ledger) instead of — or alongside — a cash refund. Stamps the
   * amount + ledger entry id on the order so the admin order views can show
   * "store credit issued". Money movement lives in storeCreditService.
   */
  async setStoreCreditState(
    id: string,
    state: { storeCreditCents: number; storeCreditEntryId: string }
  ) {
    await deliveryOrders().doc(id).update({
      storeCreditCents: state.storeCreditCents,
      storeCreditEntryId: state.storeCreditEntryId,
      storeCreditIssuedAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    return this.getById(id);
  },

  /**
   * Private pre-orders whose delivery day falls in [from, to] ('YYYY-MM-DD',
   * inclusive) — the admin "orders by day" calendar. Optionally scoped to one
   * link. Needs the (isPrivateOrder, deliveryDate) / (privateLinkId,
   * deliveryDate) composite indexes in firestore.indexes.json.
   *
   * Excludes pay-online pre-orders that were never paid for, so they neither
   * show on the calendar nor inflate its day totals (or the pre-order revenue
   * report, which reads through this). Filtered in code — a third `where` would
   * cost another composite index.
   */
  async listPrivateOrders(params: { from: string; to: string; linkId?: string }) {
    let q: FirebaseFirestore.Query = deliveryOrders();
    if (params.linkId) q = q.where('privateLinkId', '==', params.linkId);
    else q = q.where('isPrivateOrder', '==', true);
    q = q
      .where('deliveryDate', '>=', params.from)
      .where('deliveryDate', '<=', params.to)
      .orderBy('deliveryDate', 'asc');
    const snap = await q.get();
    const visible = snap.docs.filter((d) => !isAwaitingPayment(d.data() as DeliveryOrderDoc));
    return Promise.all(
      visible.map(async (d) =>
        shapeOrder(d.id, d.data() as DeliveryOrderDoc, await loadItems(d.id))
      )
    );
  },

  /**
   * Compact list of ONE customer's pre-orders on ONE private link — powers the
   * "your other orders" section on the tracking page. The caller must have
   * already proven ownership by presenting a valid tracking code for one of
   * this customer's orders. Equality-only query (no composite index needed);
   * sorted by delivery day, newest first, in code.
   */
  async listPrivateOrdersForCustomer(customerId: string, privateLinkId: string) {
    const snap = await deliveryOrders()
      .where('privateLinkId', '==', privateLinkId)
      .where('customerId', '==', customerId)
      .get();
    return snap.docs
      .map((d) => {
        const data = d.data() as DeliveryOrderDoc;
        return {
          orderNumber: data.orderNumber,
          deliveryDate: data.deliveryDate ?? null,
          status: data.status,
          paymentStatus: data.paymentStatus,
          total: fromCents(data.totalCents),
        };
      })
      .sort((a, b) => (b.deliveryDate ?? '').localeCompare(a.deliveryDate ?? ''));
  },

  /**
   * All per-day orders created together in one multi-day checkout. Single-field
   * equality query (no composite index); shaped with items, sorted by delivery
   * day ascending.
   */
  async listByBatchId(batchId: string) {
    if (!batchId) return [];
    const snap = await deliveryOrders().where('batchId', '==', batchId).get();
    const shaped = await Promise.all(
      snap.docs.map(async (d) =>
        shapeOrder(d.id, d.data() as DeliveryOrderDoc, await loadItems(d.id))
      )
    );
    return shaped.sort((a, b) =>
      ((a as any).deliveryDate ?? '').localeCompare((b as any).deliveryDate ?? '')
    );
  },

  /**
   * Mark every order of a multi-day batch paid (Paystack verify / webhook).
   * Each order's amountPaidCents is set to ITS OWN totalCents — NOT the batch
   * grand total — so per-day cancellations can issue partial refunds of exactly
   * that day's money against the shared payment reference. Idempotent per order
   * (already-COMPLETED docs are untouched); `anyTransitioned` mirrors
   * `wasAlreadyPaid` as the verify-vs-webhook double-notification guard.
   * Private pre-orders stay OFF the kitchen after payment (dispatched at
   * CONFIRMED/PREPARING by the status hook in update()).
   */
  async markBatchPaid(batchId: string) {
    const snap = await deliveryOrders().where('batchId', '==', batchId).get();
    if (snap.empty) throw new AppError(404, 'Order batch not found');

    const transitionedIds: string[] = [];
    for (const doc of snap.docs) {
      const data = doc.data() as DeliveryOrderDoc;
      if (data.paymentStatus === ('COMPLETED' as PaymentStatus)) continue;
      await doc.ref.update({
        paymentStatus: 'COMPLETED' as PaymentStatus,
        paymentMethod: PaymentMethod.MOBILE_MONEY,
        amountPaidCents: data.totalCents,
        // Reveal the order to staff now that it's paid for (and revive it if the
        // sweep beat the customer to it). This path writes each doc directly and
        // never routes through markPaidByNumber, so it needs its own release.
        ...paymentReleasePatch(data),
        updatedAt: FieldValue.serverTimestamp(),
      });
      // Coupons on pay-online orders are held until payment (see create()).
      await this.redeemCouponForOrder(doc.id, data);
      transitionedIds.push(doc.id);
    }

    const orders = await this.listByBatchId(batchId);
    return { orders, transitionedIds, anyTransitioned: transitionedIds.length > 0 };
  },

  /**
   * Persist the Paystack transaction reference on an order (set at
   * /payments/initialize). Lets the webhook / a verify retry reconcile the order
   * and de-duplicate on the reference.
   */
  async setPaymentReference(id: string, reference: string) {
    await deliveryOrders().doc(id).update({
      paymentReference: reference,
      updatedAt: FieldValue.serverTimestamp(),
    });
  },

  /**
   * Record the online processing fee added to a customer's charge at
   * /payments/initialize (fee is platform revenue, on top of the goods total).
   * `mode` records which Paystack account collected it.
   */
  async setProcessingFee(
    id: string,
    processingFeeCents: number,
    mode: 'CENTRAL' | 'OWN',
  ) {
    await deliveryOrders().doc(id).update({
      processingFeeCents,
      processingFeeMode: mode,
      updatedAt: FieldValue.serverTimestamp(),
    });
  },

  /**
   * Atomically mark an order paid by orderNumber (used by Paystack
   * verify webhook where we don't have the doc id) and re-enable kitchen
   * dispatch. Returns the refreshed order with items.
   */
  async markPaidByNumber(
    orderNumber: string,
    payment: { amountPaid: number; paymentMethod: PaymentMethod },
  ) {
    const snap = await deliveryOrders()
      .where('orderNumber', '==', orderNumber)
      .limit(1)
      .get();
    if (snap.empty) throw new AppError(404, 'Delivery order not found');
    const doc = snap.docs[0];
    const data = doc.data() as DeliveryOrderDoc;
    // Idempotent: a Paystack payment can be confirmed by BOTH the client `verify`
    // call and the webhook. If it is already settled, don't re-write the doc or
    // re-notify — return the existing order and flag it so the caller skips SMS.
    if (data.paymentStatus === ('COMPLETED' as PaymentStatus)) {
      const items = await loadItems(doc.id);
      return { order: shapeOrder(doc.id, data, items), wasAlreadyPaid: true };
    }
    await doc.ref.update({
      paymentStatus: 'COMPLETED' as PaymentStatus,
      paymentMethod: payment.paymentMethod,
      amountPaidCents: toCents(payment.amountPaid),
      // Reveal the order to staff now that it's paid for: lift the veil, revive
      // it if the sweep already wrote it off, and hand it to the kitchen. Shared
      // with the abandoned-checkout release path so the two can't drift.
      ...(await buildRevealPatch(data)),
      updatedAt: FieldValue.serverTimestamp(),
    });
    // Coupons on pay-online orders are held until payment (see create()).
    await this.redeemCouponForOrder(doc.id, data);
    const items = await loadItems(doc.id);
    const fresh = await doc.ref.get();
    return {
      order: shapeOrder(doc.id, fresh.data() as DeliveryOrderDoc, items),
      wasAlreadyPaid: false,
    };
  },

  /**
   * Create a gift order — distinct from regular orders because items are
   * keyed by giftPackageId rather than productId, and the order has a
   * `giftDetail` sub-doc with sender/receiver info. Used by the public
   * storefront.
   */
  async createGiftOrder(input: {
    customerId: string;
    customerName: string;
    customerPhone: string;
    deliveryAddress: string;
    paymentMethod: PaymentMethod;
    couponCode?: string;
    items: Array<{
      giftPackageId: string;
      productName: string;
      quantity: number;
      unitPrice: number;
      total: number;
    }>;
    giftDetail: {
      senderName: string;
      senderPhone: string;
      receiverName: string;
      receiverPhone: string;
      cardMessage?: string;
      occasion?: string;
      deliveryDate?: string;
    };
    statusHistoryNote?: string;
  }) {
    const subtotalCents = input.items.reduce((sum, i) => sum + toCents(i.total), 0);

    let couponDiscountCents = 0;
    let couponValidation: Awaited<ReturnType<typeof couponService.validate>> | null = null;
    if (input.couponCode) {
      try {
        const result = await couponService.validate({
          code: input.couponCode,
          channel: 'ONLINE',
          cartSubtotal: fromCents(subtotalCents),
          cartItemCount: input.items.reduce((s, i) => s + i.quantity, 0),
        });
        if (result.valid) {
          couponDiscountCents = toCents(result.discountAmount ?? 0);
          couponValidation = result;
        }
      } catch {
        // public storefront — silently skip invalid coupons
      }
    }

    const totalCents = Math.max(0, subtotalCents - couponDiscountCents);
    const orderNumber = await generateOrderNumber();
    const ref = deliveryOrders().doc();

    // Anything but cash means the customer is off paying with Paystack: hide the
    // gift order from staff until the money lands. (Gift orders never routed
    // through create(), so they get the flag here rather than from an input.)
    const awaitingPayment = input.paymentMethod !== PaymentMethod.CASH;

    await ref.firestore.runTransaction(async (t) => {
      t.set(ref, {
        orderNumber,
        customerId: input.customerId,
        customerName: input.customerName,
        customerPhone: input.customerPhone,
        deliveryAddress: input.deliveryAddress,
        landmark: null,
        deliveryZoneId: null,
        deliveryZoneName: null,
        channel: OrderChannel.ONLINE,
        subtotalCents,
        deliveryFeeCents: 0,
        taxCents: 0,
        totalCents,
        amountPaidCents: 0,
        couponId: couponValidation?.couponId ?? null,
        couponCode: couponValidation?.code ?? null,
        couponDiscountCents,
        paymentMethod: input.paymentMethod,
        paymentStatus: PaymentStatus.PENDING,
        awaitingPayment,
        customerNotes: null,
        internalNotes: null,
        cancelReason: null,
        isScheduled: false,
        scheduledFor: null,
        isGiftOrder: true,
        giftDetail: {
          senderName: input.giftDetail.senderName,
          senderPhone: input.giftDetail.senderPhone,
          receiverName: input.giftDetail.receiverName,
          receiverPhone: input.giftDetail.receiverPhone,
          cardMessage: input.giftDetail.cardMessage ?? null,
          occasion: input.giftDetail.occasion ?? null,
          deliveryDate: input.giftDetail.deliveryDate
            ? Timestamp.fromDate(new Date(input.giftDetail.deliveryDate))
            : null,
        },
        status: DeliveryOrderStatus.PENDING,
        kitchenStatus: awaitingPayment ? null : 'NEW',
        kitchenSentAt: awaitingPayment ? null : FieldValue.serverTimestamp(),
        kitchenReadyAt: null,
        driverId: null,
        driverName: null,
        takenById: 'PUBLIC',
        takenByName: 'Online customer',
        preparingAt: null,
        readyAt: null,
        dispatchedAt: null,
        deliveredAt: null,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });

      for (const item of input.items) {
        const itemRef = ref.collection('items').doc();
        t.set(itemRef, {
          productId: null,
          productName: item.productName,
          productSku: null,
          productCategoryId: null,
          productCategoryName: null,
          productCategoryColor: null,
          quantity: item.quantity,
          unitPriceCents: toCents(item.unitPrice),
          totalCents: toCents(item.total),
          notes: null,
          modifiers: null,
          modifierTotalCents: 0,
          giftPackageId: item.giftPackageId,
          giftPackageName: item.productName,
          createdAt: FieldValue.serverTimestamp(),
        });
      }

      const histRef = statusHistory().doc();
      t.set(histRef, {
        orderId: ref.id,
        status: DeliveryOrderStatus.PENDING,
        notes: input.statusHistoryNote ?? 'Gift order placed online',
        changedById: 'PUBLIC',
        changedAt: FieldValue.serverTimestamp(),
      });

    });

    // After the transaction, and only for a gift that's real on creation — same
    // reasoning as create(): redeeming inside the transaction reads-after-write
    // and throws, and a pay-online gift must not burn a coupon it never paid for.
    if (couponValidation?.couponId && !awaitingPayment) {
      await this.redeemCouponNow({
        orderId: ref.id,
        orderNumber,
        couponId: couponValidation.couponId,
        couponCode: input.couponCode,
        customerId: input.customerId,
        discountCents: couponDiscountCents,
        userId: 'PUBLIC',
      });
    }

    return this.getById(ref.id);
  },

  /** Aggregated stats across delivery orders. */
  async getStats(params?: { startDate?: string; endDate?: string }) {
    let q: FirebaseFirestore.Query = deliveryOrders();
    // Scope to the active branch when multi-branch is on (tenant-wide otherwise).
    const branchId = await branchService.resolveReportBranch();
    if (branchId) q = q.where('branchId', '==', branchId);
    if (params?.startDate)
      q = q.where('createdAt', '>=', Timestamp.fromDate(new Date(params.startDate)));
    if (params?.endDate)
      q = q.where('createdAt', '<=', Timestamp.fromDate(new Date(params.endDate)));
    const snap = await q.get();
    let totalCents = 0;
    let deliveryFeeCents = 0;
    let active = 0;
    let delivered = 0;
    let cancelled = 0;
    let deliveryMinutesSum = 0;
    let deliveryTimeSamples = 0;
    // Unpaid pay-online orders are invisible to staff, so they must not show up
    // in the totals either — a count or a revenue figure that moves is just as
    // much a tell as a row in a list.
    const counted = snap.docs.filter((d) => !isAwaitingPayment(d.data() as DeliveryOrderDoc));
    for (const d of counted) {
      const data = d.data() as DeliveryOrderDoc;
      // Orders settled at the POS carry their revenue on the linked sale, so
      // exclude them here to avoid double-counting delivery revenue.
      if (!data.settledSaleId) {
        totalCents += data.totalCents ?? 0;
        deliveryFeeCents += data.deliveryFeeCents ?? 0;
      }
      if (data.status === DeliveryOrderStatus.DELIVERED) {
        delivered++;
        if (data.dispatchedAt && data.deliveredAt) {
          deliveryMinutesSum +=
            (data.deliveredAt.toMillis() - data.dispatchedAt.toMillis()) / 60000;
          deliveryTimeSamples++;
        }
      } else if (data.status === DeliveryOrderStatus.CANCELLED) {
        cancelled++;
      } else {
        active++;
      }
    }
    return {
      totalOrders: counted.length,
      totalRevenue: fromCents(totalCents),
      totalDeliveryFees: fromCents(deliveryFeeCents),
      avgDeliveryTime:
        deliveryTimeSamples > 0 ? deliveryMinutesSum / deliveryTimeSamples : 0,
      active,
      delivered,
      cancelled,
    };
  },
};
