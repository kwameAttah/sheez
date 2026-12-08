import { isProgrammeTicketId, mealKitchenService } from './meal-kitchen.service.js';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { KitchenStatus, OrderType } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';
import { deriveFulfillmentType } from './delivery-order.service.js';
import { notifyOrderStage } from './marketplace-notify.service.js';
import { privateOrderConfigService } from './private-order-config.service.js';

export interface KDSFilters {
  status?: KitchenStatus | KitchenStatus[];
  orderType?: OrderType;
  limit?: number;
  /** Lower bound on createdAt (inclusive). Active board defaults to start-of-today. */
  since?: Date;
  /** Upper bound on createdAt (inclusive). Set only by the history view. */
  until?: Date;
}

interface KDSOrderResponse {
  id: string;
  // 'programme' = a meal programme's forecast for the day (meal-kitchen.service):
  // not a sale and not an order, so it has no price and no customer phone.
  source: 'pos' | 'online' | 'programme';
  orderNumber: string;
  orderType: OrderType;
  // Null only for a scheduled pre-order that hasn't been fired to the kitchen yet
  // (see getScheduled). Live-board tickets always carry a real status.
  kitchenStatus: KitchenStatus | null;
  kitchenSentAt: Date | null;
  kitchenReadyAt: Date | null;
  kitchenClearedAt: Date | null;
  kitchenNotes: string | null;
  createdAt: Date;
  customerName?: string;
  customerPhone?: string;
  customerNotes?: string;
  table?: { id: string; number: string; name: string | null } | null;
  user?: { id: string; name: string } | null;
  // Pre-order (private-ordering) extras — present only on scheduled tickets.
  isPreOrder?: boolean;
  /** 'YYYY-MM-DD' the food is for. */
  deliveryDate?: string | null;
  /** The delivery pipeline status (PENDING…DELIVERED) — the pre-order's own axis. */
  deliveryStatus?: string;
  /** Customer's checkout-form answers (allergies, notes, custom fields). */
  formResponses?: Array<{ id: string; label: string; value: string | number | boolean }> | null;
  items: Array<{
    id: string;
    quantity: number;
    productName: string;
    unitPrice: number;
    modifiers?: unknown[] | null;
    notes?: string | null;
    product?: {
      id: string;
      name: string;
      category?: { id: string; name: string; color: string | null } | null;
    };
  }>;
}

interface SaleDoc {
  receiptNumber: string;
  orderType: OrderType;
  kitchenStatus: KitchenStatus;
  kitchenSentAt: Timestamp | null;
  kitchenReadyAt: Timestamp | null;
  kitchenClearedAt: Timestamp | null;
  kitchenNotes: string | null;
  isVoided: boolean;
  tableId: string | null;
  tableNumber: string | null;
  tableName: string | null;
  userId: string;
  userName: string | null;
  createdAt: Timestamp;
}

interface DeliveryOrderDoc {
  orderNumber: string;
  status: string;
  // Set while the customer is paying online and the money hasn't landed. Such an
  // order never reaches the kitchen — see delivery-order.service.ts.
  awaitingPayment?: boolean;
  // Set when the order was charged at the register — the order is closed even if
  // its status says otherwise. Part of "is this ticket still live?" below.
  settledSaleId?: string | null;
  // Marketplace provenance — what makes a stage change worth pushing back to
  // the partner (and, through them, to the customer's chat).
  externalOrderId?: string | null;
  externalCode?: string | null;
  // Null while a pre-order is still scheduled (not yet fired to the kitchen).
  kitchenStatus: KitchenStatus | null;
  kitchenSentAt: Timestamp | null;
  kitchenReadyAt: Timestamp | null;
  kitchenClearedAt: Timestamp | null;
  kitchenNotes: string | null;
  customerId: string | null;
  customerName: string | null;
  customerPhone: string | null;
  customerNotes: string | null;
  takenById: string | null;
  preparingAt: Timestamp | null;
  readyAt: Timestamp | null;
  createdAt: Timestamp;
  // Private (link-only) pre-order fields — see delivery-order.service.ts.
  isPrivateOrder?: boolean;
  privateLinkId?: string | null;
  deliveryDate?: string | null;
  deliveryAddress?: string;
  internalNotes?: string | null;
  formResponses?: Array<{ id: string; label: string; value: string | number | boolean }> | null;
}

interface SaleItemDoc {
  productId: string;
  productName: string;
  productCategoryId: string | null;
  productCategoryName: string | null;
  productCategoryColor: string | null;
  quantity: number;
  unitPriceCents: number;
  modifiers: unknown[] | null;
  notes: string | null;
}

