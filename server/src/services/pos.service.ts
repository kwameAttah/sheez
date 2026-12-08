import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import {
  PaymentMethod,
  PaymentStatus,
  SessionStatus,
  StockAdjustmentType,
  OrderType,
  KitchenStatus,
  TableStatus,
  CouponType,
  DeliveryOrderStatus,
} from '../constants/enums.js';
import { getTenantRoot, getTenantId, getBranchId, getBranchCode } from '../lib/tenant-context.js';
import { getStockMode, productStockRef, productTracksStock } from './stock-mode.js';
import { branchService } from './branch.service.js';
import { kitchenEnabledAt } from './kitchen-routing.js';
import { categorySoldAtBranch, cleanBranchIds } from '../lib/branch-menu.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';
import { assertKitchenFinished } from '../lib/kitchen-gate.js';
import { notifyOrderStage } from './marketplace-notify.service.js';
import { customerTierService } from './customer-tier.service.js';
import { couponService } from './coupon.service.js';
import { featureFlagService } from './feature-flag.service.js';
import { billingContextService } from './billing-context.service.js';
import { ingredientConsumptionService } from './ingredient-consumption.service.js';

interface TaxRateData {
  id: string;
  name: string;
  code: string | null;
  rate: number;
  type: string;
  isCompounding: boolean;
  computeOrder: number;
}

interface TaxBreakdownItem {
  taxRateId: string;
  taxableAmountCents: number;
  taxAmountCents: number;
}

function calculateTaxBreakdown(
  taxableSubtotalCents: number,
  taxRates: TaxRateData[]
): { totalTaxCents: number; breakdown: TaxBreakdownItem[] } {
  const sorted = [...taxRates].sort((a, b) => a.computeOrder - b.computeOrder);
  const breakdown: TaxBreakdownItem[] = [];
  let accumulatedTaxCents = 0;
  for (const rate of sorted) {
    const baseCents = rate.isCompounding
      ? taxableSubtotalCents + accumulatedTaxCents
      : taxableSubtotalCents;
    // taxAmountCents = base * (rate / 100). Round to whole cents.
    const taxAmountCents = Math.round((baseCents * rate.rate) / 100);
    breakdown.push({ taxRateId: rate.id, taxableAmountCents: baseCents, taxAmountCents });
    accumulatedTaxCents += taxAmountCents;
  }
  return { totalTaxCents: accumulatedTaxCents, breakdown };
}

export interface OpenSessionInput {
  openingCash: number;
  userId: string;
}

export interface CloseSessionInput {
  sessionId: string;
  closingCash: number;
  closingNotes?: string;
  userId: string;
}

export interface PaymentInput {
  paymentMethod: PaymentMethod;
  amount: number;
  amountTendered?: number;
  reference?: string;
}

export interface CreateSaleInput {
  items: Array<{
    productId: string;
    quantity: number;
    modifiers?: Array<{ modifierId: string; groupId: string }>;
  }>;
  payments?: PaymentInput[];
  paymentMethod?: PaymentMethod;
  amountPaid?: number;
  discount?: number;
  discountType?: 'PERCENTAGE' | 'FIXED';
  discountValue?: number;
  notes?: string;
  userId: string;
  sessionId?: string;
  customerId?: string;
  newCustomer?: { name: string; phone: string; email?: string };
  orderType?: OrderType;
  tableNumber?: string;
  tableId?: string;
  kitchenNotes?: string;
  couponCode?: string;
  couponId?: string;
  couponDiscount?: number;
}

interface SessionDoc {
  sessionNumber: string;
  status: SessionStatus;
  openingCashCents: number;
  closingCashCents: number | null;
  expectedCashCents: number | null;
  cashDifferenceCents: number | null;
  totalSalesCents: number;
  totalTransactions: number;
  openedById: string;
  openedByName: string | null;
  closedById: string | null;
  closedByName: string | null;
  closingNotes: string | null;
  openedAt: Timestamp;
  closedAt: Timestamp | null;
}

interface ProductDoc {
  name: string;
  sku: string | null;
  isActive: boolean;
  giftOnly: boolean;
  /** Link-only pre-order dish — kept off the POS grid (absent ⇒ false). */
  privateOnly?: boolean;
  trackStock?: boolean;
  minStock?: number;
  quantity: number;
  sellingPriceCents: number;
  costPriceCents: number;
  categoryId: string | null;
  categoryName: string | null;
  categoryColor: string | null;
  image: string | null;
}

interface ModifierGroupDoc {
  name: string;
  isActive: boolean;
  modifiers: Array<{
    id: string;
    name: string;
    priceAdjustmentCents: number;
    isActive: boolean;
  }>;
}

interface SettingsDoc {
  taxEnabled: boolean;
  taxRate: number;
  modifiersEnabled: boolean;
  currency: string;
  stockTrackingEnabled?: boolean;
}

function sessions() {
  return getTenantRoot().collection('sessions');
}
/**
 * Sessions query scoped to the active branch when multi-branch is enabled
 * (tenant-wide otherwise). Drives the per-branch open-session guard + listings.
 */
async function scopedSessions(): Promise<FirebaseFirestore.Query> {
  const branchId = await branchService.resolveReportBranch();
  const base: FirebaseFirestore.Query = sessions();
  return branchId ? base.where('branchId', '==', branchId) : base;
}
function sales() {
  return getTenantRoot().collection('sales');
}
function products() {
  return getTenantRoot().collection('products');
}
function customers() {
  return getTenantRoot().collection('customers');
}
function categories() {
  return getTenantRoot().collection('categories');
}
function modifierGroups() {
  return getTenantRoot().collection('modifier_groups');
}
function productModifierLinks() {
  return getTenantRoot().collection('product_modifier_links');
}
function tables() {
  return getTenantRoot().collection('tables');
}
function taxRatesCol() {
  return getTenantRoot().collection('tax_rates');
}
function settingsRef() {
  return getTenantRoot().collection('settings').doc('store');
}
function stockAdjustments() {
  return getTenantRoot().collection('stock_adjustments');
}
function taxCollected() {
  return getTenantRoot().collection('tax_collected');
}
function users() {
  return getTenantRoot().collection('users');
}
function deliveryOrders() {
  return getTenantRoot().collection('delivery_orders');
}
function deliveryOrderStatusHistory() {
  return getTenantRoot().collection('delivery_order_status_history');
}
function counterRef(name: string) {
  return getTenantRoot().collection('counters').doc(name);
}

interface CounterDoc {
  date: string;
  lastSeq: number;
}

async function nextNumberWithPrefix(counterName: string, prefix: string): Promise<string> {
  const date = new Date().toISOString().split('T')[0].replace(/-/g, '');

  // Multi-branch signal: resolveBranch only sets a branch code when multi-branch
  // is enabled. In that mode each branch gets its OWN counter doc (so receipt
  // numbers don't collide across branches) and the branch code is embedded in
  // the number (e.g. RCP-WEST-20260616-0001). Single-branch tenants keep the
  // exact legacy counter + format with zero change.
  const branchCode = getBranchCode();
  const ref = branchCode ? counterRef(`${getBranchId()}__${counterName}`) : counterRef(counterName);

  const seq = await ref.firestore.runTransaction(async (t) => {
    const snap = await t.get(ref);
    let next = 1;
    if (snap.exists) {
      const data = snap.data() as CounterDoc;
      next = data.date === date ? data.lastSeq + 1 : 1;
    }
    t.set(ref, { date, lastSeq: next, updatedAt: FieldValue.serverTimestamp() });
    return next;
  });

  const seqStr = seq.toString().padStart(4, '0');
  if (branchCode) {
    return `${prefix ? `${prefix}-` : ''}${branchCode}-${date}-${seqStr}`;
  }
  return `${prefix}-${date}-${seqStr}`;
}

async function userName(userId: string): Promise<string | null> {
  const doc = await users().doc(userId).get();
  if (!doc.exists) return null;
  return (doc.data() as { name: string }).name;
}

function shapeSession(id: string, data: SessionDoc) {
  return {
    id,
    sessionNumber: data.sessionNumber,
    status: data.status,
    openingCash: fromCents(data.openingCashCents),
    closingCash: data.closingCashCents !== null ? fromCents(data.closingCashCents) : null,
    expectedCash: data.expectedCashCents !== null ? fromCents(data.expectedCashCents) : null,
    cashDifference:
      data.cashDifferenceCents !== null ? fromCents(data.cashDifferenceCents) : null,
    totalSales: fromCents(data.totalSalesCents),
    totalTransactions: data.totalTransactions,
    openedById: data.openedById,
    openedBy: { id: data.openedById, name: data.openedByName },
    closedById: data.closedById,
    closedBy: data.closedById ? { id: data.closedById, name: data.closedByName } : null,
    closingNotes: data.closingNotes,
    openedAt: data.openedAt.toDate(),
    closedAt: data.closedAt?.toDate() ?? null,
  };
}

