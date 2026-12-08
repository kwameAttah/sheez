import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';
import { cleanBranchIds } from '../lib/branch-menu.js';
import { AppError } from '../middleware/errorHandler.js';
import { posService } from './pos.service.js';
import { settingsService } from './settings.service.js';
import { branchPosSettingsService } from './branch-pos-settings.service.js';
import { salesService } from './sales.service.js';
import { customerService } from './customer.service.js';

function products() {
  return getTenantRoot().collection('products');
}
function categories() {
  return getTenantRoot().collection('categories');
}
function customers() {
  return getTenantRoot().collection('customers');
}
function coupons() {
  return getTenantRoot().collection('coupons');
}
function taxRates() {
  return getTenantRoot().collection('tax_rates');
}
function sales() {
  return getTenantRoot().collection('sales');
}

interface ProductDoc {
  name: string;
  sku: string | null;
  barcode: string | null;
  description: string | null;
  costPriceCents: number;
  sellingPriceCents: number;
  quantity: number;
  minStock: number;
  categoryId: string | null;
  categoryName: string | null;
  categoryColor: string | null;
  image: string | null;
  isActive: boolean;
  trackStock?: boolean;
  updatedAt: Timestamp;
}

interface CategoryDoc {
  name: string;
  description: string | null;
  color: string | null;
  sortOrder: number;
  isActive: boolean;
  updatedAt: Timestamp;
}

interface CustomerDoc {
  name: string;
  phone: string;
  email: string | null;
  defaultAddress: string | null;
  landmark: string | null;
  notes: string | null;
  totalOrders: number;
  totalSpentCents: number;
  lastOrderAt: Timestamp | null;
  tierId: string | null;
  tierName: string | null;
  tierColor: string | null;
  updatedAt: Timestamp;
}

interface CouponDoc {
  code: string;
  name: string;
  description: string | null;
  type: string;
  status: string;
  valueCents: number;
  maxDiscountCapCents: number | null;
  freeItemProductId: string | null;
  freeItemProductName: string | null;
  freeItemQuantity: number;
  startDate: Timestamp;
  endDate: Timestamp | null;
  maxRedemptions: number | null;
  currentRedemptions: number;
  maxPerCustomer: number | null;
  maxPerPhone: number | null;
  maxPerOrder: number;
  audienceType: string;
  minSpendCents: number | null;
  minQuantity: number | null;
  eligibleProductIds: string[];
  excludedProductIds: string[];
  eligibleCategoryIds: string[];
  excludedCategoryIds: string[];
  channel: string;
  appliesTo: string;
  isStackable: boolean;
  updatedAt: Timestamp;
}

interface TaxRateDoc {
  name: string;
  code: string | null;
  type: string;
  rate: number;
  appliesToAll: boolean;
  isActive: boolean;
  computeOrder: number;
  updatedAt: Timestamp;
}

function shapeProduct(id: string, data: ProductDoc) {
  return {
    id,
    name: data.name,
    sku: data.sku,
    barcode: data.barcode,
    description: data.description,
    costPrice: fromCents(data.costPriceCents),
    sellingPrice: fromCents(data.sellingPriceCents),
    quantity: data.quantity,
    minStock: data.minStock,
    categoryId: data.categoryId,
    categoryName: data.categoryName,
    categoryColor: data.categoryColor,
    image: data.image,
    trackStock: data.trackStock ?? true,
    updatedAt: data.updatedAt.toDate(),
  };
}

async function shapeCategory(id: string, data: CategoryDoc) {
  const productCount = (
    await products().where('categoryId', '==', id).count().get()
  ).data().count;
  return {
    id,
    name: data.name,
    description: data.description,
    color: data.color,
    sortOrder: data.sortOrder,
    // The till's offline cache needs both to draw the same menu it draws online.
    group: (data as { group?: string | null }).group ?? null,
    branchIds: cleanBranchIds((data as { branchIds?: unknown }).branchIds),
    productCount,
    updatedAt: data.updatedAt.toDate(),
  };
}

function shapeCustomer(id: string, data: CustomerDoc) {
  return {
    id,
    name: data.name,
    phone: data.phone,
    email: data.email,
    defaultAddress: data.defaultAddress,
    landmark: data.landmark,
    notes: data.notes,
    totalOrders: data.totalOrders,
    totalSpent: fromCents(data.totalSpentCents),
    lastOrderAt: data.lastOrderAt?.toDate() ?? null,
    tierId: data.tierId,
    tierName: data.tierName,
    tierColor: data.tierColor,
    updatedAt: data.updatedAt.toDate(),
  };
}