interface DeliveryItemDoc extends SaleItemDoc {}

function sales() {
  return getTenantRoot().collection('sales');
}
function deliveryOrders() {
  return getTenantRoot().collection('delivery_orders');
}
function tables() {
  return getTenantRoot().collection('tables');
}
function orderStatusHistory() {
  return getTenantRoot().collection('delivery_order_status_history');
}

/**
 * Start of the current day in the server timezone (UTC on Cloud Run, which is
 * Accra/Ghana local since UTC+0). Mirrors the "today" calc in getStats so the
 * active board, bulk-clear scopes, and stats all agree on the day boundary.
 */
function startOfToday(): Date {
  const d = new Date();
  d.setHours(0, 0, 0, 0);
  return d;
}

/**
 * Is this online order still live at the register? Deliberately the SAME
 * definition of "open" that `listOpenOnline()` uses for the cashier's Online
 * Orders tab (delivery-order.service.ts): not cancelled, not delivered, not
 * settled.
 *
 * The two screens must not disagree about whether an order still needs work.
 * They did: the active board drops tickets older than `startOfToday()`, so an
 * order sent to the kitchen at 19:28 was gone from the KDS at midnight while it
 * was still sitting on the POS tab waiting to be served — the register had an
 * order to settle and the kitchen had no ticket to accept. Which is exactly how
 * an order reaches DELIVERED with `preparingAt`/`readyAt` still null.
 *
 * A ticket whose order was closed some other way (marked delivered from the
 * Delivery Orders page, which leaves `kitchenStatus` alone) is genuinely stale
 * and still ages off the board.
 */
function isOnlineOrderStillOpen(data: DeliveryOrderDoc): boolean {
  return (
    data.status !== 'DELIVERED' && data.status !== 'CANCELLED' && !data.settledSaleId
  );
}

/**
 * The 'YYYY-MM-DD' of an instant in the server timezone. Cloud Run runs UTC and
 * the deployment treats UTC == Accra, so this is the local calendar day — the
 * same convention as `todayIsoDate()` and `deliveryDate` in delivery-order.service.
 */
function toIsoDate(d: Date): string {
  return d.toISOString().slice(0, 10);
}

async function loadSaleItems(saleId: string) {
  const snap = await sales().doc(saleId).collection('items').orderBy('createdAt', 'asc').get();
  return snap.docs.map((d) => {
    const data = d.data() as SaleItemDoc;
    return {
      id: d.id,
      quantity: data.quantity,
      productName: data.productName,
      unitPrice: fromCents(data.unitPriceCents),
      modifiers: data.modifiers,
      notes: data.notes,
      product: {
        id: data.productId,
        name: data.productName,
        category: data.productCategoryId
          ? {
              id: data.productCategoryId,
              name: data.productCategoryName ?? '',
              color: data.productCategoryColor,
            }
          : null,
      },
    };
  });
}

async function loadDeliveryItems(orderId: string) {
  const snap = await deliveryOrders()
    .doc(orderId)
    .collection('items')
    .orderBy('createdAt', 'asc')
    .get();
  return snap.docs.map((d) => {
    const data = d.data() as DeliveryItemDoc;
    return {
      id: d.id,
      quantity: data.quantity,
      productName: data.productName,
      unitPrice: fromCents(data.unitPriceCents),
      modifiers: data.modifiers,
      notes: data.notes,
      product: {
        id: data.productId,
        name: data.productName,
        category: data.productCategoryId
          ? {
              id: data.productCategoryId,
              name: data.productCategoryName ?? '',
              color: data.productCategoryColor,
            }
          : null,
      },
    };
  });
}

function shapePosOrder(id: string, data: SaleDoc, items: KDSOrderResponse['items']): KDSOrderResponse {
  return {
    id,
    source: 'pos',
    orderNumber: data.receiptNumber,
    orderType: data.orderType,
    kitchenStatus: data.kitchenStatus,
    kitchenSentAt: data.kitchenSentAt?.toDate() ?? null,
    kitchenReadyAt: data.kitchenReadyAt?.toDate() ?? null,
    kitchenClearedAt: data.kitchenClearedAt?.toDate() ?? null,
    kitchenNotes: data.kitchenNotes,
    createdAt: data.createdAt.toDate(),
    table: data.tableId
      ? { id: data.tableId, number: data.tableNumber ?? '', name: data.tableName }
      : null,
    user: { id: data.userId, name: data.userName ?? '' },
    items,
  };
}

