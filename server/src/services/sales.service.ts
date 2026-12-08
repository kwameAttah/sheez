import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import {
  PaymentMethod,
  StockAdjustmentType,
  OrderType,
  KitchenStatus,
  DeliveryOrderStatus,
} from '../constants/enums.js';
import { getTenantRoot, getTenantId, DEFAULT_BRANCH_ID } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';
import { customerTierService } from './customer-tier.service.js';
import { couponService } from './coupon.service.js';
import { billingContextService } from './billing-context.service.js';
import { branchService } from './branch.service.js';
import { getStockMode, productStockRef, productTracksStock } from './stock-mode.js';
import { settingsService } from './settings.service.js';
import { ingredientConsumptionService } from './ingredient-consumption.service.js';

export interface SalesListParams {
  startDate?: Date;
  endDate?: Date;
  paymentMethod?: PaymentMethod;
  sessionId?: string;
  userId?: string;
  isVoided?: boolean;
  orderType?: OrderType;
  page?: number;
  limit?: number;
}

interface SaleDoc {
  receiptNumber: string;
  branchId?: string;
  subtotalCents: number;
  discountCents: number;
  taxCents: number;
  totalCents: number;
  paymentMethod: PaymentMethod;
  paymentStatus: string;
  amountPaidCents: number;
  changeCents: number;
  sessionId: string | null;
  sessionNumber: string | null;
  userId: string;
  userName: string | null;
  customerId: string | null;
  customerName: string | null;
  customerPhone: string | null;
  notes: string | null;
  /** The customer's checkout note, carried over when an online order settles. */
  customerNotes?: string | null;
  couponId: string | null;
  couponCode: string | null;
  couponDiscountCents: number;
  orderType: OrderType;
  tableNumber: string | null;
  tableId: string | null;
  tableName: string | null;
  kitchenStatus: KitchenStatus;
  kitchenSentAt: Timestamp | null;
  kitchenNotes: string | null;
  isVoided: boolean;
  voidReason: string | null;
  voidedAt: Timestamp | null;
  isPickedUp: boolean;
  pickedUpAt: Timestamp | null;
  status?: string; // for in-flight pos sales (Wave 3)
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface SaleItemDoc {
  productId: string;
  productName: string;
  productSku: string | null;
  quantity: number;
  unitPriceCents: number;
  totalCents: number;
  modifiers: unknown[] | null;
  modifierTotalCents: number;
  notes: string | null;
}

function sales() {
  return getTenantRoot().collection('sales');
}
function products() {
  return getTenantRoot().collection('products');
}
function stockAdjustments() {
  return getTenantRoot().collection('stock_adjustments');
}
function sessions() {
  return getTenantRoot().collection('sessions');
}
function customers() {
  return getTenantRoot().collection('customers');
}
function deliveryOrders() {
  return getTenantRoot().collection('delivery_orders');
}

function shapeSaleSummary(id: string, data: SaleDoc) {
  return {
    id,
    receiptNumber: data.receiptNumber,
    subtotal: fromCents(data.subtotalCents),
    discount: fromCents(data.discountCents),
    tax: fromCents(data.taxCents),
    total: fromCents(data.totalCents),
    paymentMethod: data.paymentMethod,
    paymentStatus: data.paymentStatus,
    amountPaid: fromCents(data.amountPaidCents),
    change: fromCents(data.changeCents),
    sessionId: data.sessionId,
    session: data.sessionId
      ? { id: data.sessionId, sessionNumber: data.sessionNumber }
      : null,
    userId: data.userId,
    user: { id: data.userId, name: data.userName },
    customerId: data.customerId,
    customer: data.customerId
      ? { id: data.customerId, name: data.customerName, phone: data.customerPhone }
      : null,
    notes: data.notes,
    // Absent on walk-in sales and on online sales settled before this shipped —
    // Firestore simply has no such field, so it defaults on read. No backfill
    // is needed for correctness; `scripts/backfill-sale-customer-notes.ts`
    // recovers the ones already closed.
    customerNotes: data.customerNotes ?? null,
    couponId: data.couponId,
    couponCode: data.couponCode,
    couponDiscount: fromCents(data.couponDiscountCents),
    orderType: data.orderType,
    tableNumber: data.tableNumber,
    tableId: data.tableId,
    table: data.tableId
      ? { id: data.tableId, number: data.tableNumber, name: data.tableName }
      : null,
    kitchenStatus: data.kitchenStatus,
    kitchenSentAt: data.kitchenSentAt?.toDate() ?? null,
    kitchenNotes: data.kitchenNotes,
    isVoided: data.isVoided,
    voidReason: data.voidReason,
    voidedAt: data.voidedAt?.toDate() ?? null,
    isPickedUp: data.isPickedUp,
    pickedUpAt: data.pickedUpAt?.toDate() ?? null,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
  };
}

async function loadItems(saleId: string) {
  const snap = await sales().doc(saleId).collection('items').orderBy('createdAt', 'asc').get();
  return snap.docs.map((d) => {
    const data = d.data() as SaleItemDoc;
    return {
      id: d.id,
      productId: data.productId,
      productName: data.productName,
      productSku: data.productSku,
      quantity: data.quantity,
      unitPrice: fromCents(data.unitPriceCents),
      total: fromCents(data.totalCents),
      modifiers: data.modifiers,
      modifierTotal: fromCents(data.modifierTotalCents),
      notes: data.notes,
      product: { id: data.productId, name: data.productName, sku: data.productSku },
    };
  });
}

export const salesService = {
  async list(params: SalesListParams = {}) {
    const {
      startDate,
      endDate,
      paymentMethod,
      sessionId,
      userId,
      isVoided,
      orderType,
      page = 1,
      limit = 50,
    } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = sales();
    // Scope to the active branch when multi-branch is on (tenant-wide otherwise).
    const branchId = await branchService.resolveReportBranch();
    if (branchId) q = q.where('branchId', '==', branchId);
    if (paymentMethod) q = q.where('paymentMethod', '==', paymentMethod);
    if (sessionId) q = q.where('sessionId', '==', sessionId);
    if (userId) q = q.where('userId', '==', userId);
    if (isVoided !== undefined) q = q.where('isVoided', '==', isVoided);
    if (orderType) q = q.where('orderType', '==', orderType);
    if (startDate) q = q.where('createdAt', '>=', Timestamp.fromDate(startDate));
    if (endDate) q = q.where('createdAt', '<=', Timestamp.fromDate(endDate));

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('createdAt', 'desc').offset(skip).limit(limit).get();

    const enriched = await Promise.all(
      docsSnap.docs.map(async (d) => {
        const data = d.data() as SaleDoc;
        const items = await loadItems(d.id);
        return { ...shapeSaleSummary(d.id, data), items };
      })
    );
    return {
      data: enriched,
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getById(id: string) {
    const doc = await sales().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Sale not found');
    const data = doc.data() as SaleDoc;
    // Block reading a sale belonging to a branch the caller can't access
    // (no-op when multi-branch is OFF). Prevents in-tenant cross-branch IDOR.
    await branchService.assertCanAccessBranch(data.branchId);
    const items = await loadItems(id);
    return { ...shapeSaleSummary(doc.id, data), items };
  },

  async void(id: string, userId: string, reason: string) {
    const ref = sales().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Sale not found');
    const sale = doc.data() as SaleDoc;
    // Authorize against the SALE's branch, not the voider's active branch
    // (no-op when multi-branch is OFF). Stops a branch-A user voiding/refunding
    // a branch-B sale.
    await branchService.assertCanAccessBranch(sale.branchId);
    if (sale.isVoided) throw new AppError(400, 'Sale is already voided');

    const items = await loadItems(id);

    // Stock reversal must mirror the sale path: in PER_BRANCH the sale
    // decremented product_stock/{branchId}__{productId} (NOT the shared catalog),
    // so the void must credit the SAME per-branch doc — using the sale's stored
    // branchId, so voiding from another branch still restores the right pool.
    const stockMode = await getStockMode();
    const saleBranchId = sale.branchId ?? DEFAULT_BRANCH_ID;
    // Untracked products were never decremented at sale time, so there's nothing
    // to restore on void. Master switch (default on) combined per-item below.
    const stockTrackingEnabled = await settingsService.isStockTrackingEnabled();

    await ref.firestore.runTransaction(async (t) => {
      const perBranch = stockMode === 'PER_BRANCH';
      const stockRefs = items.map((i) =>
        perBranch ? productStockRef(i.productId, saleBranchId) : products().doc(i.productId)
      );
      const stockSnaps = await t.getAll(...stockRefs);
      // The per-branch stock doc carries no `trackStock` flag, so read the catalog
      // docs too to resolve it; in SHARED the stock ref already IS the catalog doc.
      const catalogSnaps = perBranch
        ? await t.getAll(...items.map((i) => products().doc(i.productId)))
        : stockSnaps;

      // Mark sale voided
      t.update(ref, {
        isVoided: true,
        voidReason: reason,
        voidedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });

      // Restore stock and write adjustments
      stockSnaps.forEach((snap, idx) => {
        const item = items[idx];
        // Skip restore for untracked products/tenants (no decrement happened).
        const cat = catalogSnaps[idx]?.exists
          ? (catalogSnaps[idx].data() as { trackStock?: boolean })
          : {};
        if (!productTracksStock(stockTrackingEnabled, cat)) return;
        // SHARED: the catalog doc must exist to be updated; skip orphaned items.
        // PER_BRANCH: the per-branch doc may legitimately not exist yet — set+merge
        // recreates it, treating a missing doc as quantity 0.
        if (!perBranch && !snap.exists) return;
        const prevQty = snap.exists ? (snap.data() as { quantity?: number }).quantity ?? 0 : 0;
        const newQty = prevQty + item.quantity;
        if (perBranch) {
          t.set(
            stockRefs[idx],
            {
              branchId: saleBranchId,
              productId: item.productId,
              quantity: newQty,
              updatedAt: FieldValue.serverTimestamp(),
            },
            { merge: true }
          );
        } else {
          t.update(stockRefs[idx], {
            quantity: newQty,
            updatedAt: FieldValue.serverTimestamp(),
          });
        }
        const adjRef = stockAdjustments().doc();
        t.set(adjRef, {
          type: StockAdjustmentType.RETURN,
          branchId: saleBranchId,
          quantity: item.quantity,
          previousQty: prevQty,
          newQty,
          reason: `Void sale: ${reason}`,
          reference: sale.receiptNumber,
          productId: item.productId,
          productName: item.productName,
          productSku: item.productSku,
          userId,
          createdAt: FieldValue.serverTimestamp(),
        });
      });

      // Session totals decrement
      if (sale.sessionId) {
        t.update(sessions().doc(sale.sessionId), {
          totalSalesCents: FieldValue.increment(-sale.totalCents),
          totalTransactions: FieldValue.increment(-1),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }

      // Customer stats decrement
      if (sale.customerId) {
        const totalItemQuantity = items.reduce((sum, item) => sum + item.quantity, 0);
        t.update(customers().doc(sale.customerId), {
          totalOrders: FieldValue.increment(-1),
          totalSpentCents: FieldValue.increment(-sale.totalCents),
          totalQuantity: FieldValue.increment(-totalItemQuantity),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }

      // Coupon redemption void
      if (sale.couponId) {
        await couponService.voidRedemption(id, undefined, t);
      }
    });

    // Give the kitchen its ingredients back. The sale path deducted them AFTER
    // its own transaction (consumeSafe), so the void mirrors that: fire-and-forget
    // once the void tx has committed. No-op when nothing was consumed (mode OFF,
    // product had no recipe) and idempotent, so a re-void never double-credits.
    ingredientConsumptionService.reverseSafe(
      { type: 'SALE', id, reference: sale.receiptNumber },
      userId
    );

    if (sale.customerId) {
      customerTierService.evaluateTier(sale.customerId).catch(console.error);
    }

    try {
      const tenantId = getTenantId();
      if (sale.couponId) {
        await billingContextService.refundIfCredit(
          tenantId,
          'COUPON_REDEMPTION',
          `Refund coupon void: ${sale.receiptNumber}`,
          id,
          userId
        );
      }
      if (sale.kitchenStatus && sale.kitchenStatus !== KitchenStatus.SERVED) {
        await billingContextService.refundIfCredit(
          tenantId,
          'KITCHEN_ORDER',
          `Refund kitchen order void: ${sale.receiptNumber}`,
          id,
          userId
        );
      }
    } catch (err) {
      console.error('Credit refund failed for voided sale:', err);
    }

    const after = await ref.get();
    const updatedItems = await loadItems(id);
    return { ...shapeSaleSummary(after.id, after.data() as SaleDoc), items: updatedItems };
  },

  async getSummary(startDate?: Date, endDate?: Date, userId?: string) {
    let q: FirebaseFirestore.Query = sales().where('isVoided', '==', false);
    // Scope the stats to the active branch when multi-branch is on, so the
    // summary cards match the (branch-scoped) sales list. Tenant-wide otherwise.
    const branchId = await branchService.resolveReportBranch();
    if (branchId) q = q.where('branchId', '==', branchId);
    if (userId) q = q.where('userId', '==', userId);
    if (startDate) q = q.where('createdAt', '>=', Timestamp.fromDate(startDate));
    if (endDate) q = q.where('createdAt', '<=', Timestamp.fromDate(endDate));
    const snap = await q.get();

    let totalSubtotalCents = 0;
    let totalDiscountCents = 0;
    let totalTaxCents = 0;
    let totalCents = 0;
    const byMethod = new Map<PaymentMethod, { totalCents: number; count: number }>();
    for (const d of snap.docs) {
      const data = d.data() as SaleDoc;
      totalSubtotalCents += data.subtotalCents;
      totalDiscountCents += data.discountCents;
      totalTaxCents += data.taxCents;
      totalCents += data.totalCents;
      const acc = byMethod.get(data.paymentMethod) ?? { totalCents: 0, count: 0 };
      acc.totalCents += data.totalCents;
      acc.count++;
      byMethod.set(data.paymentMethod, acc);
    }
    const transactionCount = snap.size;
    return {
      totalSales: fromCents(totalCents),
      subtotal: fromCents(totalSubtotalCents),
      totalDiscount: fromCents(totalDiscountCents),
      totalTax: fromCents(totalTaxCents),
      averageSale: transactionCount > 0 ? fromCents(Math.round(totalCents / transactionCount)) : 0,
      transactionCount,
      byPaymentMethod: Array.from(byMethod.entries()).map(([method, v]) => ({
        paymentMethod: method,
        total: fromCents(v.totalCents),
        count: v.count,
      })),
    };
  },

  async getPendingOrders(orderType?: OrderType) {
    // POS pending: take-away/delivery awaiting pickup OR dine-in READY.
    const posResults: Array<{ id: string; data: SaleDoc }> = [];
    if (!orderType || orderType === OrderType.DINE_IN) {
      const snap = await sales()
        .where('isVoided', '==', false)
        .where('orderType', '==', OrderType.DINE_IN)
        .where('kitchenStatus', '==', KitchenStatus.READY)
        .get();
      snap.docs.forEach((d) => posResults.push({ id: d.id, data: d.data() as SaleDoc }));
    }
    if (!orderType || orderType === OrderType.TAKE_AWAY) {
      const snap = await sales()
        .where('isVoided', '==', false)
        .where('orderType', '==', OrderType.TAKE_AWAY)
        .where('isPickedUp', '==', false)
        .get();
      snap.docs.forEach((d) => posResults.push({ id: d.id, data: d.data() as SaleDoc }));
    }
    if (!orderType || orderType === OrderType.DELIVERY) {
      const snap = await sales()
        .where('isVoided', '==', false)
        .where('orderType', '==', OrderType.DELIVERY)
        .where('isPickedUp', '==', false)
        .get();
      snap.docs.forEach((d) => posResults.push({ id: d.id, data: d.data() as SaleDoc }));
    }

    const posPending = await Promise.all(
      posResults.map(async ({ id, data }) => {
        const items = await loadItems(id);
        return {
          id,
          source: 'pos' as const,
          orderNumber: data.receiptNumber,
          orderType: data.orderType,
          status:
            data.orderType === OrderType.DINE_IN
              ? data.kitchenStatus === KitchenStatus.READY
                ? 'READY'
                : data.kitchenStatus
              : data.isPickedUp
              ? 'PICKED_UP'
              : 'PENDING',
          total: fromCents(data.totalCents),
          createdAt: data.createdAt.toDate(),
          customer: data.customerId
            ? { id: data.customerId, name: data.customerName, phone: data.customerPhone }
            : null,
          table: data.tableId
            ? { id: data.tableId, number: data.tableNumber, name: data.tableName }
            : null,
          user: { id: data.userId, name: data.userName },
          deliveryAddress: null as string | null,
          items: items.map((i) => ({
            id: i.id,
            quantity: i.quantity,
            productName: i.productName,
            notes: i.notes,
            product: i.product,
          })),
        };
      })
    );

    type PendingOrder = Omit<(typeof posPending)[number], 'source' | 'orderType' | 'table' | 'user'> & {
      source: 'pos' | 'online';
      orderType: OrderType;
      status: string;
      table: { id: string; number: string | null; name: string | null } | null;
      user: { id: string; name: string | null } | null;
    };
    const allPending: PendingOrder[] = posPending as PendingOrder[];
    if (!orderType || orderType === OrderType.DELIVERY) {
      const excluded: DeliveryOrderStatus[] = [
        DeliveryOrderStatus.DISPATCHED,
        DeliveryOrderStatus.DELIVERED,
        DeliveryOrderStatus.CANCELLED,
      ];
      const snap = await deliveryOrders().get();
      const filtered = snap.docs.filter((d) => {
        const data = d.data() as { status: DeliveryOrderStatus; awaitingPayment?: boolean };
        // Never surface an order the customer picked "pay online" for and hasn't
        // paid — staff shouldn't learn it exists until the money lands.
        if (data.awaitingPayment === true) return false;
        return !excluded.includes(data.status);
      });
      const onlinePending = await Promise.all(
        filtered.map(async (d) => {
          const data = d.data() as {
            orderNumber: string;
            status: DeliveryOrderStatus;
            totalCents: number;
            createdAt: Timestamp;
            customerId: string | null;
            customerName: string | null;
            customerPhone: string | null;
            deliveryAddress: string | null;
          };
          const itemsSnap = await deliveryOrders()
            .doc(d.id)
            .collection('items')
            .orderBy('createdAt', 'asc')
            .get();
          return {
            id: d.id,
            source: 'online' as const,
            orderNumber: data.orderNumber,
            orderType: OrderType.DELIVERY,
            status: data.status,
            total: fromCents(data.totalCents),
            createdAt: data.createdAt.toDate(),
            customer: data.customerId
              ? { id: data.customerId, name: data.customerName, phone: data.customerPhone }
              : null,
            table: null,
            user: null,
            deliveryAddress: data.deliveryAddress,
            items: itemsSnap.docs.map((i) => {
              const idata = i.data() as {
                quantity: number;
                productId: string;
                productName: string;
                productSku: string | null;
                notes: string | null;
              };
              return {
                id: i.id,
                quantity: idata.quantity,
                productName: idata.productName,
                notes: idata.notes ?? null,
                product: { id: idata.productId, name: idata.productName, sku: idata.productSku },
              };
            }),
          };
        })
      );
      allPending.push(...(onlinePending as PendingOrder[]));
    }

    return allPending.sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime());
  },

  async markAsPickedUp(id: string) {
    const ref = sales().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Sale not found');
    const sale = doc.data() as SaleDoc;
    if (sale.isVoided) throw new AppError(400, 'Cannot mark voided sale as picked up');
    if (sale.isPickedUp) throw new AppError(400, 'Sale is already marked as picked up');
    if (sale.orderType === OrderType.DINE_IN) {
      throw new AppError(400, 'Dine-in orders cannot be marked as picked up');
    }
    await ref.update({
      isPickedUp: true,
      pickedUpAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    const after = await ref.get();
    const items = await loadItems(id);
    return { ...shapeSaleSummary(after.id, after.data() as SaleDoc), items };
  },
};
