import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot, getBranchId } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';
import { productStockRef, productTracksStock } from './stock-mode.js';
import { branchService } from './branch.service.js';
import { settingsService } from './settings.service.js';

export interface CreateProductInput {
  name: string;
  sku?: string;
  barcode?: string;
  description?: string;
  costPrice?: number;
  sellingPrice: number;
  quantity?: number;
  minStock?: number;
  categoryId?: string;
  image?: string;
  giftOnly?: boolean;
  privateOnly?: boolean;
  trackStock?: boolean;
}

export interface UpdateProductInput {
  name?: string;
  sku?: string;
  barcode?: string;
  description?: string;
  costPrice?: number;
  sellingPrice?: number;
  quantity?: number;
  minStock?: number;
  categoryId?: string;
  image?: string;
  isActive?: boolean;
  giftOnly?: boolean;
  privateOnly?: boolean;
  trackStock?: boolean;
}

export interface ProductListParams {
  search?: string;
  categoryId?: string;
  isActive?: boolean | null;
  giftOnly?: boolean;
  /** Filter to link-only (`privateOnly`) products — the daily-menu dish catalog. */
  privateOnly?: boolean;
  lowStock?: boolean;
  page?: number;
  limit?: number;
}

interface ProductDoc {
  name: string;
  nameLower: string;
  sku: string | null;
  skuLower: string | null;
  barcode: string | null;
  barcodeLower: string | null;
  description: string | null;
  costPriceCents: number;
  sellingPriceCents: number;
  quantity: number;
  minStock: number;
  categoryId: string | null;
  categoryName: string | null;
  categoryColor: string | null;
  isActive: boolean;
  giftOnly: boolean;
  // Excluded from the public storefront menu; still shown in private (link-only)
  // pre-order menus and whitelisted daily menus. Absent ⇒ false. Filtered on the
  // public path in buildCategorizedMenu (no Firestore where-filter).
  privateOnly: boolean;
  // When false, this product's stock is not tracked (no decrement on sale, never
  // blocked at 0, hidden from low-stock). Absent ⇒ true. Gated by the tenant-wide
  // settings.stockTrackingEnabled master switch — see productTracksStock().
  trackStock: boolean;
  image: string | null;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function products() {
  return getTenantRoot().collection('products');
}

function categories() {
  return getTenantRoot().collection('categories');
}

function lower(value: string | null | undefined): string | null {
  return value ? value.toLowerCase() : null;
}

function toDto(id: string, data: ProductDoc) {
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
    isActive: data.isActive,
    giftOnly: data.giftOnly,
    privateOnly: data.privateOnly ?? false,
    trackStock: data.trackStock ?? true,
    image: data.image,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    category: data.categoryId
      ? { id: data.categoryId, name: data.categoryName, color: data.categoryColor }
      : null,
  };
}

/**
 * Overlay the ACTIVE branch's per-branch stock onto product DTOs when the tenant
 * runs PER_BRANCH stock. The product doc's `quantity` is only a seed in that
 * mode — live stock lives in `product_stock/{branchId}__{productId}`. No-op (and
 * zero extra reads) for SHARED / single-location tenants, so their behaviour is
 * byte-identical to before.
 */
type ProductDto = ReturnType<typeof toDto>;
async function applyBranchStock(dtos: ProductDto[]): Promise<ProductDto[]> {
  if (dtos.length === 0) return dtos;
  const cfg = await branchService.getConfig();
  if (!cfg.multiBranchEnabled || cfg.stockMode !== 'PER_BRANCH') return dtos;

  const branchId = getBranchId();
  const refs = dtos.map((d) => productStockRef(d.id, branchId));
  const snaps = await getTenantRoot().firestore.getAll(...refs);
  return dtos.map((d, i) => {
    const snap = snaps[i];
    const qty = snap.exists ? (snap.data() as { quantity?: number }).quantity ?? 0 : 0;
    return { ...d, quantity: qty };
  });
}