function shapeOnlineOrder(
  id: string,
  data: DeliveryOrderDoc,
  items: KDSOrderResponse['items']
): KDSOrderResponse {
  return {
    id,
    source: 'online',
    orderNumber: data.orderNumber,
    orderType: 'DELIVERY' as OrderType,
    kitchenStatus: data.kitchenStatus,
    kitchenSentAt: data.kitchenSentAt?.toDate() ?? null,
    kitchenReadyAt: data.kitchenReadyAt?.toDate() ?? null,
    kitchenClearedAt: data.kitchenClearedAt?.toDate() ?? null,
    kitchenNotes: data.kitchenNotes,
    createdAt: data.createdAt.toDate(),
    customerName: data.customerName ?? undefined,
    customerPhone: data.customerPhone ?? undefined,
    customerNotes: data.customerNotes ?? undefined,
    items,
  };
}

/**
 * Shape a private pre-order as a kitchen ticket for the Scheduled view. Unlike
 * the live board, this deliberately keeps `kitchenStatus` null when the order
 * hasn't been fired yet, carries the real fulfillment type (delivery vs pickup)
 * instead of forcing DELIVERY, and exposes the delivery-pipeline status +
 * checkout-form answers the kitchen needs to plan.
 */
function shapeScheduledOrder(
  id: string,
  data: DeliveryOrderDoc,
  items: KDSOrderResponse['items']
): KDSOrderResponse {
  const fulfillment = deriveFulfillmentType(
    data.deliveryAddress ?? '',
    data.internalNotes ?? null
  ) as OrderType;
  return {
    id,
    source: 'online',
    orderNumber: data.orderNumber,
    orderType: fulfillment,
    kitchenStatus: data.kitchenStatus ?? null,
    kitchenSentAt: data.kitchenSentAt?.toDate() ?? null,
    kitchenReadyAt: data.kitchenReadyAt?.toDate() ?? null,
    kitchenClearedAt: data.kitchenClearedAt?.toDate() ?? null,
    kitchenNotes: data.kitchenNotes,
    createdAt: data.createdAt.toDate(),
    customerName: data.customerName ?? undefined,
    customerPhone: data.customerPhone ?? undefined,
    customerNotes: data.customerNotes ?? undefined,
    isPreOrder: true,
    deliveryDate: data.deliveryDate ?? null,
    deliveryStatus: data.status,
    formResponses: data.formResponses ?? null,
    items,
  };
}

/**
 * Auto-fire pre-orders that have come DUE onto the live board. A pre-order is due
 * `preorderKitchenLeadHours` before its delivery day begins (day-granular, so
 * measured against midnight of `deliveryDate`; lead 0 = fire at the start of the
 * delivery day). Firing flips kitchenStatus null→NEW and stamps `kitchenSentAt`,
 * in a transaction guarded on it still being null so concurrent 10s polls (or a
 * manual "Start" from the Scheduled view) never double-fire or clobber each other.
 *
 * Returns the tickets it fired THIS call (shaped NEW) so getOrders can add them to
 * the board; the client's poll diff then rings the new-order sound for them.
 *
 * Cost control: the candidate query is bounded to [today, today+7] (leadHours caps
 * at 168h) and the config doc is read only when there are candidates — a tenant
 * with no upcoming pre-orders pays just one cheap indexed query per poll.
 */