function shapeCoupon(id: string, data: CouponDoc) {
  return {
    id,
    code: data.code,
    name: data.name,
    description: data.description,
    type: data.type,
    status: data.status,
    value: data.type === 'PERCENTAGE' ? data.valueCents / 100 : fromCents(data.valueCents),
    maxDiscountCap:
      data.maxDiscountCapCents !== null ? fromCents(data.maxDiscountCapCents) : null,
    freeItemProductId: data.freeItemProductId,
    freeItemProductName: data.freeItemProductName,
    freeItemQuantity: data.freeItemQuantity,
    startDate: data.startDate.toDate(),
    endDate: data.endDate?.toDate() ?? null,
    maxRedemptions: data.maxRedemptions,
    currentRedemptions: data.currentRedemptions,
    maxPerCustomer: data.maxPerCustomer,
    maxPerPhone: data.maxPerPhone,
    maxPerOrder: data.maxPerOrder,
    audienceType: data.audienceType,
    minSpend: data.minSpendCents !== null ? fromCents(data.minSpendCents) : null,
    minQuantity: data.minQuantity,
    eligibleProductIds: data.eligibleProductIds,
    excludedProductIds: data.excludedProductIds,
    eligibleCategoryIds: data.eligibleCategoryIds,
    excludedCategoryIds: data.excludedCategoryIds,
    channel: data.channel,
    appliesTo: data.appliesTo,
    isStackable: data.isStackable,
    updatedAt: data.updatedAt.toDate(),
  };
}

function shapeTaxRate(id: string, data: TaxRateDoc) {
  return {
    id,
    name: data.name,
    code: data.code,
    type: data.type,
    rate: data.rate,
    appliesToAll: data.appliesToAll,
    isActive: data.isActive,
    computeOrder: data.computeOrder,
    updatedAt: data.updatedAt.toDate(),
  };
}