async function loadCategorySnapshot(categoryId: string | null | undefined) {
  if (!categoryId) return { categoryName: null, categoryColor: null };
  const snap = await categories().doc(categoryId).get();
  if (!snap.exists) {
    return { categoryName: null, categoryColor: null };
  }
  const data = snap.data() as { name: string; color: string | null };
  return { categoryName: data.name, categoryColor: data.color ?? null };
}

async function ensureUniqueSku(sku: string, excludeId?: string) {
  const snap = await products().where('sku', '==', sku).limit(2).get();
  for (const doc of snap.docs) {
    if (doc.id !== excludeId) {
      throw new AppError(409, 'SKU already exists');
    }
  }
}

async function ensureUniqueBarcode(barcode: string, excludeId?: string) {
  const snap = await products().where('barcode', '==', barcode).limit(2).get();
  for (const doc of snap.docs) {
    if (doc.id !== excludeId) {
      throw new AppError(409, 'Barcode already exists');
    }
  }
}

/**
 * Run a prefix-match search across name/sku/barcode. Firestore can't OR across
 * fields in one query, so we fan out to 3 queries and merge by id.
 *
 * Limitation: this is prefix-only ("coca" matches "coca cola" but not "the coca").
 * Phase 3 may upgrade to a tokenized `searchTokens` field if substring search is
 * needed.
 */
async function searchByPrefix(term: string, limit: number) {
  const lowered = term.toLowerCase();
  const end = lowered + '';
  const fields = ['nameLower', 'skuLower', 'barcodeLower'] as const;
  const merged = new Map<string, FirebaseFirestore.QueryDocumentSnapshot>();
  await Promise.all(
    fields.map(async (field) => {
      const snap = await products()
        .where(field, '>=', lowered)
        .where(field, '<=', end)
        .limit(limit)
        .get();
      for (const d of snap.docs) merged.set(d.id, d);
    })
  );
  return Array.from(merged.values());
}