async function fireDuePreorders(): Promise<KDSOrderResponse[]> {
  const today = startOfToday();
  const todayIso = toIsoDate(today);
  const horizonIso = toIsoDate(new Date(today.getTime() + 7 * 86_400_000));

  const snap = await deliveryOrders()
    .where('isPrivateOrder', '==', true)
    .where('deliveryDate', '>=', todayIso)
    .where('deliveryDate', '<=', horizonIso)
    .orderBy('deliveryDate', 'asc')
    .get();

  const candidates = snap.docs.filter((d) => {
    const data = d.data() as DeliveryOrderDoc;
    return (
      data.kitchenStatus == null && data.awaitingPayment !== true && data.status !== 'CANCELLED'
    );
  });
  if (candidates.length === 0) return [];

  const config = await privateOrderConfigService.get();
  if (!config.enabled) return [];
  const leadMs = (config.preorderKitchenLeadHours ?? 0) * 3_600_000;
  const dueThroughIso = toIsoDate(new Date(Date.now() + leadMs));

  const due = candidates.filter(
    (d) => ((d.data() as DeliveryOrderDoc).deliveryDate ?? '') <= dueThroughIso
  );
  if (due.length === 0) return [];

  const db = getTenantRoot().firestore;
  const fired: KDSOrderResponse[] = [];
  for (const d of due) {
    const didFire = await db.runTransaction(async (tx) => {
      const fresh = await tx.get(d.ref);
      if (!fresh.exists) return false;
      const data = fresh.data() as DeliveryOrderDoc;
      // Someone (a concurrent poll, or a manual Start) may have fired it already.
      if (data.kitchenStatus != null) return false;
      if (data.awaitingPayment === true || data.status === 'CANCELLED') return false;
      tx.update(d.ref, {
        kitchenStatus: KitchenStatus.NEW,
        kitchenSentAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
      return true;
    });
    if (!didFire) continue;
    const ticket = shapeScheduledOrder(
      d.id,
      d.data() as DeliveryOrderDoc,
      await loadDeliveryItems(d.id)
    );
    // Reflect the just-committed fire in the returned ticket.
    ticket.kitchenStatus = KitchenStatus.NEW;
    ticket.kitchenSentAt = new Date();
    fired.push(ticket);
  }
  return fired;
}

export const kdsService = {
  async getOrders(filters?: KDSFilters): Promise<KDSOrderResponse[]> {
    // History mode is driven by an explicit upper bound; the active board has none.
    const isHistory = !!filters?.until;
    const statuses: KitchenStatus[] = filters?.status
      ? Array.isArray(filters.status)
        ? filters.status
        : [filters.status]
      : isHistory
        ? [
            KitchenStatus.NEW,
            KitchenStatus.PREPARING,
            KitchenStatus.READY,
            KitchenStatus.SERVED,
          ]
        : [KitchenStatus.NEW, KitchenStatus.PREPARING, KitchenStatus.READY];

    // The active board only shows orders from today onward, so stale un-served
    // tickets fall off automatically; history is bounded by [since, until].
    const since = filters?.since ?? (isHistory ? undefined : startOfToday());
    const until = filters?.until;

    let saleQ: FirebaseFirestore.Query = sales()
      .where('isVoided', '==', false)
      .where('kitchenStatus', 'in', statuses);
    if (since) saleQ = saleQ.where('createdAt', '>=', Timestamp.fromDate(since));
    if (until) saleQ = saleQ.where('createdAt', '<=', Timestamp.fromDate(until));
    saleQ = saleQ.orderBy('createdAt', 'desc');
    if (filters?.limit) saleQ = saleQ.limit(filters.limit);

    const skipOnline = filters?.orderType === 'DINE_IN' || filters?.orderType === 'TAKE_AWAY';
    // The ACTIVE board must window on when the ticket was SENT to the kitchen, not on
    // when the order was placed — an online order's dispatch is decoupled from its
    // creation (it waits for Paystack). An order placed 23:58 and paid 00:02 is
    // dispatched with kitchenSentAt=today but createdAt=YESTERDAY, so a `createdAt >=
    // startOfToday()` range dropped it off the board entirely: the customer paid and
    // the kitchen never saw the ticket. So we drop the lower bound from the query and
    // re-apply it in memory against `kitchenSentAt` below.
    //
    // History is deliberately left alone — it reports on when orders were PLACED, and
    // it already filters on kitchenSentAt != null further down.
    //
    // The sales branch above needs none of this: a POS sale's kitchenStatus is stamped
    // at creation, so its kitchenSentAt never diverges from its createdAt.
    const windowOnSentAt = !isHistory;
    // CANCELLED delivery orders are excluded IN MEMORY below — NOT via a
    // `where('status','!=','CANCELLED')` clause. Firestore allows a range on only
    // one field and we already range on `createdAt`; a second inequality would be
    // illegal. (Cancelled orders normally carry kitchenStatus=null, so the `in`
    // filter drops them anyway.) Do not reintroduce the status inequality.
    let onlineQ: FirebaseFirestore.Query | null = skipOnline
      ? null
      : deliveryOrders().where('kitchenStatus', 'in', statuses);
    if (onlineQ) {
      if (since && !windowOnSentAt) {
        onlineQ = onlineQ.where('createdAt', '>=', Timestamp.fromDate(since));
      }
      if (until) onlineQ = onlineQ.where('createdAt', '<=', Timestamp.fromDate(until));
      onlineQ = onlineQ.orderBy('createdAt', 'desc').limit(filters?.limit ?? 100);
    }

    const [saleSnap, onlineSnap] = await Promise.all([
      saleQ.get(),
      onlineQ ? onlineQ.get() : Promise.resolve(null),
    ]);

    let sales_ = await Promise.all(
      saleSnap.docs.map(async (d) =>
        shapePosOrder(d.id, d.data() as SaleDoc, await loadSaleItems(d.id))
      )
    );
    let online = onlineSnap
      ? await Promise.all(
          onlineSnap.docs
            .filter((d) => {
              const data = d.data() as DeliveryOrderDoc;
              // Unpaid pay-online orders already carry kitchenStatus=null and so
              // fall outside the `in` filter above. Belt and braces: the kitchen
              // must never see an order nobody has paid for.
              if (data.awaitingPayment === true) return false;
              if (data.status === 'CANCELLED') return false;
              // The active board's date window, applied to when the ticket reached the
              // kitchen rather than when the order was placed (see windowOnSentAt above).
              // Falls back to createdAt for any doc dispatched before kitchenSentAt
              // existed.
              //
              // But the window NEVER evicts a ticket whose order is still open at the
              // register (see isOnlineOrderStillOpen). An evening order the kitchen
              // hasn't got to yet is not stale — it is late, and midnight silently
              // hiding it from the only screen that can cook it is how it ends up being
              // closed at the till having never been made. Aged-off tickets are now only
              // those already closed some other way.
              if (windowOnSentAt && since && !isOnlineOrderStillOpen(data)) {
                const sentMs =
                  data.kitchenSentAt?.toMillis() ?? data.createdAt?.toMillis() ?? 0;
                if (sentMs < since.getTime()) return false;
              }
              return true;
            })
            .map(async (d) =>
              shapeOnlineOrder(d.id, d.data() as DeliveryOrderDoc, await loadDeliveryItems(d.id))
            )
        )
      : [];

    // History includes SERVED, which is also the status given to non-kitchen
    // sales (created with kitchenSentAt=null when the kitchen_orders flag is off).
    // Surface only orders that were actually sent to a kitchen.
    if (isHistory) {
      sales_ = sales_.filter((o) => o.kitchenSentAt != null);
      online = online.filter((o) => o.kitchenSentAt != null);
    }

    // orderType is filtered in memory so the windowed query needs only the
    // (isVoided, kitchenStatus, createdAt) index, not an orderType variant.
    const orderTypeFilter = filters?.orderType;
    if (orderTypeFilter) {
      sales_ = sales_.filter((o) => o.orderType === orderTypeFilter);
      online = online.filter((o) => o.orderType === orderTypeFilter);
    }

    // Auto-fire due pre-orders onto the live board (see fireDuePreorders). Runs
    // only for the active board (never history). Firing is a side effect that
    // should happen regardless of the current status/orderType filter, but the
    // freshly-NEW tickets are only ADDED to this response when NEW is being asked
    // for (so a "Preparing"-only view isn't polluted) and they match the orderType
    // filter. They bypass the kitchenSentAt window above by construction — a
    // pre-order surfaces by its delivery day, not by when it was placed.
    if (!isHistory) {
      const fired = await fireDuePreorders();
      if (fired.length && statuses.includes(KitchenStatus.NEW)) {
        const existing = new Set(online.map((o) => o.id));
        for (const t of fired) {
          if (existing.has(t.id)) continue;
          if (orderTypeFilter && t.orderType !== orderTypeFilter) continue;
          online.push(t);
        }
      }
    }

    // Meal programmes serving today: one forecast ticket per programme and meal
    // slot. Live board only (they are not history), and not under an order-type
    // filter (they are none of dine-in, take-away or delivery). A failure here
    // must never take the kitchen's real tickets down with it.
    let programmeTickets: KDSOrderResponse[] = [];
    if (!isHistory && !orderTypeFilter) {
      try {
        programmeTickets = (await mealKitchenService.todaysTickets(statuses)) as unknown as KDSOrderResponse[];
      } catch (e: any) {
        console.error('[kds] programme tickets failed', { error: e?.message });
      }
    }

    const merged = [...sales_, ...online].sort(
      (a, b) => b.createdAt.getTime() - a.createdAt.getTime()
    );
    // Programme tickets lead the board: they are the day's biggest cook.
    const all = [...programmeTickets, ...merged];
    return filters?.limit ? all.slice(0, filters.limit) : all;
  },

  async getOrderById(id: string, source?: string): Promise<KDSOrderResponse> {
    if (isProgrammeTicketId(id)) return (await mealKitchenService.get(id)) as unknown as KDSOrderResponse;
    if (source === 'online') {
      const doc = await deliveryOrders().doc(id).get();
      if (!doc.exists) throw new AppError(404, 'Order not found');
      return shapeOnlineOrder(doc.id, doc.data() as DeliveryOrderDoc, await loadDeliveryItems(id));
    }
    const saleDoc = await sales().doc(id).get();
    if (saleDoc.exists) {
      return shapePosOrder(saleDoc.id, saleDoc.data() as SaleDoc, await loadSaleItems(id));
    }
    const onlineDoc = await deliveryOrders().doc(id).get();
    if (onlineDoc.exists) {
      return shapeOnlineOrder(
        onlineDoc.id,
        onlineDoc.data() as DeliveryOrderDoc,
        await loadDeliveryItems(id)
      );
    }
    throw new AppError(404, 'Order not found');
  },

  /**
   * The kitchen's Scheduled view: every pre-order whose delivery day is `date`,
   * shaped as kitchen tickets — INCLUDING ones that haven't been fired yet
   * (kitchenStatus null). Cancelled and never-paid (awaitingPayment) pre-orders
   * are excluded; the kitchen only sees food it will actually cook. Reads
   * `delivery_orders` on the (isPrivateOrder, deliveryDate) composite index.
   */
  async getScheduled(params: { date: string }): Promise<KDSOrderResponse[]> {
    const snap = await deliveryOrders()
      .where('isPrivateOrder', '==', true)
      .where('deliveryDate', '>=', params.date)
      .where('deliveryDate', '<=', params.date)
      .orderBy('deliveryDate', 'asc')
      .get();

    const visible = snap.docs.filter((d) => {
      const data = d.data() as DeliveryOrderDoc;
      if (data.awaitingPayment === true) return false;
      if (data.status === 'CANCELLED') return false;
      return true;
    });

    const shaped = await Promise.all(
      visible.map(async (d) =>
        shapeScheduledOrder(d.id, d.data() as DeliveryOrderDoc, await loadDeliveryItems(d.id))
      )
    );
    // Oldest-placed first, so the kitchen works them in the order they came in.
    return shaped.sort((a, b) => a.createdAt.getTime() - b.createdAt.getTime());
  },

  /**
   * Per-day pre-order counts across a month — drives the Scheduled month calendar
   * and the day-strip badges. Counts only (no item loads), same visibility rules
   * as getScheduled.
   */
  async getScheduledCalendar(params: {
    from: string;
    to: string;
  }): Promise<Array<{ date: string; count: number }>> {
    const snap = await deliveryOrders()
      .where('isPrivateOrder', '==', true)
      .where('deliveryDate', '>=', params.from)
      .where('deliveryDate', '<=', params.to)
      .orderBy('deliveryDate', 'asc')
      .get();

    const counts = new Map<string, number>();
    for (const d of snap.docs) {
      const data = d.data() as DeliveryOrderDoc;
      if (data.awaitingPayment === true) continue;
      if (data.status === 'CANCELLED') continue;
      const date = data.deliveryDate;
      if (!date) continue;
      counts.set(date, (counts.get(date) ?? 0) + 1);
    }
    return Array.from(counts.entries())
      .map(([date, count]) => ({ date, count }))
      .sort((a, b) => a.date.localeCompare(b.date));
  },

  async updateStatus(
    id: string,
    status: KitchenStatus,
    source?: string
  ): Promise<KDSOrderResponse> {
    // Recognised by its id, not by `source`: an app build that predates
    // programme tickets sends no source for them.
    if (isProgrammeTicketId(id)) {
      return (await mealKitchenService.updateStatus(id, status)) as unknown as KDSOrderResponse;
    }
    if (source === 'online') {
      const ref = deliveryOrders().doc(id);
      const doc = await ref.get();
      if (!doc.exists) throw new AppError(404, 'Order not found');
      const data = doc.data() as DeliveryOrderDoc;

      const patch: Record<string, unknown> = {
        kitchenStatus: status,
        updatedAt: FieldValue.serverTimestamp(),
      };
      // Dispatch-from-null: a scheduled pre-order the kitchen is starting for the
      // first time has no kitchenSentAt yet. Stamp it now so it counts as fired
      // (and prep-time stats have a start point) — this is what lets kitchen staff
      // work a pre-order with only `kds.access`, mirroring the admin
      // CONFIRMED/PREPARING dispatch in delivery-order.service.ts.
      if (data.kitchenStatus == null) {
        patch.kitchenSentAt = FieldValue.serverTimestamp();
      }
      if (status === KitchenStatus.READY) patch.kitchenReadyAt = FieldValue.serverTimestamp();
      let deliveryStatus: string | undefined;
      if (status === KitchenStatus.PREPARING) {
        deliveryStatus = 'PREPARING';
        patch.preparingAt = FieldValue.serverTimestamp();
      } else if (status === KitchenStatus.READY) {
        deliveryStatus = 'READY';
        patch.readyAt = FieldValue.serverTimestamp();
      }
      if (deliveryStatus) patch.status = deliveryStatus;

      await ref.update(patch);
      if (deliveryStatus) {
        await orderStatusHistory().add({
          orderId: id,
          status: deliveryStatus,
          notes: 'Updated from kitchen display',
          changedById: data.takenById ?? null,
          changedAt: FieldValue.serverTimestamp(),
        });
        // "Your food is being prepared" / "Your order is ready" — the two stages
        // only the kitchen can report. This writes the order document directly
        // rather than through deliveryOrderService.update(), so it has to say so
        // itself; when it did not, a marketplace customer heard nothing at all
        // between placing the order and (maybe) its delivery.
        notifyOrderStage(data, deliveryStatus);
      }
      const after = await ref.get();
      return shapeOnlineOrder(
        after.id,
        after.data() as DeliveryOrderDoc,
        await loadDeliveryItems(id)
      );
    }

    const saleRef = sales().doc(id);
    const saleDoc = await saleRef.get();
    if (!saleDoc.exists) {
      const onlineDoc = await deliveryOrders().doc(id).get();
      if (onlineDoc.exists) return this.updateStatus(id, status, 'online');
      throw new AppError(404, 'Order not found');
    }
    const sale = saleDoc.data() as SaleDoc;
    const patch: Record<string, unknown> = {
      kitchenStatus: status,
      updatedAt: FieldValue.serverTimestamp(),
    };
    if (status === KitchenStatus.READY) patch.kitchenReadyAt = FieldValue.serverTimestamp();
    await saleRef.update(patch);

    if (status === KitchenStatus.SERVED && sale.tableId) {
      await tables().doc(sale.tableId).update({
        status: 'AVAILABLE',
        updatedAt: FieldValue.serverTimestamp(),
      });
    }

    const after = await saleRef.get();
    return shapePosOrder(after.id, after.data() as SaleDoc, await loadSaleItems(id));
  },

  async markReady(id: string, source?: string) {
    return this.updateStatus(id, KitchenStatus.READY, source);
  },

  /**
   * Per-order quick clear: take a single ticket off the board without stepping
   * it through every stage. Stamps SERVED + a `kitchenClearedAt` marker so the
   * History view can label it "Cleared" rather than genuinely served.
   *
   * Unlike `updateStatus(..., SERVED)`, clearing does NOT free the table and does
   * NOT advance the delivery pipeline — it is purely a board-tidy action.
   */
  async clearOrder(
    id: string,
    source: string | undefined,
    user: { id: string; name: string }
  ): Promise<KDSOrderResponse> {
    // Clearing a programme ticket is marking the day's cook done.
    if (isProgrammeTicketId(id)) {
      return (await mealKitchenService.updateStatus(id, KitchenStatus.SERVED, user)) as unknown as KDSOrderResponse;
    }
    const marker = {
      kitchenStatus: KitchenStatus.SERVED,
      kitchenClearedAt: FieldValue.serverTimestamp(),
      kitchenClearedBy: user.id,
      kitchenClearedByName: user.name,
      updatedAt: FieldValue.serverTimestamp(),
    };

    if (source === 'online') {
      const ref = deliveryOrders().doc(id);
      if (!(await ref.get()).exists) throw new AppError(404, 'Order not found');
      await ref.update(marker);
      const after = await ref.get();
      return shapeOnlineOrder(
        after.id,
        after.data() as DeliveryOrderDoc,
        await loadDeliveryItems(id)
      );
    }

    const saleRef = sales().doc(id);
    if (!(await saleRef.get()).exists) {
      const onlineDoc = await deliveryOrders().doc(id).get();
      if (onlineDoc.exists) return this.clearOrder(id, 'online', user);
      throw new AppError(404, 'Order not found');
    }
    await saleRef.update(marker);
    const after = await saleRef.get();
    return shapePosOrder(after.id, after.data() as SaleDoc, await loadSaleItems(id));
  },

  /**
   * Bulk clear: stamp many active tickets as cleared in one action.
   *  - `olderThanToday` — clears the backlog (createdAt < start of today).
   *  - `allActive`      — clears everything currently on the board (today).
   * Never touches tables (a stale order's tableId may now belong to a live order)
   * and never deletes anything — cleared orders remain visible in History.
   */
  async bulkClear(input: {
    scope: 'olderThanToday' | 'allActive';
    user: { id: string; name: string };
  }): Promise<{ cleared: number }> {
    const todayTs = Timestamp.fromDate(startOfToday());
    const active = [KitchenStatus.NEW, KitchenStatus.PREPARING, KitchenStatus.READY];
    const scopeWhere = (q: FirebaseFirestore.Query): FirebaseFirestore.Query =>
      input.scope === 'olderThanToday'
        ? q.where('createdAt', '<', todayTs)
        : q.where('createdAt', '>=', todayTs);

    const saleQ = scopeWhere(
      sales().where('isVoided', '==', false).where('kitchenStatus', 'in', active)
    ).orderBy('createdAt', 'desc');
    const onlineQ = scopeWhere(
      deliveryOrders().where('kitchenStatus', 'in', active)
    ).orderBy('createdAt', 'desc');

    const [saleSnap, onlineSnap] = await Promise.all([saleQ.get(), onlineQ.get()]);

    const refs: FirebaseFirestore.DocumentReference[] = [
      ...saleSnap.docs.map((d) => d.ref),
      // Exclude CANCELLED defensively so a cancelled order isn't revived as SERVED.
      ...onlineSnap.docs
        .filter((d) => (d.data() as DeliveryOrderDoc).status !== 'CANCELLED')
        .map((d) => d.ref),
    ];

    const marker = {
      kitchenStatus: KitchenStatus.SERVED,
      kitchenClearedAt: FieldValue.serverTimestamp(),
      kitchenClearedBy: input.user.id,
      kitchenClearedByName: input.user.name,
      updatedAt: FieldValue.serverTimestamp(),
    };

    // Chunked batches (Firestore caps a batch at 500 ops).
    let batch = getTenantRoot().firestore.batch();
    let ops = 0;
    for (const ref of refs) {
      batch.update(ref, marker);
      if (++ops >= 400) {
        await batch.commit();
        batch = getTenantRoot().firestore.batch();
        ops = 0;
      }
    }
    if (ops > 0) await batch.commit();

    return { cleared: refs.length };
  },

  async getStats() {
    const today = new Date();
    today.setHours(0, 0, 0, 0);
    const todayTs = Timestamp.fromDate(today);

    const [saleStatsAll, onlineStatsAll, completedSales, completedOnline] = await Promise.all([
      sales().where('isVoided', '==', false).get(),
      deliveryOrders().where('status', '!=', 'CANCELLED').get(),
      sales()
        .where('isVoided', '==', false)
        .where('kitchenStatus', '==', KitchenStatus.SERVED)
        .where('createdAt', '>=', todayTs)
        .get(),
      deliveryOrders()
        .where('status', '!=', 'CANCELLED')
        .where('kitchenStatus', 'in', [KitchenStatus.READY, KitchenStatus.SERVED])
        .where('createdAt', '>=', todayTs)
        .get(),
    ]);

    let saleNew = 0,
      salePreparing = 0,
      saleReady = 0,
      saleServedToday = 0;
    for (const d of saleStatsAll.docs) {
      const data = d.data() as SaleDoc;
      if (data.kitchenStatus === KitchenStatus.NEW) saleNew++;
      else if (data.kitchenStatus === KitchenStatus.PREPARING) salePreparing++;
      else if (data.kitchenStatus === KitchenStatus.READY) saleReady++;
      else if (
        data.kitchenStatus === KitchenStatus.SERVED &&
        data.createdAt.toMillis() >= todayTs.toMillis() &&
        data.kitchenClearedAt == null
      )
        saleServedToday++;
    }

    let onlineNew = 0,
      onlinePreparing = 0,
      onlineReady = 0,
      onlineServedToday = 0;
    for (const d of onlineStatsAll.docs) {
      const data = d.data() as DeliveryOrderDoc;
      if (data.kitchenStatus === KitchenStatus.NEW) onlineNew++;
      else if (data.kitchenStatus === KitchenStatus.PREPARING) onlinePreparing++;
      else if (data.kitchenStatus === KitchenStatus.READY) onlineReady++;
      else if (
        data.kitchenStatus === KitchenStatus.SERVED &&
        data.createdAt.toMillis() >= todayTs.toMillis() &&
        data.kitchenClearedAt == null
      )
        onlineServedToday++;
    }

    let totalPrepMs = 0;
    let prepCount = 0;
    for (const d of completedSales.docs) {
      const data = d.data() as SaleDoc;
      if (data.kitchenSentAt && data.kitchenReadyAt) {
        totalPrepMs += data.kitchenReadyAt.toMillis() - data.kitchenSentAt.toMillis();
        prepCount++;
      }
    }
    for (const d of completedOnline.docs) {
      const data = d.data() as DeliveryOrderDoc;
      if (data.kitchenSentAt && data.kitchenReadyAt) {
        totalPrepMs += data.kitchenReadyAt.toMillis() - data.kitchenSentAt.toMillis();
        prepCount++;
      }
    }
    const avgPrepTimeMinutes = prepCount > 0 ? Math.round(totalPrepMs / prepCount / 1000 / 60) : 0;

    return {
      new: saleNew + onlineNew,
      preparing: salePreparing + onlinePreparing,
      ready: saleReady + onlineReady,
      servedToday: saleServedToday + onlineServedToday,
      avgPrepTimeMinutes,
    };
  },
};