/**
 * Branch menus (lib/branch-menu.ts): the ids of the categories NOT sold at the
 * active branch. Empty for a single-branch store, without reading anything, so
 * that path is unchanged.
 */
async function categoriesHiddenAtActiveBranch(): Promise<Set<string>> {
  const hidden = new Set<string>();
  const cfg = await branchService.getConfig();
  if (!cfg.multiBranchEnabled) return hidden;
  const branchId = getBranchId();
  const snap = await categories().get();
  for (const d of snap.docs) {
    if (!categorySoldAtBranch(d.data().branchIds, branchId)) hidden.add(d.id);
  }
  return hidden;
}

export const posService = {
  async getCurrentSession(userId: string) {
    const snap = await sessions()
      .where('status', '==', SessionStatus.OPEN)
      .where('openedById', '==', userId)
      .limit(1)
      .get();
    if (snap.empty) return null;
    return shapeSession(snap.docs[0].id, snap.docs[0].data() as SessionDoc);
  },

  async getOpenSession() {
    const snap = await (await scopedSessions())
      .where('status', '==', SessionStatus.OPEN)
      .limit(1)
      .get();
    if (snap.empty) return null;
    return shapeSession(snap.docs[0].id, snap.docs[0].data() as SessionDoc);
  },

  async listSessions(params?: { status?: SessionStatus; page?: number; limit?: number }) {
    const { status, page = 1, limit = 20 } = params || {};
    const skip = (page - 1) * limit;
    let q: FirebaseFirestore.Query = await scopedSessions();
    if (status) q = q.where('status', '==', status);
    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('openedAt', 'desc').offset(skip).limit(limit).get();
    return {
      data: docsSnap.docs.map((d) => shapeSession(d.id, d.data() as SessionDoc)),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async openSession(input: OpenSessionInput) {
    // Per-branch: a cashier may have one open session per branch. When multi-
    // branch is off this is the single tenant-wide session as before.
    const existing = await (await scopedSessions())
      .where('status', '==', SessionStatus.OPEN)
      .limit(1)
      .get();
    if (!existing.empty) {
      throw new AppError(400, 'A session is already open');
    }
    const sessionNumber = await nextNumberWithPrefix('sessions', '');
    // The original format used dateStr-NNN; reuse but trim leading dash.
    const cleanNumber = sessionNumber.replace(/^-/, '');
    const ref = sessions().doc();
    const now = FieldValue.serverTimestamp();
    const openedByName = await userName(input.userId);
    await ref.set({
      sessionNumber: cleanNumber,
      branchId: getBranchId(),
      status: SessionStatus.OPEN,
      openingCashCents: toCents(input.openingCash),
      closingCashCents: null,
      expectedCashCents: null,
      cashDifferenceCents: null,
      totalSalesCents: 0,
      totalTransactions: 0,
      openedById: input.userId,
      openedByName,
      closedById: null,
      closedByName: null,
      closingNotes: null,
      openedAt: now,
      closedAt: null,
    });
    const after = await ref.get();
    return shapeSession(ref.id, after.data() as SessionDoc);
  },

  async closeSession(input: CloseSessionInput) {
    const ref = sessions().doc(input.sessionId);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Session not found');
    const session = doc.data() as SessionDoc;
    if (session.status === SessionStatus.CLOSED) {
      throw new AppError(400, 'Session is already closed');
    }

    // Sum cash sales for this session.
    const cashSalesSnap = await sales()
      .where('sessionId', '==', input.sessionId)
      .where('paymentMethod', '==', PaymentMethod.CASH)
      .where('isVoided', '==', false)
      .get();
    let cashSalesCents = 0;
    for (const d of cashSalesSnap.docs) {
      const data = d.data() as { totalCents: number };
      cashSalesCents += data.totalCents;
    }
    const expectedCashCents = session.openingCashCents + cashSalesCents;
    const closingCashCents = toCents(input.closingCash);
    const cashDifferenceCents = closingCashCents - expectedCashCents;

    const closedByName = await userName(input.userId);
    await ref.update({
      status: SessionStatus.CLOSED,
      closedAt: FieldValue.serverTimestamp(),
      closingCashCents,
      expectedCashCents,
      cashDifferenceCents,
      closedById: input.userId,
      closedByName,
      closingNotes: input.closingNotes ?? null,
    });
    const after = await ref.get();
    return shapeSession(ref.id, after.data() as SessionDoc);
  },

  async createSale(input: CreateSaleInput) {
    const productIds = input.items.map((i) => i.productId);
    const allModifierIds = input.items
      .flatMap((item) => (item.modifiers || []).map((m) => m.modifierId))
      .filter(Boolean);
    const allModifierGroupIds = Array.from(
      new Set(input.items.flatMap((item) => (item.modifiers || []).map((m) => m.groupId)))
    );

    // ---- Batch 1: parallel pre-tx reads ----
    const [settingsSnap, productSnaps, modifierGroupSnaps, customerResolvedDoc] =
      await Promise.all([
        settingsRef().get(),
        Promise.all(productIds.map((id) => products().doc(id).get())),
        Promise.all(allModifierGroupIds.map((id) => modifierGroups().doc(id).get())),
        input.customerId
          ? customers().doc(input.customerId).get()
          : input.newCustomer
          ? (async () => {
              // Upsert by phoneNormalized.
              const phoneNormalized = input.newCustomer!.phone.replace(/[\s\-]/g, '');
              const found = await customers()
                .where('phoneNormalized', '==', phoneNormalized)
                .limit(1)
                .get();
              if (!found.empty) return found.docs[0];
              const ref = customers().doc();
              const now = FieldValue.serverTimestamp();
              await ref.set({
                name: input.newCustomer!.name,
                nameLower: input.newCustomer!.name.toLowerCase(),
                phone: input.newCustomer!.phone,
                phoneNormalized,
                email: input.newCustomer!.email ?? null,
                emailLower: input.newCustomer!.email
                  ? input.newCustomer!.email.toLowerCase()
                  : null,
                defaultAddress: null,
                landmark: null,
                notes: null,
                dateOfBirth: null,
                workplace: null,
                totalOrders: 0,
                totalSpentCents: 0,
                totalQuantity: 0,
                lastOrderAt: null,
                tierId: null,
                tierName: null,
                tierColor: null,
                tierManualOverride: false,
                smsOptIn: true,
                smsOptInAt: now,
                smsOptOutAt: null,
                createdAt: now,
                updatedAt: now,
              });
              return await ref.get();
            })()
          : Promise.resolve(null),
      ]);

    const settings = settingsSnap.exists
      ? (settingsSnap.data() as SettingsDoc)
      : ({ taxEnabled: false, taxRate: 0, modifiersEnabled: false, currency: 'KES' } as SettingsDoc);

    const productMap = new Map<string, { id: string; data: ProductDoc }>();
    for (let i = 0; i < productIds.length; i++) {
      const snap = productSnaps[i];
      if (snap.exists) {
        const data = snap.data() as ProductDoc;
        if (data.isActive) productMap.set(snap.id, { id: snap.id, data });
      }
    }
    if (productMap.size !== productIds.length) {
      throw new AppError(400, 'Some products are invalid or inactive');
    }

    // Stock storage mode (SHARED = product.quantity; PER_BRANCH = per-branch doc).
    const stockModeResolved = await getStockMode();

    // Tenant-wide stock-tracking master switch (default on for legacy docs).
    // Combined per-item with each product's `trackStock` via productTracksStock():
    // untracked items never block a sale and never move stock.
    const stockTrackingEnabled = settings.stockTrackingEnabled !== false;

    // Validate stock. In PER_BRANCH the authoritative quantity lives on the
    // branch stock doc (re-checked inside the transaction), so skip this early
    // catalog-based check which would otherwise read a misleading seed value.
    if (stockModeResolved === 'SHARED') {
      for (const item of input.items) {
        const product = productMap.get(item.productId)!;
        if (
          productTracksStock(stockTrackingEnabled, product.data) &&
          product.data.quantity < item.quantity
        ) {
          throw new AppError(400, `Insufficient stock for ${product.data.name}`);
        }
      }
    }

    // Resolve customer.
    let customerId: string | null = null;
    let customerName: string | null = null;
    let customerPhone: string | null = null;
    if (customerResolvedDoc) {
      if (input.customerId && !customerResolvedDoc.exists) {
        throw new AppError(400, 'Customer not found');
      }
      if (customerResolvedDoc.exists) {
        const data = customerResolvedDoc.data() as { name: string; phone: string };
        customerId = customerResolvedDoc.id;
        customerName = data.name;
        customerPhone = data.phone;
      }
    }

    // Build modifier map (id → {modifier, groupName}).
    const modifierMap = new Map<
      string,
      { id: string; name: string; priceAdjustmentCents: number; groupName: string }
    >();
    for (const snap of modifierGroupSnaps) {
      if (!snap.exists) continue;
      const data = snap.data() as ModifierGroupDoc;
      for (const m of data.modifiers) {
        if (allModifierIds.includes(m.id) && m.isActive) {
          modifierMap.set(m.id, {
            id: m.id,
            name: m.name,
            priceAdjustmentCents: m.priceAdjustmentCents,
            groupName: data.name,
          });
        }
      }
    }

    // ---- Batch 2: dependent reads ----
    const [activeTaxRatesSnap, kitchenEnabled, tableSnap] = await Promise.all([
      settings.taxEnabled
        ? taxRatesCol().where('isActive', '==', true).where('appliesToAll', '==', true).get()
        : Promise.resolve(null),
      // The store's kitchen feature AND this branch's own switch.
      kitchenEnabledAt(getBranchId(), input.userId),
      input.tableId ? tables().doc(input.tableId).get() : Promise.resolve(null),
    ]);

    if (input.tableId) {
      if (!tableSnap || !tableSnap.exists) throw new AppError(400, 'Table not found');
      const tableData = tableSnap.data() as { isActive: boolean };
      if (!tableData.isActive) throw new AppError(400, 'Table is not active');
    }

    const activeTaxRates: TaxRateData[] = activeTaxRatesSnap
      ? activeTaxRatesSnap.docs.map((d) => {
          const data = d.data() as {
            name: string;
            code: string | null;
            rate: number;
            type: string;
            isCompounding: boolean;
            computeOrder: number;
          };
          return {
            id: d.id,
            name: data.name,
            code: data.code,
            rate: data.rate,
            type: data.type,
            isCompounding: data.isCompounding,
            computeOrder: data.computeOrder,
          };
        })
      : [];

    // Build sale items + subtotal in cents.
    let subtotalCents = 0;
    const saleItems = input.items.map((item) => {
      const product = productMap.get(item.productId)!;
      let modifierTotalCents = 0;
      let modifiersSnapshot: Array<{ groupName: string; modifierName: string; priceAdjustmentCents: number }> | null = null;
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
      const unitPriceCents = product.data.sellingPriceCents + modifierTotalCents;
      const totalCents = unitPriceCents * item.quantity;
      subtotalCents += totalCents;
      return {
        productId: product.id,
        productName: product.data.name,
        productSku: product.data.sku,
        quantity: item.quantity,
        unitPriceCents,
        totalCents,
        modifiers: modifiersSnapshot,
        modifierTotalCents,
      };
    });

    // Discount.
    let discountCents = 0;
    if (input.discount) {
      if (input.discountType === 'PERCENTAGE') {
        discountCents = Math.round((subtotalCents * input.discount) / 100);
      } else {
        discountCents = toCents(input.discount);
      }
    }

    // Coupon validation + free-item injection.
    let couponDiscountCents = 0;
    let couponValidation: Awaited<ReturnType<typeof couponService.validate>> | null = null;
    if (input.couponCode) {
      const productCategoryIds = Array.from(productMap.values())
        .map((p) => p.data.categoryId)
        .filter((id): id is string => !!id);
      const validation = await couponService.validate({
        code: input.couponCode,
        channel: 'POS',
        customerId: customerId ?? undefined,
        cartSubtotal: fromCents(subtotalCents),
        cartItemCount: input.items.reduce((s, i) => s + i.quantity, 0),
        cartProductIds: productIds,
        cartCategoryIds: [...new Set(productCategoryIds)],
        cartItems: saleItems.map((li) => ({
          productId: li.productId,
          categoryId: productMap.get(li.productId)?.data.categoryId ?? null,
          lineTotal: fromCents(li.totalCents),
          quantity: li.quantity,
        })),
        hasManualDiscount: discountCents > 0,
      });
      if (!validation.valid) {
        throw new AppError(400, validation.reason || 'Invalid coupon');
      }
      couponDiscountCents = toCents(validation.discountAmount ?? 0);
      couponValidation = validation;
      if (validation.type === CouponType.FREE_ITEM && validation.freeItemProductId) {
        saleItems.push({
          productId: validation.freeItemProductId,
          productName: validation.freeItemProductName ?? 'Free Item',
          productSku: null,
          quantity: validation.freeItemQuantity ?? 1,
          unitPriceCents: 0,
          totalCents: 0,
          modifiers: null,
          modifierTotalCents: 0,
        });
      }
    }

    const taxableAmountCents = subtotalCents - discountCents - couponDiscountCents;
    let taxCents = 0;
    let taxBreakdown: TaxBreakdownItem[] = [];
    if (activeTaxRates.length > 0) {
      const result = calculateTaxBreakdown(taxableAmountCents, activeTaxRates);
      taxCents = result.totalTaxCents;
      taxBreakdown = result.breakdown;
    } else if (settings.taxEnabled && settings.taxRate > 0) {
      taxCents = Math.round((taxableAmountCents * settings.taxRate) / 100);
    }
    const totalCents = taxableAmountCents + taxCents;

    // Resolve payments.
    let payments: PaymentInput[];
    if (input.payments && input.payments.length > 0) {
      payments = input.payments;
    } else if (input.paymentMethod && input.amountPaid !== undefined) {
      payments = [
        {
          paymentMethod: input.paymentMethod,
          amount: input.amountPaid,
          amountTendered:
            input.paymentMethod === PaymentMethod.CASH ? input.amountPaid : undefined,
        },
      ];
    } else {
      throw new AppError(400, 'Payment information is required');
    }

    const totalPaymentsCents = payments.reduce((s, p) => s + toCents(p.amount), 0);
    if (totalPaymentsCents < totalCents) {
      throw new AppError(400, 'Insufficient payment amount');
    }
    const totalChangeCents = totalPaymentsCents - totalCents;

    const processedPayments = payments.map((payment, index) => {
      const isCash = payment.paymentMethod === PaymentMethod.CASH;
      const isLastCash =
        isCash &&
        !payments.slice(index + 1).some((p) => p.paymentMethod === PaymentMethod.CASH);
      const paymentChangeCents = isLastCash ? totalChangeCents : 0;
      const amountCents = toCents(payment.amount);
      const amountTenderedCents = isCash
        ? payment.amountTendered != null
          ? toCents(payment.amountTendered)
          : amountCents + (isLastCash ? totalChangeCents : 0)
        : null;
      return {
        paymentMethod: payment.paymentMethod,
        amountCents,
        amountTenderedCents,
        changeCents: paymentChangeCents,
        reference: payment.reference || null,
      };
    });

    const primaryPayment = [...processedPayments].sort((a, b) => b.amountCents - a.amountCents)[0];

    // Receipt number.
    const receiptNumber = await nextNumberWithPrefix('receipts', 'RCP');

    // Resolve table snapshot (already validated above).
    let tableNumber: string | null = input.tableNumber ?? null;
    let tableName: string | null = null;
    if (tableSnap && tableSnap.exists) {
      const tdata = tableSnap.data() as { number: string; name: string | null };
      tableNumber = tdata.number;
      tableName = tdata.name;
    }

    const userNameCached = await userName(input.userId);

    // ---- Transaction: write sale + items + payments + stock decrement + session bump ----
    // Note: This single-transaction approach is bounded by Firestore's 500
    // writes-per-transaction limit. For typical carts (≤ ~100 items) this fits
    // comfortably; carts pushing the limit should be redesigned per the
    // multi-tx scheme in the migration plan.
    const saleRef = sales().doc();

    await saleRef.firestore.runTransaction(async (t) => {
      // Re-read products (catalog) for stock validation inside the tx. In
      // PER_BRANCH mode the live quantity lives on per-branch stock docs, read
      // alongside. ALL reads happen before any write (Firestore requirement).
      const refs = input.items.map((i) => products().doc(i.productId));
      const snaps = await Promise.all(refs.map((r) => t.get(r)));
      const branchStockRefs =
        stockModeResolved === 'PER_BRANCH'
          ? input.items.map((i) => productStockRef(i.productId))
          : refs;
      const branchStockSnaps =
        stockModeResolved === 'PER_BRANCH'
          ? await Promise.all(branchStockRefs.map((r) => t.get(r)))
          : snaps;
      const availQty = (i: number): number =>
        stockModeResolved === 'PER_BRANCH'
          ? branchStockSnaps[i].exists
            ? (branchStockSnaps[i].data() as { quantity?: number }).quantity ?? 0
            : 0
          : (snaps[i].data() as { quantity: number }).quantity;
      for (let i = 0; i < input.items.length; i++) {
        if (!snaps[i].exists) {
          throw new AppError(400, `Product ${input.items[i].productId} no longer exists`);
        }
        const cur = snaps[i].data() as { name: string; trackStock?: boolean };
        if (
          productTracksStock(stockTrackingEnabled, cur) &&
          availQty(i) < input.items[i].quantity
        ) {
          throw new AppError(400, `Insufficient stock for ${cur.name}`);
        }
      }

      // Sale header
      t.set(saleRef, {
        receiptNumber,
        branchId: getBranchId(),
        subtotalCents,
        discountCents,
        discountType: input.discountType ?? null,
        discountValue: input.discountValue ?? null,
        taxCents,
        totalCents,
        paymentMethod: primaryPayment.paymentMethod,
        paymentStatus: PaymentStatus.COMPLETED,
        amountPaidCents: totalPaymentsCents,
        changeCents: totalChangeCents,
        sessionId: input.sessionId ?? null,
        sessionNumber: null, // populated below if sessionId is set
        userId: input.userId,
        userName: userNameCached,
        customerId,
        customerName,
        customerPhone,
        notes: input.notes ?? null,
        couponId: couponValidation?.couponId ?? null,
        couponCode: couponValidation?.code ?? null,
        couponDiscountCents,
        orderType: input.orderType || OrderType.DINE_IN,
        tableNumber,
        tableId: input.tableId ?? null,
        tableName,
        kitchenStatus: kitchenEnabled ? KitchenStatus.NEW : KitchenStatus.SERVED,
        kitchenSentAt: kitchenEnabled ? FieldValue.serverTimestamp() : null,
        kitchenReadyAt: null,
        kitchenNotes: kitchenEnabled ? input.kitchenNotes ?? null : null,
        isVoided: false,
        voidReason: null,
        voidedAt: null,
        isPickedUp: false,
        pickedUpAt: null,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });

      // Sale items (subcollection). `unitCostCents` snapshots what the item
      // cost at the moment of sale (finance: cost of sales must not drift when
      // the catalog cost changes later). Additive — nothing reads it on the
      // till; null when the catalog has no cost for it.
      for (const item of saleItems) {
        const itemRef = saleRef.collection('items').doc();
        t.set(itemRef, {
          ...item,
          unitCostCents: productMap.get(item.productId)?.data.costPriceCents ?? null,
          createdAt: FieldValue.serverTimestamp(),
        });
      }

      // Payments (subcollection).
      for (const payment of processedPayments) {
        const payRef = saleRef.collection('payments').doc();
        t.set(payRef, {
          ...payment,
          createdAt: FieldValue.serverTimestamp(),
        });
      }

      // Tax-collected rows.
      for (const tx of taxBreakdown) {
        const taxRef = taxCollected().doc();
        t.set(taxRef, {
          taxRateId: tx.taxRateId,
          saleId: saleRef.id,
          taxableAmountCents: tx.taxableAmountCents,
          taxAmountCents: tx.taxAmountCents,
          collectedAt: FieldValue.serverTimestamp(),
        });
      }

      // Decrement stock + write StockAdjustment. Skipped entirely for untracked
      // products/tenants (no quantity change, no movement record).
      for (let i = 0; i < input.items.length; i++) {
        const item = input.items[i];
        const cur = snaps[i].data() as { name: string; sku: string | null; trackStock?: boolean };
        if (!productTracksStock(stockTrackingEnabled, cur)) continue;
        const prevQty = availQty(i);
        const newQty = prevQty - item.quantity;
        if (stockModeResolved === 'PER_BRANCH') {
          t.set(
            branchStockRefs[i],
            {
              branchId: getBranchId(),
              productId: item.productId,
              quantity: newQty,
              updatedAt: FieldValue.serverTimestamp(),
            },
            { merge: true },
          );
        } else {
          t.update(refs[i], {
            quantity: newQty,
            updatedAt: FieldValue.serverTimestamp(),
          });
        }
        const adjRef = stockAdjustments().doc();
        t.set(adjRef, {
          type: StockAdjustmentType.SALE,
          branchId: getBranchId(),
          quantity: -item.quantity,
          previousQty: prevQty,
          newQty,
          reason: null,
          reference: receiptNumber,
          productId: item.productId,
          productName: cur.name,
          productSku: cur.sku ?? null,
          userId: input.userId,
          createdAt: FieldValue.serverTimestamp(),
        });
      }

      // Session bump.
      if (input.sessionId) {
        t.update(sessions().doc(input.sessionId), {
          totalSalesCents: FieldValue.increment(totalCents),
          totalTransactions: FieldValue.increment(1),
        });
      }

      // Customer counters.
      if (customerId) {
        const totalQty = input.items.reduce((s, i) => s + i.quantity, 0);
        t.update(customers().doc(customerId), {
          totalOrders: FieldValue.increment(1),
          totalSpentCents: FieldValue.increment(totalCents),
          totalQuantity: FieldValue.increment(totalQty),
          lastOrderAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }

      // Table → OCCUPIED for dine-in.
      if (
        input.tableId &&
        (input.orderType === OrderType.DINE_IN || !input.orderType)
      ) {
        t.update(tables().doc(input.tableId), {
          status: TableStatus.OCCUPIED,
          updatedAt: FieldValue.serverTimestamp(),
        });
      }

      // Coupon redemption.
      if (couponValidation?.couponId) {
        await couponService.redeem(
          {
            couponId: couponValidation.couponId,
            saleId: saleRef.id,
            customerId: customerId ?? undefined,
            discountAmount: fromCents(couponDiscountCents),
          },
          t
        );
      }
    });

    // Tier re-evaluation (fire-and-forget).
    if (customerId) {
      customerTierService.evaluateTier(customerId).catch(console.error);
    }

    // Kitchen batch consumption (fire-and-forget; no-op unless the tenant has
    // ingredientDeductionMode = PREPARATION). Never blocks the sale.
    ingredientConsumptionService.consumeSafe(
      { type: 'SALE', id: saleRef.id, reference: receiptNumber },
      input.items.map((i) => ({ productId: i.productId, quantity: i.quantity })),
      input.userId
    );

    // Credit debits (fire-and-forget).
    const tenantId = getTenantId();
    if (kitchenEnabled) {
      billingContextService
        .debitIfCredit(
          tenantId,
          'KITCHEN_ORDER',
          `Kitchen order: ${receiptNumber}`,
          saleRef.id,
          input.userId
        )
        .catch((err) => console.error('Credit debit failed for kitchen order:', err));
    }
    if (couponValidation?.couponId) {
      billingContextService
        .debitIfCredit(
          tenantId,
          'COUPON_REDEMPTION',
          `Coupon redeemed: ${input.couponCode} on ${receiptNumber}`,
          saleRef.id,
          input.userId
        )
        .catch((err) => console.error('Credit debit failed for coupon redemption:', err));
    }

    return this.getReceipt(saleRef.id).then((r) => r.sale);
  },

  /**
   * Settle a public/online order at the POS register: convert it into a
   * regular `sales` doc (receipt, payments, stock decrement, session/cash-drawer
   * bump) and close the source delivery order by linking `settledSaleId`.
   *
   * The order's line items are copied VERBATIM from the delivery order (their
   * stored price/modifier snapshots) so the customer is charged exactly what
   * they were quoted online — we do not re-price through the live catalogue.
   * The new sale is created with kitchenStatus = SERVED (the food was already
   * prepped on the KDS, or the kitchen is off), so it never re-fires a ticket.
   *
   * Revenue is counted once: the sale carries it, and the linked delivery order
   * is excluded from delivery-revenue aggregations via `settledSaleId`.
   */
  async settleOnlineOrder(input: {
    deliveryOrderId: string;
    userId: string;
    sessionId?: string;
    payments?: PaymentInput[];
    paymentMethod?: PaymentMethod;
    amountPaid?: number;
    orderType?: OrderType;
    tableId?: string;
    /**
     * The cashier's edited line-up, when they changed the order at the counter.
     * Quantities only — pricing is decided here (see below), never sent by the
     * client. Absent means "settle verbatim", the unchanged path.
     *
     * `orderItemId` names the order line a register line came from, so the same
     * dish ordered twice with different options stays two lines, each with its
     * own options, note and quoted price. A line without one was added at the
     * counter. A list with no `orderItemId` at all is an app build older than
     * this, which sent one line per product; it is settled the old way.
     */
    items?: Array<{ orderItemId?: string; productId: string; quantity: number }>;
    /**
     * The cashier's explicit "close it anyway" for an order the kitchen hasn't
     * finished. See the KITCHEN_NOT_READY guard below — absent means "refuse and
     * let the UI ask", which is the safe default for an unattended caller.
     */
    closeUnfinishedKitchen?: boolean;
  }) {
    const orderRef = deliveryOrders().doc(input.deliveryOrderId);

    // ---- Pre-tx reads ----
    const [orderSnap, tableSnap, kitchenEnabled] = await Promise.all([
      orderRef.get(),
      input.tableId ? tables().doc(input.tableId).get() : Promise.resolve(null),
      featureFlagService.isEnabled('kitchen_orders', { userId: input.userId }),
    ]);
    if (!orderSnap.exists) throw new AppError(404, 'Online order not found');
    const order = orderSnap.data() as {
      orderNumber: string;
      status: DeliveryOrderStatus;
      subtotalCents: number;
      discountCents?: number;
      deliveryFeeCents?: number;
      taxCents: number;
      totalCents: number;
      couponId: string | null;
      couponCode: string | null;
      couponDiscountCents: number;
      customerId: string | null;
      customerName: string | null;
      customerPhone: string | null;
      customerNotes?: string | null;
      paymentStatus?: PaymentStatus;
      paymentMethod?: PaymentMethod;
      paymentReference?: string | null;
      amountPaidCents?: number;
      settledSaleId?: string | null;
      kitchenStatus?: KitchenStatus | null;
      // Marketplace provenance, so the close can report itself to the partner.
      externalOrderId?: string | null;
      externalCode?: string | null;
    };
    if (order.status === DeliveryOrderStatus.CANCELLED) {
      throw new AppError(409, 'Order was cancelled');
    }
    if (order.settledSaleId) {
      throw new AppError(409, 'Order already settled');
    }
    assertKitchenFinished(
      kitchenEnabled,
      order.kitchenStatus ?? null,
      input.closeUnfinishedKitchen
    );

    if (input.tableId) {
      if (!tableSnap || !tableSnap.exists) throw new AppError(400, 'Table not found');
      if (!(tableSnap.data() as { isActive: boolean }).isActive) {
        throw new AppError(400, 'Table is not active');
      }
    }

    // The order's own line snapshots (incl. modifier pricing).
    const itemsSnap = await orderRef
      .collection('items')
      .orderBy('createdAt', 'asc')
      .get();
    if (itemsSnap.empty) throw new AppError(400, 'Online order has no items');
    type SaleLine = {
      productId: string;
      productName: string;
      productSku: string | null;
      quantity: number;
      unitPriceCents: number;
      totalCents: number;
      modifiers: unknown[] | null;
      modifierTotalCents: number;
      /** What the customer wrote for this item ("no pepper"). */
      notes: string | null;
    };
    const quotedItems: SaleLine[] = itemsSnap.docs.map((d) => {
      const it = d.data() as SaleLine;
      return {
        productId: it.productId,
        productName: it.productName,
        productSku: it.productSku ?? null,
        quantity: it.quantity,
        unitPriceCents: it.unitPriceCents,
        totalCents: it.totalCents,
        modifiers: it.modifiers ?? null,
        modifierTotalCents: it.modifierTotalCents ?? 0,
        notes: it.notes ?? null,
      };
    });
    const quotedById = new Map<string, SaleLine>(
      itemsSnap.docs.map((d, i) => [d.id, quotedItems[i] as SaleLine])
    );

    const storeSettings = (await settingsRef().get()).data() as
      | SettingsDoc
      | undefined;

    // Totals come straight from the order (already include coupon + tax).
    let saleLines = quotedItems;
    let subtotalCents =
      order.subtotalCents ?? quotedItems.reduce((s, i) => s + i.totalCents, 0);
    let discountCents = order.discountCents ?? 0;
    let taxCents = order.taxCents ?? 0;
    let couponDiscountCents = order.couponDiscountCents ?? 0;
    let totalCents =
      order.totalCents ??
      subtotalCents - discountCents - couponDiscountCents + taxCents;

    // ---- Cashier edits (register flow) ----
    //
    // The customer changed their mind at the counter. Re-price, but NEVER from a
    // price the client sent — the caller supplies quantities only:
    //   • a product that was ON the order keeps the unit price the customer was
    //     quoted (they get what they were promised, even if the menu moved), and
    //   • anything added at the counter is priced from the live catalog.
    // The order's tax rate, delivery fee and coupon ride along; the coupon is
    // PRESERVED rather than re-validated, because it was already redeemed
    // against this order (re-validating a single-use code would fail), and is
    // capped so a shrunken order can never total below zero.
    const editedItems = input.items?.length ? input.items : null;
    if (editedItems) {
      // A register line that names its order line is priced from THAT line, so
      // two plates of one dish with different options keep their own options,
      // note and price. An older app sends one line per product instead; then a
      // product on the order takes its first order line, as it always did.
      const perOrderLine = editedItems.some((l) => !!l.orderItemId);
      const quotedByProduct = new Map<string, SaleLine>();
      for (const it of quotedItems) {
        if (it.productId && !quotedByProduct.has(it.productId)) {
          quotedByProduct.set(it.productId, it);
        }
      }
      const quotedFor = (line: { orderItemId?: string; productId: string }) =>
        perOrderLine
          ? line.orderItemId
            ? quotedById.get(line.orderItemId)
            : undefined
          : quotedByProduct.get(line.productId);

      const seenOrderLines = new Set<string>();
      const seenAdded = new Set<string>();
      for (const line of editedItems) {
        if (!(line.quantity > 0)) {
          throw new AppError(400, 'Every item needs a quantity above zero');
        }
        if (line.orderItemId) {
          if (seenOrderLines.has(line.orderItemId)) {
            throw new AppError(400, 'The same order line was sent twice');
          }
          seenOrderLines.add(line.orderItemId);
          if (!quotedById.get(line.orderItemId)?.productId) {
            throw new AppError(400, 'That line is not on this order');
          }
          continue;
        }
        // Added at the counter (or an older app's per-product line): one each.
        if (seenAdded.has(line.productId)) {
          throw new AppError(400, 'The same product was sent twice');
        }
        seenAdded.add(line.productId);
      }

      const addedIds = editedItems
        .filter((line) => !quotedFor(line))
        .map((line) => line.productId);
      const addedSnaps = await Promise.all(
        addedIds.map((id) => products().doc(id).get())
      );
      const addedProducts = new Map<string, ProductDoc>();
      addedSnaps.forEach((snap, i) => {
        if (snap.exists) addedProducts.set(addedIds[i] as string, snap.data() as ProductDoc);
      });

      saleLines = editedItems.map((line) => {
        const quoted = quotedFor(line);
        if (quoted) {
          return {
            ...quoted,
            quantity: line.quantity,
            totalCents: quoted.unitPriceCents * line.quantity,
            // Modifier choices and the customer's note ride along with the line
            // they were made on; the per-unit price already includes them.
          };
        }
        const product = addedProducts.get(line.productId);
        if (!product) throw new AppError(400, `Product ${line.productId} no longer exists`);
        if (!product.isActive) {
          throw new AppError(400, `${product.name} is no longer on sale`);
        }
        return {
          productId: line.productId,
          productName: product.name,
          productSku: product.sku ?? null,
          quantity: line.quantity,
          unitPriceCents: product.sellingPriceCents,
          totalCents: product.sellingPriceCents * line.quantity,
          modifiers: null,
          modifierTotalCents: 0,
          notes: null,
        };
      });

      const deliveryFeeCents = order.deliveryFeeCents ?? 0;
      // The flat rate the storefront prices orders at — the same source the
      // order itself was taxed from, so an edit doesn't silently re-tax the
      // customer under the POS's own (possibly different) tax-rate regime.
      const taxRate =
        storeSettings?.taxEnabled && storeSettings.taxRate > 0
          ? storeSettings.taxRate
          : 0;

      subtotalCents = saleLines.reduce((s, i) => s + i.totalCents, 0);
      const grossCents = subtotalCents + deliveryFeeCents;
      discountCents = Math.min(order.discountCents ?? 0, grossCents);
      couponDiscountCents = Math.min(
        order.couponDiscountCents ?? 0,
        grossCents - discountCents
      );
      const goodsReliefCents = Math.min(
        discountCents + couponDiscountCents,
        subtotalCents
      );
      taxCents = Math.round(((subtotalCents - goodsReliefCents) * taxRate) / 100);
      totalCents = grossCents - discountCents - couponDiscountCents + taxCents;
    }

    // ---- Prepaid credit ----
    //
    // What the customer already paid online counts towards the bill, so the
    // cashier only collects the balance (usually nothing). Capped at the order
    // total on purpose: the charge can also carry the platform's online
    // processing fee, which is not the shop's money and must not pay for food
    // added at the counter. A COMPLETED order that never recorded an amount
    // (marked paid by hand) credits its full total.
    const prepaidCents =
      order.paymentStatus === PaymentStatus.COMPLETED
        ? Math.min(order.amountPaidCents || order.totalCents || 0, order.totalCents ?? 0)
        : 0;
    const balanceDueCents = totalCents - prepaidCents;
    if (balanceDueCents < 0) {
      throw new AppError(
        409,
        `This order is now ${fromCents(-balanceDueCents).toFixed(2)} below the ` +
          `${fromCents(prepaidCents).toFixed(2)} the customer already paid. ` +
          `Cancel and refund the order instead of settling it here.`
      );
    }

    // Resolve what the cashier is collecting now (same shape as createSale).
    // May legitimately be nothing at all when the order is fully prepaid.
    let payments: PaymentInput[] = [];
    if (input.payments && input.payments.length > 0) {
      payments = input.payments;
    } else if (input.paymentMethod && input.amountPaid !== undefined) {
      payments = [
        {
          paymentMethod: input.paymentMethod,
          amount: input.amountPaid,
          amountTendered:
            input.paymentMethod === PaymentMethod.CASH ? input.amountPaid : undefined,
        },
      ];
    } else if (balanceDueCents > 0) {
      throw new AppError(400, 'Payment information is required');
    }

    const collectedCents = payments.reduce((s, p) => s + toCents(p.amount), 0);
    if (collectedCents < balanceDueCents) {
      throw new AppError(400, 'Insufficient payment amount');
    }
    const totalPaymentsCents = prepaidCents + collectedCents;
    const totalChangeCents = collectedCents - balanceDueCents;
    const processedPayments = [
      // The online payment, recorded on the sale so the receipt and the payment
      // breakdown tell the truth — and so the cash drawer is never credited with
      // money that went to Paystack.
      ...(prepaidCents > 0
        ? [
            {
              paymentMethod: order.paymentMethod ?? PaymentMethod.MOBILE_MONEY,
              amountCents: prepaidCents,
              amountTenderedCents: null as number | null,
              changeCents: 0,
              reference: order.paymentReference || 'Paid online',
            },
          ]
        : []),
      ...payments.map((payment, index) => {
        const isCash = payment.paymentMethod === PaymentMethod.CASH;
        const isLastCash =
          isCash &&
          !payments.slice(index + 1).some((p) => p.paymentMethod === PaymentMethod.CASH);
        const paymentChangeCents = isLastCash ? totalChangeCents : 0;
        const amountCents = toCents(payment.amount);
        const amountTenderedCents = isCash
          ? payment.amountTendered != null
            ? toCents(payment.amountTendered)
            : amountCents + (isLastCash ? totalChangeCents : 0)
          : null;
        return {
          paymentMethod: payment.paymentMethod,
          amountCents,
          amountTenderedCents,
          changeCents: paymentChangeCents,
          reference: payment.reference || null,
        };
      }),
    ];
    const primaryPayment = [...processedPayments].sort(
      (a, b) => b.amountCents - a.amountCents
    )[0] ?? {
      // Degenerate but possible: a fully discounted order with nothing to pay.
      paymentMethod: input.paymentMethod ?? PaymentMethod.CASH,
      amountCents: 0,
    };

    const receiptNumber = await nextNumberWithPrefix('receipts', 'RCP');

    let tableNumber: string | null = null;
    let tableName: string | null = null;
    if (tableSnap && tableSnap.exists) {
      const tdata = tableSnap.data() as { number: string; name: string | null };
      tableNumber = tdata.number;
      tableName = tdata.name;
    }

    const userNameCached = await userName(input.userId);
    const orderType = input.orderType || OrderType.DINE_IN;
    const saleRef = sales().doc();
    const stockModeResolved = await getStockMode();
    const stockTrackingEnabled = storeSettings?.stockTrackingEnabled !== false;

    await saleRef.firestore.runTransaction(async (t) => {
      // Re-read the order inside the tx to guard against a concurrent settle.
      const freshOrder = await t.get(orderRef);
      if (!freshOrder.exists) throw new AppError(404, 'Online order not found');
      const fo = freshOrder.data() as {
        status: DeliveryOrderStatus;
        settledSaleId?: string | null;
      };
      if (fo.status === DeliveryOrderStatus.CANCELLED) {
        throw new AppError(409, 'Order was cancelled');
      }
      if (fo.settledSaleId) throw new AppError(409, 'Order already settled');

      // Re-read products (catalog) + per-branch stock for validation/decrement.
      // All reads precede writes (Firestore requirement).
      //
      // ONE entry per product, not per line: the same dish can sit on two lines
      // (ordered twice with different options), and two writes of "previous
      // minus this line" to one product doc would leave only the last, so stock
      // would drop by one line's quantity instead of both.
      const stockLines: Array<{ productId: string; quantity: number }> = [];
      for (const line of saleLines) {
        const at = stockLines.find((s) => s.productId === line.productId);
        if (at) at.quantity += line.quantity;
        else stockLines.push({ productId: line.productId, quantity: line.quantity });
      }
      const refs = stockLines.map((i) => products().doc(i.productId));
      const snaps = await Promise.all(refs.map((r) => t.get(r)));
      const branchStockRefs =
        stockModeResolved === 'PER_BRANCH'
          ? stockLines.map((i) => productStockRef(i.productId))
          : refs;
      const branchStockSnaps =
        stockModeResolved === 'PER_BRANCH'
          ? await Promise.all(branchStockRefs.map((r) => t.get(r)))
          : snaps;
      const availQty = (i: number): number =>
        stockModeResolved === 'PER_BRANCH'
          ? branchStockSnaps[i].exists
            ? (branchStockSnaps[i].data() as { quantity?: number }).quantity ?? 0
            : 0
          : (snaps[i].data() as { quantity: number }).quantity;
      for (let i = 0; i < stockLines.length; i++) {
        if (!snaps[i].exists) {
          throw new AppError(400, `Product ${stockLines[i].productId} no longer exists`);
        }
        const cur = snaps[i].data() as { name: string; trackStock?: boolean };
        if (
          productTracksStock(stockTrackingEnabled, cur) &&
          availQty(i) < stockLines[i].quantity
        ) {
          throw new AppError(400, `Insufficient stock for ${cur.name}`);
        }
      }

      // Sale header — kitchenStatus SERVED (already prepped / no kitchen).
      t.set(saleRef, {
        receiptNumber,
        branchId: getBranchId(),
        subtotalCents,
        discountCents,
        discountType: null,
        discountValue: null,
        taxCents,
        totalCents,
        paymentMethod: primaryPayment.paymentMethod,
        paymentStatus: PaymentStatus.COMPLETED,
        amountPaidCents: totalPaymentsCents,
        changeCents: totalChangeCents,
        sessionId: input.sessionId ?? null,
        sessionNumber: null,
        userId: input.userId,
        userName: userNameCached,
        customerId: order.customerId ?? null,
        customerName: order.customerName ?? null,
        customerPhone: order.customerPhone ?? null,
        notes: editedItems
          ? `Online order ${order.orderNumber} · edited at the register`
          : `Online order ${order.orderNumber}`,
        // The customer's own words from checkout, carried onto the sale so they
        // survive the close. `notes` above is OURS (provenance, and it is
        // overwritten on every settle), so the two must not share a field: the
        // Sales page was the last screen that could answer "what did they ask
        // for?" and it had nothing to show.
        customerNotes: order.customerNotes ?? null,
        couponId: order.couponId ?? null,
        couponCode: order.couponCode ?? null,
        couponDiscountCents,
        orderType,
        tableNumber,
        tableId: input.tableId ?? null,
        tableName,
        kitchenStatus: KitchenStatus.SERVED,
        kitchenSentAt: null,
        kitchenReadyAt: null,
        kitchenNotes: null,
        isVoided: false,
        voidReason: null,
        voidedAt: null,
        // Settling = the order is closed/handed over, so it should not linger in
        // the "pending pickup" queue.
        isPickedUp: true,
        pickedUpAt: FieldValue.serverTimestamp(),
        sourceDeliveryOrderId: input.deliveryOrderId,
        sourceOrderNumber: order.orderNumber,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });

      // Items (subcollection), with the cost-at-sale snapshot (see createSale).
      const costByProduct = new Map<string, number | null>();
      stockLines.forEach((line, i) => {
        const cost = (snaps[i].data() as { costPriceCents?: number } | undefined)?.costPriceCents;
        costByProduct.set(line.productId, typeof cost === 'number' ? cost : null);
      });
      for (const item of saleLines) {
        const itemRef = saleRef.collection('items').doc();
        t.set(itemRef, {
          ...item,
          unitCostCents: costByProduct.get(item.productId) ?? null,
          createdAt: FieldValue.serverTimestamp(),
        });
      }

      // Payments (subcollection).
      for (const payment of processedPayments) {
        const payRef = saleRef.collection('payments').doc();
        t.set(payRef, { ...payment, createdAt: FieldValue.serverTimestamp() });
      }

      // Decrement stock + write StockAdjustment (the delivery order never did).
      // Skipped entirely for untracked products/tenants. One move per product.
      for (let i = 0; i < stockLines.length; i++) {
        const item = stockLines[i];
        const cur = snaps[i].data() as { name: string; sku: string | null; trackStock?: boolean };
        if (!productTracksStock(stockTrackingEnabled, cur)) continue;
        const prevQty = availQty(i);
        const newQty = prevQty - item.quantity;
        if (stockModeResolved === 'PER_BRANCH') {
          t.set(
            branchStockRefs[i],
            {
              branchId: getBranchId(),
              productId: item.productId,
              quantity: newQty,
              updatedAt: FieldValue.serverTimestamp(),
            },
            { merge: true },
          );
        } else {
          t.update(refs[i], {
            quantity: newQty,
            updatedAt: FieldValue.serverTimestamp(),
          });
        }
        const adjRef = stockAdjustments().doc();
        t.set(adjRef, {
          type: StockAdjustmentType.SALE,
          branchId: getBranchId(),
          quantity: -item.quantity,
          previousQty: prevQty,
          newQty,
          reason: null,
          reference: receiptNumber,
          productId: item.productId,
          productName: cur.name,
          productSku: cur.sku ?? null,
          userId: input.userId,
          createdAt: FieldValue.serverTimestamp(),
        });
      }

      // Session bump (cash drawer / register totals).
      if (input.sessionId) {
        t.update(sessions().doc(input.sessionId), {
          totalSalesCents: FieldValue.increment(totalCents),
          totalTransactions: FieldValue.increment(1),
        });
      }

      // Customer counters.
      if (order.customerId) {
        const totalQty = saleLines.reduce((s, i) => s + i.quantity, 0);
        t.update(customers().doc(order.customerId), {
          totalOrders: FieldValue.increment(1),
          totalSpentCents: FieldValue.increment(totalCents),
          totalQuantity: FieldValue.increment(totalQty),
          lastOrderAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }

      // Table → OCCUPIED for dine-in.
      if (input.tableId && orderType === OrderType.DINE_IN) {
        t.update(tables().doc(input.tableId), {
          status: TableStatus.OCCUPIED,
          updatedAt: FieldValue.serverTimestamp(),
        });
      }

      // Close the source online order + link the sale (prevents re-settle and
      // double-counting).
      //
      // The order's own items and totals are left alone even when the cashier
      // edited it: an order records what the customer ASKED FOR, the linked sale
      // records what was actually sold. Restating one without the other is how a
      // doc ends up contradicting its own line items. What was charged is
      // recorded additively below, for anyone reading the order in isolation.
      t.update(orderRef, {
        status: DeliveryOrderStatus.DELIVERED,
        deliveredAt: FieldValue.serverTimestamp(),
        paymentStatus: PaymentStatus.COMPLETED,
        paymentMethod: primaryPayment.paymentMethod,
        amountPaidCents: totalPaymentsCents,
        kitchenStatus: 'SERVED',
        settledSaleId: saleRef.id,
        settledReceiptNumber: receiptNumber,
        settledTotalCents: totalCents,
        editedAtRegister: !!editedItems,
        updatedAt: FieldValue.serverTimestamp(),
      });
    });

    // Status history (outside tx, mirroring delivery-order.service).
    await deliveryOrderStatusHistory().add({
      orderId: input.deliveryOrderId,
      status: DeliveryOrderStatus.DELIVERED,
      notes: editedItems
        ? `Settled at POS · ${receiptNumber} · order edited at the register`
        : `Settled at POS · ${receiptNumber}`,
      changedById: input.userId,
      changedAt: FieldValue.serverTimestamp(),
    });

    // Kitchen batch consumption (fire-and-forget). Keyed by the ORDER id — shared
    // with the delivered-stock path — so a settle-then-deliver can never consume
    // twice.
    ingredientConsumptionService.consumeSafe(
      { type: 'ORDER', id: input.deliveryOrderId, reference: order.orderNumber },
      saleLines.map((i) => ({ productId: i.productId, quantity: i.quantity })),
      input.userId
    );

    // The order is closed and paid for. Tell the partner — with the receipt,
    // built from the SALE rather than the order, because the sale is what was
    // actually charged when the cashier edited the line-up at the counter.
    //
    // This write never goes through deliveryOrderService.update(), so without
    // this line the customer's last word about their food is whatever the
    // kitchen said, and they never learn what they paid.
    notifyOrderStage(order, DeliveryOrderStatus.DELIVERED, {
      receipt: {
        receiptNumber,
        currency: 'GHS',
        // Already integer cents, and GHS cents ARE pesewas — no conversion.
        lines: saleLines.map((i) => ({
          name: i.productName,
          quantity: i.quantity,
          totalPesewas: i.totalCents,
        })),
        subtotalPesewas: subtotalCents,
        discountPesewas: discountCents + couponDiscountCents,
        taxPesewas: taxCents,
        deliveryFeePesewas: order.deliveryFeeCents ?? 0,
        totalPesewas: totalCents,
        paymentMethod: String(primaryPayment.paymentMethod),
        amountPaidPesewas: totalPaymentsCents,
        changePesewas: totalChangeCents,
      },
    });

    return this.getReceipt(saleRef.id).then((r) => r.sale);
  },

  async getProducts(search?: string, categoryId?: string) {
    let q: FirebaseFirestore.Query = products()
      .where('isActive', '==', true)
      .where('giftOnly', '==', false);
    if (categoryId) q = q.where('categoryId', '==', categoryId);
    const hiddenCategories = await categoriesHiddenAtActiveBranch();

    let docs: FirebaseFirestore.QueryDocumentSnapshot[];
    if (search) {
      const lower = search.toLowerCase();
      const end = lower + '';
      const merged = new Map<string, FirebaseFirestore.QueryDocumentSnapshot>();
      const fields = ['nameLower', 'skuLower', 'barcodeLower'] as const;
      await Promise.all(
        fields.map(async (field) => {
          const snap = await products()
            .where('isActive', '==', true)
            .where('giftOnly', '==', false)
            .where(field, '>=', lower)
            .where(field, '<=', end)
            .limit(100)
            .get();
          for (const d of snap.docs) merged.set(d.id, d);
        })
      );
      docs = Array.from(merged.values());
      if (categoryId) {
        docs = docs.filter((d) => (d.data() as ProductDoc).categoryId === categoryId);
      }
    } else {
      // A branch menu drops other branches' products below, so read past the
      // usual 100 first or this branch's own items could be cut off.
      const snap = await q
        .orderBy('nameLower', 'asc')
        .limit(hiddenCategories.size > 0 ? 500 : 100)
        .get();
      docs = snap.docs;
    }
    if (hiddenCategories.size > 0) {
      docs = docs.filter((d) => {
        const cid = (d.data() as ProductDoc).categoryId;
        return !cid || !hiddenCategories.has(cid);
      });
    }
    // Daily-menu dishes (privateOnly) are ordered only through the link-only
    // pre-order menus — keep them off the cashier's POS grid, just like giftOnly
    // gift-package items. Filtered in memory: adding a third `where` would need
    // new composite indexes for each name/sku/barcode search variant.
    docs = docs.filter((d) => !(d.data() as ProductDoc).privateOnly);
    docs.sort((a, b) =>
      (a.data() as ProductDoc).name.localeCompare((b.data() as ProductDoc).name)
    );

    const settingsSnap = await settingsRef().get();
    const modifiersEnabled = settingsSnap.exists
      ? (settingsSnap.data() as SettingsDoc).modifiersEnabled
      : false;

    let modifierGroupsByProduct: Record<string, unknown[]> = {};
    if (modifiersEnabled) {
      const productIds = docs.map((d) => d.id);
      const linksByProduct = new Map<string, Array<{ groupId: string; sortOrder: number }>>();
      for (let i = 0; i < productIds.length; i += 30) {
        const slice = productIds.slice(i, i + 30);
        const linkSnap = await productModifierLinks()
          .where('productId', 'in', slice)
          .orderBy('sortOrder', 'asc')
          .get();
        for (const l of linkSnap.docs) {
          const data = l.data() as { productId: string; groupId: string; sortOrder: number };
          const list = linksByProduct.get(data.productId) ?? [];
          list.push({ groupId: data.groupId, sortOrder: data.sortOrder });
          linksByProduct.set(data.productId, list);
        }
      }
      const allGroupIds = Array.from(
        new Set(
          Array.from(linksByProduct.values())
            .flat()
            .map((l) => l.groupId)
        )
      );
      const groupSnaps =
        allGroupIds.length > 0
          ? await modifierGroups().firestore.getAll(
              ...allGroupIds.map((id) => modifierGroups().doc(id))
            )
          : [];
      const groupMap = new Map<string, ModifierGroupDoc>();
      groupSnaps.forEach((s) => {
        if (s.exists) groupMap.set(s.id, s.data() as ModifierGroupDoc);
      });
      const result: Record<string, unknown[]> = {};
      for (const [pid, links] of linksByProduct) {
        const list: unknown[] = [];
        for (const link of links.sort((a, b) => a.sortOrder - b.sortOrder)) {
          const g = groupMap.get(link.groupId);
          if (!g || !g.isActive) continue;
          list.push({
            modifierGroup: {
              id: link.groupId,
              name: g.name,
              modifiers: g.modifiers
                .filter((m) => m.isActive)
                .map((m) => ({
                  id: m.id,
                  name: m.name,
                  priceAdjustment: fromCents(m.priceAdjustmentCents),
                })),
            },
            sortOrder: link.sortOrder,
          });
        }
        result[pid] = list;
      }
      modifierGroupsByProduct = result;
    }

    return docs.map((d) => {
      const data = d.data() as ProductDoc;
      return {
        id: d.id,
        name: data.name,
        sku: data.sku,
        sellingPrice: fromCents(data.sellingPriceCents),
        costPrice: fromCents(data.costPriceCents),
        quantity: data.quantity,
        minStock: data.minStock,
        // Without this the client defaults trackStock to true and greys out
        // untracked products at quantity 0 (the offline snapshot already
        // sends it — sync.service.ts).
        trackStock: data.trackStock ?? true,
        image: data.image,
        category: data.categoryId
          ? { id: data.categoryId, name: data.categoryName, color: data.categoryColor }
          : null,
        ...(modifiersEnabled
          ? { modifierGroups: modifierGroupsByProduct[d.id] ?? [] }
          : {}),
      };
    });
  },

  async getCategories() {
    const snap = await categories()
      .where('isActive', '==', true)
      .orderBy('sortOrder', 'asc')
      .get();
    // Branch menus: a multi-branch store's till lists only the categories sold
    // at the active branch.
    const cfg = await branchService.getConfig();
    const branchId = cfg.multiBranchEnabled ? getBranchId() : null;
    return snap.docs
      .filter((d) => branchId === null || categorySoldAtBranch(d.data().branchIds, branchId))
      .map((d) => {
        const data = d.data() as {
          name: string;
          description: string | null;
          color: string | null;
          sortOrder: number;
          group?: string | null;
          branchIds?: string[] | null;
        };
        return {
          id: d.id,
          name: data.name,
          description: data.description,
          color: data.color,
          sortOrder: data.sortOrder,
          group: data.group ?? null,
          branchIds: cleanBranchIds(data.branchIds),
        };
      });
  },

  async getReceipt(saleId: string) {
    const doc = await sales().doc(saleId).get();
    if (!doc.exists) throw new AppError(404, 'Sale not found');
    const data = doc.data() as {
      receiptNumber: string;
      subtotalCents: number;
      discountCents: number;
      taxCents: number;
      totalCents: number;
      paymentMethod: PaymentMethod;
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
      couponId: string | null;
      couponCode: string | null;
      couponDiscountCents: number;
      orderType: OrderType;
      kitchenStatus: KitchenStatus;
      isVoided: boolean;
      createdAt: Timestamp;
    };
    const [itemsSnap, paymentsSnap, taxSnap, settingsSnap] = await Promise.all([
      sales().doc(saleId).collection('items').orderBy('createdAt', 'asc').get(),
      sales().doc(saleId).collection('payments').orderBy('createdAt', 'asc').get(),
      taxCollected().where('saleId', '==', saleId).get(),
      settingsRef().get(),
    ]);

    const taxesCollected: Array<{
      taxRateId: string;
      taxableAmount: number;
      taxAmount: number;
      taxRate: TaxRateData | null;
    }> = [];
    const taxRateIds = Array.from(
      new Set(taxSnap.docs.map((d) => (d.data() as { taxRateId: string }).taxRateId))
    );
    const taxRateDocs =
      taxRateIds.length > 0
        ? await taxRatesCol().firestore.getAll(...taxRateIds.map((id) => taxRatesCol().doc(id)))
        : [];
    const taxRateMap = new Map<string, TaxRateData>();
    taxRateDocs.forEach((s) => {
      if (s.exists) {
        const d = s.data() as {
          name: string;
          code: string | null;
          rate: number;
          type: string;
          isCompounding: boolean;
          computeOrder: number;
        };
        taxRateMap.set(s.id, {
          id: s.id,
          name: d.name,
          code: d.code,
          rate: d.rate,
          type: d.type,
          isCompounding: d.isCompounding,
          computeOrder: d.computeOrder,
        });
      }
    });
    for (const td of taxSnap.docs) {
      const tdata = td.data() as {
        taxRateId: string;
        taxableAmountCents: number;
        taxAmountCents: number;
      };
      taxesCollected.push({
        taxRateId: tdata.taxRateId,
        taxableAmount: fromCents(tdata.taxableAmountCents),
        taxAmount: fromCents(tdata.taxAmountCents),
        taxRate: taxRateMap.get(tdata.taxRateId) ?? null,
      });
    }
    taxesCollected.sort(
      (a, b) => (a.taxRate?.computeOrder ?? 0) - (b.taxRate?.computeOrder ?? 0)
    );

    const sale = {
      id: doc.id,
      receiptNumber: data.receiptNumber,
      subtotal: fromCents(data.subtotalCents),
      discount: fromCents(data.discountCents),
      tax: fromCents(data.taxCents),
      total: fromCents(data.totalCents),
      paymentMethod: data.paymentMethod,
      amountPaid: fromCents(data.amountPaidCents),
      change: fromCents(data.changeCents),
      sessionId: data.sessionId,
      session: data.sessionId ? { sessionNumber: data.sessionNumber } : null,
      userId: data.userId,
      user: { name: data.userName },
      customerId: data.customerId,
      customer: data.customerId
        ? { id: data.customerId, name: data.customerName, phone: data.customerPhone }
        : null,
      notes: data.notes,
      couponId: data.couponId,
      couponCode: data.couponCode,
      couponDiscount: fromCents(data.couponDiscountCents),
      orderType: data.orderType,
      kitchenStatus: data.kitchenStatus,
      isVoided: data.isVoided,
      createdAt: data.createdAt.toDate(),
      items: itemsSnap.docs.map((d) => {
        const idata = d.data() as {
          productId: string;
          productName: string;
          productSku: string | null;
          quantity: number;
          unitPriceCents: number;
          totalCents: number;
          modifiers: unknown[] | null;
        };
        return {
          id: d.id,
          productId: idata.productId,
          productName: idata.productName,
          productSku: idata.productSku,
          quantity: idata.quantity,
          unitPrice: fromCents(idata.unitPriceCents),
          total: fromCents(idata.totalCents),
          modifiers: idata.modifiers,
          product: {
            id: idata.productId,
            name: idata.productName,
            sku: idata.productSku,
          },
        };
      }),
      payments: paymentsSnap.docs.map((d) => {
        const pdata = d.data() as {
          paymentMethod: PaymentMethod;
          amountCents: number;
          amountTenderedCents: number | null;
          changeCents: number;
          reference: string | null;
        };
        return {
          id: d.id,
          paymentMethod: pdata.paymentMethod,
          amount: fromCents(pdata.amountCents),
          amountTendered:
            pdata.amountTenderedCents !== null ? fromCents(pdata.amountTenderedCents) : null,
          change: fromCents(pdata.changeCents),
          reference: pdata.reference,
        };
      }),
      taxesCollected,
    };

    let store = settingsSnap.exists ? (settingsSnap.data() as Record<string, unknown>) : null;

    // Per-branch receipt identity: overlay the sale's branch identity (name /
    // address / phone / logo / header / footer) over the central store settings.
    // Uses the sale's stored branchId, so reprints of history stay correct
    // regardless of the printing user's current active branch.
    const branchConfig = await branchService.getConfig();
    const saleBranchId = (data as { branchId?: string }).branchId;
    if (branchConfig.identityMode === 'PER_BRANCH' && store && saleBranchId) {
      const branchSnap = await getTenantRoot().collection('branches').doc(saleBranchId).get();
      if (branchSnap.exists) {
        const b = branchSnap.data() as Record<string, unknown>;
        const overlay = (key: string) => (b[key] != null ? b[key] : store![key]);
        store = {
          ...store,
          name: overlay('name'),
          address: overlay('address'),
          phone: overlay('phone'),
          email: overlay('email'),
          logo: overlay('logo'),
          receiptHeader: overlay('receiptHeader'),
          receiptFooter: overlay('receiptFooter'),
        };
      }
    }

    return { sale, store };
  },
};