export const productService = {
  async list(params: ProductListParams = {}) {
    const { search, categoryId, isActive, giftOnly, privateOnly, lowStock, page = 1, limit = 50 } = params;
    const skip = (page - 1) * limit;

    // privateOnly filter (the daily-menu dish catalog). A single-field equality
    // query is auto-indexed; sort/paginate in memory to avoid a composite index
    // with nameLower (the dish pool is small — dozens, not thousands).
    if (privateOnly !== undefined) {
      const snap = await products().where('privateOnly', '==', privateOnly).get();
      let rows = snap.docs.map((d) => ({ id: d.id, data: d.data() as ProductDoc }));
      if (categoryId) rows = rows.filter((r) => r.data.categoryId === categoryId);
      if (isActive === null) {
        // no filter
      } else if (isActive !== undefined) {
        rows = rows.filter((r) => r.data.isActive === isActive);
      } else {
        rows = rows.filter((r) => r.data.isActive);
      }
      if (giftOnly !== undefined) rows = rows.filter((r) => r.data.giftOnly === giftOnly);
      if (search) {
        const s = search.toLowerCase();
        rows = rows.filter(
          (r) =>
            r.data.nameLower.startsWith(s) ||
            (r.data.skuLower?.startsWith(s) ?? false)
        );
      }
      rows.sort((a, b) => a.data.name.localeCompare(b.data.name));
      const total = rows.length;
      const paged = rows.slice(skip, skip + limit);
      return {
        data: await applyBranchStock(paged.map((r) => toDto(r.id, r.data))),
        pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
      };
    }

    // The lowStock filter compares two fields (quantity <= minStock) which
    // Firestore can't express in a single query. We read all candidate docs
    // and filter in memory. This stays bounded by `isActive` + (optionally)
    // `categoryId`. Phase 3 will replace this with a maintained `isLowStock`
    // boolean updated by a trigger.
    if (lowStock) {
      let q: FirebaseFirestore.Query = products().where('isActive', '==', true);
      if (categoryId) q = q.where('categoryId', '==', categoryId);
      if (giftOnly !== undefined) q = q.where('giftOnly', '==', giftOnly);
      const snap = await q.get();
      // Overlay per-branch stock BEFORE the low-stock test so "low" reflects the
      // active branch's real quantity under PER_BRANCH (no-op for SHARED).
      let dtos = await applyBranchStock(
        snap.docs.map((d) => toDto(d.id, d.data() as ProductDoc))
      );
      dtos = dtos.filter((d) => d.quantity <= d.minStock);
      if (search) {
        const s = search.toLowerCase();
        dtos = dtos.filter(
          (d) =>
            d.name.toLowerCase().startsWith(s) ||
            (d.sku?.toLowerCase().startsWith(s) ?? false) ||
            (d.barcode?.toLowerCase().startsWith(s) ?? false)
        );
      }
      dtos.sort((a, b) => a.name.localeCompare(b.name));
      const total = dtos.length;
      const paged = dtos.slice(skip, skip + limit);
      return {
        data: paged,
        pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
      };
    }

    // Search path: prefix-search across name/sku/barcode, then apply
    // remaining filters in memory. This is cheap because the prefix query
    // already narrows the candidate set.
    if (search) {
      const candidates = await searchByPrefix(search, limit * 4);
      let rows = candidates.map((d) => ({ id: d.id, data: d.data() as ProductDoc }));
      if (categoryId) rows = rows.filter((r) => r.data.categoryId === categoryId);
      if (isActive === null) {
        // no filter
      } else if (isActive !== undefined) {
        rows = rows.filter((r) => r.data.isActive === isActive);
      } else {
        rows = rows.filter((r) => r.data.isActive);
      }
      if (giftOnly !== undefined) rows = rows.filter((r) => r.data.giftOnly === giftOnly);
      rows.sort((a, b) => a.data.name.localeCompare(b.data.name));
      const total = rows.length;
      const paged = rows.slice(skip, skip + limit);
      return {
        data: await applyBranchStock(paged.map((r) => toDto(r.id, r.data))),
        pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
      };
    }

    // No search, no lowStock — single-field query with offset pagination.
    let q: FirebaseFirestore.Query = products();
    if (categoryId) q = q.where('categoryId', '==', categoryId);
    if (isActive === null) {
      // no filter
    } else if (isActive !== undefined) {
      q = q.where('isActive', '==', isActive);
    } else {
      q = q.where('isActive', '==', true);
    }
    if (giftOnly !== undefined) q = q.where('giftOnly', '==', giftOnly);

    // Count (separate aggregate query — does not fan out reads).
    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;

    const docsSnap = await q.orderBy('nameLower', 'asc').offset(skip).limit(limit).get();
    return {
      data: await applyBranchStock(
        docsSnap.docs.map((d) => toDto(d.id, d.data() as ProductDoc))
      ),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getById(id: string) {
    const doc = await products().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Product not found');
    return (await applyBranchStock([toDto(doc.id, doc.data() as ProductDoc)]))[0];
  },

  /**
   * Active privateOnly (daily-menu dish) product ids — the "full" private
   * pre-order menu. A private link day with no explicit whitelist offers every
   * pre-order dish, never the POS/storefront products. Single-field equality
   * query (auto-indexed); isActive filtered in memory to avoid a composite index.
   */
  async listPrivateOnlyIds(): Promise<string[]> {
    const snap = await products().where('privateOnly', '==', true).get();
    return snap.docs
      .filter((d) => (d.data() as ProductDoc).isActive)
      .map((d) => d.id);
  },

  async getByBarcode(barcode: string) {
    const snap = await products().where('barcode', '==', barcode).limit(1).get();
    if (snap.empty) throw new AppError(404, 'Product not found');
    const doc = snap.docs[0];
    return toDto(doc.id, doc.data() as ProductDoc);
  },

  async getLowStock() {
    const snap = await products().where('isActive', '==', true).get();
    const stockTrackingEnabled = await settingsService.isStockTrackingEnabled();
    const rows = snap.docs
      .map((d) => ({ id: d.id, data: d.data() as ProductDoc }))
      .filter(
        (r) =>
          productTracksStock(stockTrackingEnabled, r.data) &&
          r.data.quantity <= r.data.minStock,
      )
      .sort((a, b) => {
        const aRatio = a.data.minStock === 0 ? Infinity : a.data.quantity / a.data.minStock;
        const bRatio = b.data.minStock === 0 ? Infinity : b.data.quantity / b.data.minStock;
        return aRatio - bRatio;
      });
    return rows.map((r) => toDto(r.id, r.data));
  },

  async create(input: CreateProductInput) {
    if (input.sku) await ensureUniqueSku(input.sku);
    if (input.barcode) await ensureUniqueBarcode(input.barcode);

    const { categoryName, categoryColor } = await loadCategorySnapshot(input.categoryId);

    const ref = products().doc();
    const now = FieldValue.serverTimestamp();
    const data = {
      name: input.name,
      nameLower: input.name.toLowerCase(),
      sku: input.sku ?? null,
      skuLower: lower(input.sku),
      barcode: input.barcode ?? null,
      barcodeLower: lower(input.barcode),
      description: input.description ?? null,
      costPriceCents: toCents(input.costPrice ?? 0),
      sellingPriceCents: toCents(input.sellingPrice),
      quantity: input.quantity ?? 0,
      minStock: input.minStock ?? 5,
      categoryId: input.categoryId ?? null,
      categoryName,
      categoryColor,
      isActive: true,
      giftOnly: input.giftOnly ?? false,
      privateOnly: input.privateOnly ?? false,
      trackStock: input.trackStock ?? true,
      image: input.image ?? null,
      createdAt: now,
      updatedAt: now,
    };
    await ref.set(data);
    const created = await ref.get();
    return toDto(ref.id, created.data() as ProductDoc);
  },

  async update(id: string, input: UpdateProductInput) {
    const ref = products().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Product not found');
    const cur = existing.data() as ProductDoc;

    if (input.sku !== undefined && input.sku !== cur.sku) {
      if (input.sku) await ensureUniqueSku(input.sku, id);
    }
    if (input.barcode !== undefined && input.barcode !== cur.barcode) {
      if (input.barcode) await ensureUniqueBarcode(input.barcode, id);
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.sku !== undefined) {
      patch.sku = input.sku ?? null;
      patch.skuLower = lower(input.sku ?? null);
    }
    if (input.barcode !== undefined) {
      patch.barcode = input.barcode ?? null;
      patch.barcodeLower = lower(input.barcode ?? null);
    }
    if (input.description !== undefined) patch.description = input.description ?? null;
    if (input.costPrice !== undefined) patch.costPriceCents = toCents(input.costPrice);
    if (input.sellingPrice !== undefined) patch.sellingPriceCents = toCents(input.sellingPrice);
    if (input.quantity !== undefined) patch.quantity = input.quantity;
    if (input.minStock !== undefined) patch.minStock = input.minStock;
    if (input.image !== undefined) patch.image = input.image ?? null;
    if (input.isActive !== undefined) patch.isActive = input.isActive;
    if (input.giftOnly !== undefined) patch.giftOnly = input.giftOnly;
    if (input.privateOnly !== undefined) patch.privateOnly = input.privateOnly;
    if (input.trackStock !== undefined) patch.trackStock = input.trackStock;

    if (input.categoryId !== undefined && input.categoryId !== cur.categoryId) {
      const snapshot = await loadCategorySnapshot(input.categoryId);
      patch.categoryId = input.categoryId ?? null;
      patch.categoryName = snapshot.categoryName;
      patch.categoryColor = snapshot.categoryColor;
    }

    await ref.update(patch);
    const updated = await ref.get();
    return toDto(ref.id, updated.data() as ProductDoc);
  },

  async delete(id: string) {
    const ref = products().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Product not found');
    await ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
    return { message: 'Product deactivated successfully' };
  },

  async bulkCreate(
    rows: Array<{
      row: number;
      name?: string;
      sku?: string;
      barcode?: string;
      description?: string;
      costPrice?: string;
      sellingPrice?: string;
      quantity?: string;
      minStock?: string;
      categoryName?: string;
      giftOnly?: string;
    }>
  ) {
    const errors: Array<{ row: number; message: string }> = [];
    const validRows: Array<{
      row: number;
      name: string;
      sku?: string;
      barcode?: string;
      description?: string;
      costPriceCents: number;
      sellingPriceCents: number;
      quantity: number;
      minStock: number;
      categoryId?: string;
      categoryName: string | null;
      categoryColor: string | null;
      giftOnly: boolean;
    }> = [];

    // Load all categories once for name matching + denormalization.
    const catSnap = await categories().get();
    const categoryByLower = new Map<
      string,
      { id: string; name: string; color: string | null }
    >();
    catSnap.docs.forEach((d) => {
      const data = d.data() as { name: string; color: string | null };
      categoryByLower.set(data.name.toLowerCase().trim(), {
        id: d.id,
        name: data.name,
        color: data.color ?? null,
      });
    });

    const batchSkus = new Set<string>();
    const batchBarcodes = new Set<string>();

    for (const r of rows) {
      const name = typeof r.name === 'string' ? r.name.trim() : '';
      if (!name) {
        errors.push({ row: r.row, message: 'Name is required' });
        continue;
      }

      const sellingPriceRaw = String(r.sellingPrice ?? '').trim();
      const sellingPrice = parseFloat(sellingPriceRaw);
      if (isNaN(sellingPrice) || sellingPrice <= 0) {
        errors.push({ row: r.row, message: 'Selling price is required and must be > 0' });
        continue;
      }

      const costPriceRaw = r.costPrice ? String(r.costPrice).trim() : '0';
      const costPrice = parseFloat(costPriceRaw);
      if (isNaN(costPrice) || costPrice < 0) {
        errors.push({ row: r.row, message: 'Invalid cost price' });
        continue;
      }

      const quantity = r.quantity ? parseInt(String(r.quantity), 10) : 0;
      if (isNaN(quantity) || quantity < 0) {
        errors.push({ row: r.row, message: 'Invalid quantity' });
        continue;
      }

      const minStock = r.minStock ? parseInt(String(r.minStock), 10) : 5;
      if (isNaN(minStock) || minStock < 0) {
        errors.push({ row: r.row, message: 'Invalid min stock' });
        continue;
      }

      const sku = typeof r.sku === 'string' ? r.sku.trim() || undefined : undefined;
      if (sku) {
        const skuLower = sku.toLowerCase();
        if (batchSkus.has(skuLower)) {
          errors.push({ row: r.row, message: `Duplicate SKU in file: ${sku}` });
          continue;
        }
        batchSkus.add(skuLower);
      }

      const barcode = typeof r.barcode === 'string' ? r.barcode.trim() || undefined : undefined;
      if (barcode) {
        const barcodeLower = barcode.toLowerCase();
        if (batchBarcodes.has(barcodeLower)) {
          errors.push({ row: r.row, message: `Duplicate barcode in file: ${barcode}` });
          continue;
        }
        batchBarcodes.add(barcodeLower);
      }

      let categoryId: string | undefined;
      let categoryName: string | null = null;
      let categoryColor: string | null = null;
      const cName = typeof r.categoryName === 'string' ? r.categoryName.trim() : '';
      if (cName) {
        const match = categoryByLower.get(cName.toLowerCase());
        if (match) {
          categoryId = match.id;
          categoryName = match.name;
          categoryColor = match.color;
        } else {
          errors.push({
            row: r.row,
            message: `Category not found: "${cName}" (product will still be imported without category)`,
          });
        }
      }

      const giftOnlyRaw = typeof r.giftOnly === 'string' ? r.giftOnly.trim().toLowerCase() : '';
      const giftOnly = ['yes', 'true', '1'].includes(giftOnlyRaw);

      validRows.push({
        row: r.row,
        name,
        sku,
        barcode,
        description: typeof r.description === 'string' ? r.description.trim() || undefined : undefined,
        costPriceCents: toCents(costPrice),
        sellingPriceCents: toCents(sellingPrice),
        quantity,
        minStock,
        categoryId,
        categoryName,
        categoryColor,
        giftOnly,
      });
    }

    if (validRows.length === 0) {
      return { created: 0, skipped: 0, errors };
    }

    // Pre-existing SKU/barcode dedup. Firestore has no `WHERE field IN [...]`
    // for arrays larger than 30, so chunk into 30-element queries.
    const skusToCheck = validRows.filter((r) => r.sku).map((r) => r.sku!);
    const barcodesToCheck = validRows.filter((r) => r.barcode).map((r) => r.barcode!);

    const existingSkuSet = await collectMatching(products(), 'sku', skusToCheck);
    const existingBarcodeSet = await collectMatching(products(), 'barcode', barcodesToCheck);

    const toInsert: typeof validRows = [];
    let skipped = 0;
    for (const r of validRows) {
      if (r.sku && existingSkuSet.has(r.sku)) {
        errors.push({ row: r.row, message: `SKU already exists: ${r.sku}` });
        skipped++;
        continue;
      }
      if (r.barcode && existingBarcodeSet.has(r.barcode)) {
        errors.push({ row: r.row, message: `Barcode already exists: ${r.barcode}` });
        skipped++;
        continue;
      }
      toInsert.push(r);
    }

    if (toInsert.length === 0) {
      return { created: 0, skipped, errors };
    }

    // Firestore caps batched writes at 500 ops. Chunk + commit.
    const now = FieldValue.serverTimestamp();
    const CHUNK = 400;
    let writtenCount = 0;
    for (let i = 0; i < toInsert.length; i += CHUNK) {
      const slice = toInsert.slice(i, i + CHUNK);
      const batch = products().firestore.batch();
      for (const r of slice) {
        const ref = products().doc();
        batch.set(ref, {
          name: r.name,
          nameLower: r.name.toLowerCase(),
          sku: r.sku ?? null,
          skuLower: lower(r.sku ?? null),
          barcode: r.barcode ?? null,
          barcodeLower: lower(r.barcode ?? null),
          description: r.description ?? null,
          costPriceCents: r.costPriceCents,
          sellingPriceCents: r.sellingPriceCents,
          quantity: r.quantity,
          minStock: r.minStock,
          categoryId: r.categoryId ?? null,
          categoryName: r.categoryName,
          categoryColor: r.categoryColor,
          isActive: true,
          giftOnly: r.giftOnly,
          image: null,
          createdAt: now,
          updatedAt: now,
        });
      }
      await batch.commit();
      writtenCount += slice.length;
    }

    return { created: writtenCount, skipped, errors };
  },

  async generateSku(categoryId?: string) {
    let prefix = 'PRD';

    if (categoryId) {
      const catDoc = await categories().doc(categoryId).get();
      if (catDoc.exists) {
        const cat = catDoc.data() as { name: string };
        prefix = cat.name.substring(0, 3).toUpperCase();
      }
    }

    // Range query for "starts with prefix": [prefix, prefix + ]
    const end = prefix + '';
    const snap = await products()
      .where('sku', '>=', prefix)
      .where('sku', '<=', end)
      .orderBy('sku', 'desc')
      .limit(1)
      .get();

    let nextNumber = 1;
    if (!snap.empty) {
      const lastSku = (snap.docs[0].data() as ProductDoc).sku ?? '';
      const match = lastSku.match(/(\d+)$/);
      if (match) nextNumber = parseInt(match[1], 10) + 1;
    }

    return `${prefix}${nextNumber.toString().padStart(4, '0')}`;
  },
};

/**
 * Find existing values for a given field by chunked WHERE-IN queries.
 * Firestore caps WHERE-IN at 30 values, so chunk accordingly.
 */
async function collectMatching(
  collection: FirebaseFirestore.CollectionReference,
  field: string,
  values: string[]
): Promise<Set<string>> {
  if (values.length === 0) return new Set();
  const found = new Set<string>();
  const CHUNK = 30;
  for (let i = 0; i < values.length; i += CHUNK) {
    const slice = values.slice(i, i + CHUNK);
    const snap = await collection.where(field, 'in', slice).select(field).get();
    for (const d of snap.docs) {
      const v = (d.data() as Record<string, string | null>)[field];
      if (v) found.add(v);
    }
  }
  return found;
}