export const syncService = {
  async getInitialSyncData() {
    const [productSnap, categorySnap, customerSnap, couponSnap, settings, taxSnap] =
      await Promise.all([
        products().where('isActive', '==', true).get(),
        categories().where('isActive', '==', true).get(),
        customers().get(),
        coupons().where('status', '==', 'ACTIVE').get(),
        settingsService.get().then((st) => branchPosSettingsService.forActiveBranch(st)),
        taxRates().where('isActive', '==', true).where('appliesToAll', '==', true).get(),
      ]);

    const productsList = productSnap.docs.map((d) => shapeProduct(d.id, d.data() as ProductDoc));
    const categoriesList = await Promise.all(
      categorySnap.docs.map((d) => shapeCategory(d.id, d.data() as CategoryDoc))
    );
    const customersList = customerSnap.docs.map((d) => shapeCustomer(d.id, d.data() as CustomerDoc));
    const couponsList = couponSnap.docs.map((d) => shapeCoupon(d.id, d.data() as CouponDoc));
    const taxRatesList = taxSnap.docs
      .map((d) => shapeTaxRate(d.id, d.data() as TaxRateDoc))
      .sort((a, b) => a.computeOrder - b.computeOrder);

    return {
      products: productsList,
      categories: categoriesList,
      customers: customersList,
      coupons: couponsList,
      settings: settings
        ? [{ key: 'store', value: JSON.stringify(settings), updatedAt: settings.updatedAt }]
        : [],
      taxRates: taxRatesList,
      serverTime: new Date().toISOString(),
    };
  },

  async getDeltaChanges(since: Date) {
    const sinceTs = Timestamp.fromDate(since);
    const [
      productSnap,
      categorySnap,
      customerSnap,
      couponSnap,
      settings,
      taxSnap,
      customerDeletions,
    ] = await Promise.all([
      products().where('updatedAt', '>=', sinceTs).get(),
      categories().where('updatedAt', '>=', sinceTs).get(),
      customers().where('updatedAt', '>=', sinceTs).get(),
      coupons().where('updatedAt', '>=', sinceTs).get(),
      settingsService.get().then((st) => branchPosSettingsService.forActiveBranch(st)),
      taxRates().where('isActive', '==', true).where('appliesToAll', '==', true).get(),
      // Soft-deleted customers leave the collection entirely, so the upsert
      // query above can't report them — the trash is the tombstone log.
      customerService.deletedIdsSince(since),
    ]);

    const productUpserts: ReturnType<typeof shapeProduct>[] = [];
    const productDeletions: string[] = [];
    for (const d of productSnap.docs) {
      const data = d.data() as ProductDoc;
      if (data.isActive) productUpserts.push(shapeProduct(d.id, data));
      else productDeletions.push(d.id);
    }

    const categoryUpserts: Awaited<ReturnType<typeof shapeCategory>>[] = [];
    const categoryDeletions: string[] = [];
    for (const d of categorySnap.docs) {
      const data = d.data() as CategoryDoc;
      if (data.isActive) categoryUpserts.push(await shapeCategory(d.id, data));
      else categoryDeletions.push(d.id);
    }

    const customerUpserts = customerSnap.docs.map((d) =>
      shapeCustomer(d.id, d.data() as CustomerDoc)
    );

    const couponUpserts: ReturnType<typeof shapeCoupon>[] = [];
    const couponDeletions: string[] = [];
    for (const d of couponSnap.docs) {
      const data = d.data() as CouponDoc;
      if (data.status === 'ACTIVE') couponUpserts.push(shapeCoupon(d.id, data));
      else couponDeletions.push(d.id);
    }

    const taxRatesList = taxSnap.docs
      .map((d) => shapeTaxRate(d.id, d.data() as TaxRateDoc))
      .sort((a, b) => a.computeOrder - b.computeOrder);

    const settingsChanged =
      settings && settings.updatedAt.getTime() >= since.getTime()
        ? [{ key: 'store', value: JSON.stringify(settings), updatedAt: settings.updatedAt }]
        : null;

    return {
      products: { upserts: productUpserts, deletions: productDeletions },
      categories: { upserts: categoryUpserts, deletions: categoryDeletions },
      customers: { upserts: customerUpserts, deletions: customerDeletions },
      coupons: { upserts: couponUpserts, deletions: couponDeletions },
      settings: settingsChanged,
      taxRates: taxRatesList,
      serverTime: new Date().toISOString(),
    };
  },

  async processPushMutation(
    mutation: { idempotencyKey: string; type: string; payload: Record<string, unknown> },
    userId: string
  ) {
    const { idempotencyKey, type, payload } = mutation;

    switch (type) {
      case 'CREATE_SALE': {
        // Idempotency key embedded in notes so repeated pushes don't create duplicates.
        const syncTag = `[SYNC:${idempotencyKey}]`;
        const existing = await sales().where('notes', '>=', syncTag).where('notes', '<', syncTag + '~').limit(1).get();
        if (!existing.empty) return existing.docs[0].data();

        const notes = payload.notes ? `${syncTag} ${payload.notes}` : syncTag;
        const session = await posService.getOpenSession();
        return posService.createSale({
          ...(payload as Record<string, unknown>),
          notes,
          userId,
          sessionId: session?.id,
        } as Parameters<typeof posService.createSale>[0]);
      }
      case 'CREATE_CUSTOMER': {
        const ref = customers().doc();
        const now = FieldValue.serverTimestamp();
        const phone = String(payload.phone ?? '');
        const phoneNormalized = phone.replace(/[\s\-]/g, '');
        await ref.set({
          name: payload.name ?? '',
          nameLower: String(payload.name ?? '').toLowerCase(),
          phone,
          phoneNormalized,
          email: payload.email ?? null,
          emailLower: payload.email ? String(payload.email).toLowerCase() : null,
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
        const after = await ref.get();
        return { id: ref.id, ...(after.data() as Record<string, unknown>) };
      }
      case 'UPDATE_CUSTOMER': {
        const id = String(payload.id);
        const ref = customers().doc(id);
        const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
        if (payload.name !== undefined) {
          patch.name = payload.name;
          patch.nameLower = String(payload.name ?? '').toLowerCase();
        }
        if (payload.phone !== undefined) {
          patch.phone = payload.phone;
          patch.phoneNormalized = String(payload.phone ?? '').replace(/[\s\-]/g, '');
        }
        if (payload.email !== undefined) {
          patch.email = payload.email ?? null;
          patch.emailLower = payload.email ? String(payload.email).toLowerCase() : null;
        }
        await ref.update(patch);
        const after = await ref.get();
        return { id, ...(after.data() as Record<string, unknown>) };
      }
      case 'VOID_SALE': {
        let saleId = payload.saleId ? String(payload.saleId) : undefined;
        // An offline-created sale isn't on the server under its local id — find
        // the real doc via the CREATE_SALE sync tag (the outbox is FIFO, so the
        // create is processed before this void).
        if (!saleId && payload.createIdempotencyKey) {
          const tag = `[SYNC:${String(payload.createIdempotencyKey)}]`;
          const found = await sales()
            .where('notes', '>=', tag)
            .where('notes', '<', tag + '~')
            .limit(1)
            .get();
          if (found.empty) {
            throw new AppError(409, 'Sale not synced yet; will retry');
          }
          saleId = found.docs[0].id;
        }
        if (!saleId) {
          throw new AppError(400, 'VOID_SALE requires saleId or createIdempotencyKey');
        }
        // Idempotent: a replayed void on an already-voided sale is a no-op.
        const snap = await sales().doc(saleId).get();
        if (snap.exists && (snap.data() as { isVoided?: boolean }).isVoided) {
          return { id: saleId, ...(snap.data() as Record<string, unknown>) };
        }
        return salesService.void(saleId, userId, String(payload.reason ?? ''));
      }
      default:
        throw new AppError(400, `Unknown mutation type: ${type}`);
    }
  },
};
