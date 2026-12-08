import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { StockAdjustmentType } from '../constants/enums.js';
import { getTenantRoot, getBranchId, getBranchIds, hasAllBranches } from '../lib/tenant-context.js';
import { fromCents, toCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';
import {
  getStockMode,
  productStockRef,
  productStockCollection,
  productTracksStock,
} from './stock-mode.js';
import { branchService } from './branch.service.js';
import { settingsService } from './settings.service.js';

export interface CreateAdjustmentInput {
  productId: string;
  type: StockAdjustmentType;
  quantity: number;
  reason?: string;
  reference?: string;
  /** What one unit cost (decimal cedis), for a receipt; stored as unitCostCents. */
  unitCost?: number;
  userId: string;
}

export interface AdjustmentListParams {
  productId?: string;
  type?: StockAdjustmentType;
  startDate?: Date;
  endDate?: Date;
  page?: number;
  limit?: number;
}

interface AdjustmentDoc {
  type: StockAdjustmentType;
  quantity: number;
  previousQty: number;
  newQty: number;
  reason: string | null;
  reference: string | null;
  productId: string;
  productName: string;
  productSku: string | null;
  userId: string;
  createdAt: Timestamp;
}

function products() {
  return getTenantRoot().collection('products');
}
function adjustments() {
  return getTenantRoot().collection('stock_adjustments');
}
function categories() {
  return getTenantRoot().collection('categories');
}
function users() {
  return getTenantRoot().collection('users');
}

async function userSnapshot(userId: string | null) {
  if (!userId) return null;
  const doc = await users().doc(userId).get();
  if (!doc.exists) return null;
  return { id: doc.id, name: (doc.data() as { name: string }).name };
}

export const stockService = {
  async getStockLevels(params?: { categoryId?: string; lowStockOnly?: boolean }) {
    let q: FirebaseFirestore.Query = products().where('isActive', '==', true);
    if (params?.categoryId) q = q.where('categoryId', '==', params.categoryId);
    const snap = await q.get();
    const stockTrackingEnabled = await settingsService.isStockTrackingEnabled();

    // PER_BRANCH: quantity/minStock come from the active branch's stock docs,
    // joined onto the shared product catalog. SHARED: read straight off products.
    const mode = await getStockMode();
    let branchStock: Map<string, { quantity: number; minStock: number }> | null = null;
    if (mode === 'PER_BRANCH') {
      branchStock = new Map();
      const ssnap = await productStockCollection().where('branchId', '==', getBranchId()).get();
      for (const d of ssnap.docs) {
        const sd = d.data() as { productId: string; quantity?: number; minStock?: number };
        branchStock.set(sd.productId, { quantity: sd.quantity ?? 0, minStock: sd.minStock ?? 0 });
      }
    }

    let result = snap.docs.map((d) => {
      const data = d.data() as {
        name: string;
        sku: string | null;
        quantity: number;
        minStock: number;
        costPriceCents: number;
        sellingPriceCents: number;
        categoryId: string | null;
        categoryName: string | null;
        categoryColor: string | null;
        trackStock?: boolean;
      };
      const tracked = productTracksStock(stockTrackingEnabled, data);
      const stock = branchStock
        ? branchStock.get(d.id) ?? { quantity: 0, minStock: data.minStock }
        : { quantity: data.quantity, minStock: data.minStock };
      return {
        id: d.id,
        name: data.name,
        sku: data.sku,
        quantity: stock.quantity,
        minStock: stock.minStock,
        costPrice: fromCents(data.costPriceCents),
        sellingPrice: fromCents(data.sellingPriceCents),
        category: data.categoryId
          ? { id: data.categoryId, name: data.categoryName, color: data.categoryColor }
          : null,
        trackStock: data.trackStock ?? true,
        isLowStock: tracked && stock.quantity <= stock.minStock,
        stockValue: fromCents(data.costPriceCents) * stock.quantity,
      };
    });
    result.sort((a, b) => a.name.localeCompare(b.name));
    if (params?.lowStockOnly) result = result.filter((p) => p.isLowStock);
    const totalValue = result.reduce((sum, p) => sum + p.stockValue, 0);
    return {
      products: result,
      summary: {
        totalProducts: result.length,
        totalValue,
        lowStockCount: result.filter((p) => p.isLowStock).length,
      },
    };
  },

  async getAdjustments(params: AdjustmentListParams = {}) {
    const { productId, type, startDate, endDate, page = 1, limit = 50 } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = adjustments();
    if (productId) q = q.where('productId', '==', productId);
    if (type) q = q.where('type', '==', type);
    if (startDate) q = q.where('createdAt', '>=', Timestamp.fromDate(startDate));
    if (endDate) q = q.where('createdAt', '<=', Timestamp.fromDate(endDate));

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('createdAt', 'desc').offset(skip).limit(limit).get();

    const enriched = await Promise.all(
      docsSnap.docs.map(async (d) => {
        const data = d.data() as AdjustmentDoc;
        const user = await userSnapshot(data.userId);
        return {
          id: d.id,
          type: data.type,
          quantity: data.quantity,
          previousQty: data.previousQty,
          newQty: data.newQty,
          reason: data.reason,
          reference: data.reference,
          productId: data.productId,
          product: { id: data.productId, name: data.productName, sku: data.productSku },
          userId: data.userId,
          user,
          createdAt: data.createdAt.toDate(),
        };
      })
    );
    return {
      data: enriched,
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async createAdjustment(input: CreateAdjustmentInput) {
    const mode = await getStockMode();
    const stockTrackingEnabled = await settingsService.isStockTrackingEnabled();
    const branchId = getBranchId();
    const productRef = products().doc(input.productId);
    const stockRef = mode === 'PER_BRANCH' ? productStockRef(input.productId, branchId) : productRef;
    const adjustmentRef = adjustments().doc();
    const isAdding = [
      StockAdjustmentType.PURCHASE,
      StockAdjustmentType.RETURN,
    ].includes(input.type);
    const delta = isAdding ? Math.abs(input.quantity) : -Math.abs(input.quantity);

    const result = await productRef.firestore.runTransaction(async (t) => {
      // Always read the product for catalog fields (name/sku). In PER_BRANCH the
      // quantity lives on the branch stock doc; in SHARED it's on the product.
      const snap = await t.get(productRef);
      if (!snap.exists) throw new AppError(404, 'Product not found');
      const cur = snap.data() as {
        quantity: number;
        name: string;
        sku: string | null;
        trackStock?: boolean;
      };
      // Manual stock movements are meaningless when the item isn't tracked.
      if (!productTracksStock(stockTrackingEnabled, cur)) {
        throw new AppError(400, 'Stock tracking is off for this product');
      }

      let prevQty = cur.quantity;
      if (mode === 'PER_BRANCH') {
        const stockSnap = await t.get(stockRef);
        prevQty = stockSnap.exists ? (stockSnap.data() as { quantity?: number }).quantity ?? 0 : 0;
      }
      const newQty = prevQty + delta;
      if (newQty < 0) throw new AppError(400, 'Stock cannot go below zero');

      if (mode === 'PER_BRANCH') {
        t.set(
          stockRef,
          {
            branchId,
            productId: input.productId,
            quantity: newQty,
            updatedAt: FieldValue.serverTimestamp(),
          },
          { merge: true },
        );
      } else {
        t.update(productRef, {
          quantity: newQty,
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      t.set(adjustmentRef, {
        type: input.type,
        branchId,
        quantity: delta,
        previousQty: prevQty,
        newQty,
        reason: input.reason ?? null,
        reference: input.reference ?? null,
        productId: input.productId,
        productName: cur.name,
        productSku: cur.sku ?? null,
        userId: input.userId,
        ...(input.unitCost !== undefined ? { unitCostCents: toCents(input.unitCost) } : {}),
        createdAt: FieldValue.serverTimestamp(),
      });
      return { previousQty: prevQty, newQty, productName: cur.name, productSku: cur.sku };
    });

    const user = await userSnapshot(input.userId);
    return {
      id: adjustmentRef.id,
      type: input.type,
      quantity: delta,
      previousQty: result.previousQty,
      newQty: result.newQty,
      reason: input.reason ?? null,
      reference: input.reference ?? null,
      productId: input.productId,
      product: { id: input.productId, name: result.productName, sku: result.productSku },
      userId: input.userId,
      user,
      createdAt: new Date(),
    };
  },

  /**
   * Move stock of one product from one branch to another (PER_BRANCH only).
   * Atomic: decrements the source branch, increments the destination, and writes
   * a paired TRANSFER_OUT / TRANSFER_IN adjustment sharing one reference.
   */
  async transferStock(input: {
    productId: string;
    fromBranchId: string;
    toBranchId: string;
    quantity: number;
    reason?: string;
    userId: string;
  }) {
    if ((await getStockMode()) !== 'PER_BRANCH') {
      throw new AppError(400, 'Stock transfers require per-branch stock mode');
    }
    const stockTrackingEnabled = await settingsService.isStockTrackingEnabled();
    if (input.fromBranchId === input.toBranchId) {
      throw new AppError(400, 'Source and destination branches must differ');
    }
    if (!Number.isFinite(input.quantity) || input.quantity <= 0) {
      throw new AppError(400, 'Transfer quantity must be greater than zero');
    }
    // The caller must be able to reach both branches.
    if (!hasAllBranches()) {
      const ids = new Set(getBranchIds());
      if (!ids.has(input.fromBranchId) || !ids.has(input.toBranchId)) {
        throw new AppError(403, 'You do not have access to both branches');
      }
    }
    const [fromBranch, toBranch] = await Promise.all([
      branchService.getActive(input.fromBranchId),
      branchService.getActive(input.toBranchId),
    ]);
    if (!fromBranch || !toBranch) throw new AppError(400, 'Both branches must exist and be active');

    const productRef = products().doc(input.productId);
    const fromRef = productStockRef(input.productId, input.fromBranchId);
    const toRef = productStockRef(input.productId, input.toBranchId);
    const reference = `TRF-${Date.now()}`;
    const qty = Math.abs(input.quantity);

    const result = await productRef.firestore.runTransaction(async (t) => {
      const [prodSnap, fromSnap, toSnap] = await Promise.all([
        t.get(productRef),
        t.get(fromRef),
        t.get(toRef),
      ]);
      if (!prodSnap.exists) throw new AppError(404, 'Product not found');
      const prod = prodSnap.data() as { name: string; sku: string | null; trackStock?: boolean };
      if (!productTracksStock(stockTrackingEnabled, prod)) {
        throw new AppError(400, 'Stock tracking is off for this product');
      }
      const fromQty = fromSnap.exists ? (fromSnap.data() as { quantity?: number }).quantity ?? 0 : 0;
      const toQty = toSnap.exists ? (toSnap.data() as { quantity?: number }).quantity ?? 0 : 0;
      if (fromQty < qty) {
        throw new AppError(400, `Insufficient stock at ${fromBranch.name} for ${prod.name}`);
      }
      const newFrom = fromQty - qty;
      const newTo = toQty + qty;
      const now = FieldValue.serverTimestamp();

      t.set(fromRef, { branchId: input.fromBranchId, productId: input.productId, quantity: newFrom, updatedAt: now }, { merge: true });
      t.set(toRef, { branchId: input.toBranchId, productId: input.productId, quantity: newTo, updatedAt: now }, { merge: true });

      const base = {
        reference,
        productId: input.productId,
        productName: prod.name,
        productSku: prod.sku ?? null,
        userId: input.userId,
        createdAt: now,
      };
      t.set(adjustments().doc(), {
        ...base,
        type: StockAdjustmentType.TRANSFER_OUT,
        branchId: input.fromBranchId,
        quantity: -qty,
        previousQty: fromQty,
        newQty: newFrom,
        reason: input.reason ?? `Transfer to ${toBranch.name}`,
      });
      t.set(adjustments().doc(), {
        ...base,
        type: StockAdjustmentType.TRANSFER_IN,
        branchId: input.toBranchId,
        quantity: qty,
        previousQty: toQty,
        newQty: newTo,
        reason: input.reason ?? `Transfer from ${fromBranch.name}`,
      });
      return { newFrom, newTo, productName: prod.name };
    });

    return {
      reference,
      productId: input.productId,
      productName: result.productName,
      fromBranch: { id: fromBranch.id, name: fromBranch.name, newQuantity: result.newFrom },
      toBranch: { id: toBranch.id, name: toBranch.name, newQuantity: result.newTo },
      quantity: qty,
    };
  },
};
// Categories ref kept for parity with the Prisma version even though unused
// here — future "stock by category" methods can use it.
void categories;
