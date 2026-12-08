import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

export interface GiftPackageItemInput {
  productId: string;
  quantity: number;
  isOptional: boolean;
  isDefault: boolean;
}

export interface CreateGiftPackageInput {
  name: string;
  description?: string;
  price: number;
  compareAtPrice?: number;
  image?: string;
  occasions?: string[];
  allowCustomization?: boolean;
  sortOrder?: number;
  items: GiftPackageItemInput[];
}

export interface UpdateGiftPackageInput {
  name?: string;
  description?: string;
  price?: number;
  compareAtPrice?: number | null;
  image?: string | null;
  occasions?: string[];
  allowCustomization?: boolean;
  sortOrder?: number;
  isActive?: boolean;
  items?: GiftPackageItemInput[];
}

export interface GiftPackageListParams {
  page?: number;
  limit?: number;
  isActive?: boolean;
  search?: string;
}

interface PackageItemEmbed {
  productId: string;
  productName: string | null;
  productImage: string | null;
  productSellingPriceCents: number | null;
  quantity: number;
  isOptional: boolean;
  isDefault: boolean;
}

interface GiftPackageDoc {
  name: string;
  nameLower: string;
  description: string | null;
  priceCents: number;
  compareAtPriceCents: number | null;
  image: string | null;
  occasions: string[];
  allowCustomization: boolean;
  sortOrder: number;
  isActive: boolean;
  items: PackageItemEmbed[];
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function packages() {
  return getTenantRoot().collection('gift_packages');
}

function products() {
  return getTenantRoot().collection('products');
}

function deliveryOrderItems() {
  return getTenantRoot().collection('delivery_order_items');
}

function itemToDto(item: PackageItemEmbed) {
  return {
    productId: item.productId,
    quantity: item.quantity,
    isOptional: item.isOptional,
    isDefault: item.isDefault,
    product: {
      id: item.productId,
      name: item.productName,
      image: item.productImage,
      sellingPrice: item.productSellingPriceCents !== null ? fromCents(item.productSellingPriceCents) : null,
    },
  };
}

function toDto(id: string, data: GiftPackageDoc, orderItemsCount: number) {
  return {
    id,
    name: data.name,
    description: data.description,
    price: fromCents(data.priceCents),
    compareAtPrice:
      data.compareAtPriceCents !== null ? fromCents(data.compareAtPriceCents) : null,
    image: data.image,
    occasions: data.occasions,
    allowCustomization: data.allowCustomization,
    sortOrder: data.sortOrder,
    isActive: data.isActive,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    items: data.items.map(itemToDto),
    _count: { orderItems: orderItemsCount },
  };
}

async function loadProductSnapshots(productIds: string[]) {
  const map = new Map<
    string,
    { id: string; name: string; image: string | null; sellingPriceCents: number; sku: string | null }
  >();
  if (productIds.length === 0) return map;

  // Use getAll for batched single-doc reads — cheaper than running N round
  // trips and not subject to the WHERE-IN 30-value limit.
  const refs = productIds.map((id) => products().doc(id));
  const docs = await products().firestore.getAll(...refs);
  for (const d of docs) {
    if (!d.exists) continue;
    const data = d.data() as {
      name: string;
      image: string | null;
      sellingPriceCents: number;
      sku: string | null;
    };
    map.set(d.id, {
      id: d.id,
      name: data.name,
      image: data.image ?? null,
      sellingPriceCents: data.sellingPriceCents,
      sku: data.sku ?? null,
    });
  }
  return map;
}

async function buildItemEmbeds(items: GiftPackageItemInput[]): Promise<PackageItemEmbed[]> {
  if (items.length === 0) return [];
  const productIds = items.map((i) => i.productId);
  const productMap = await loadProductSnapshots(productIds);
  const missing = productIds.filter((pid) => !productMap.has(pid));
  if (missing.length > 0) {
    throw new AppError(400, `Products not found: ${missing.join(', ')}`);
  }
  return items.map((item) => {
    const p = productMap.get(item.productId)!;
    return {
      productId: item.productId,
      productName: p.name,
      productImage: p.image,
      productSellingPriceCents: p.sellingPriceCents,
      quantity: item.quantity,
      isOptional: item.isOptional,
      isDefault: item.isDefault,
    };
  });
}

async function countOrderItems(packageId: string) {
  const snap = await deliveryOrderItems()
    .where('giftPackageId', '==', packageId)
    .count()
    .get();
  return snap.data().count;
}

async function findByName(name: string) {
  const snap = await packages().where('nameLower', '==', name.toLowerCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

export const giftPackageService = {
  async list(params: GiftPackageListParams = {}) {
    const { page = 1, limit = 50, isActive, search } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = packages();
    if (isActive !== undefined) q = q.where('isActive', '==', isActive);
    if (search) {
      const lowered = search.toLowerCase();
      const end = lowered + '';
      q = q.where('nameLower', '>=', lowered).where('nameLower', '<=', end);
    }

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('sortOrder', 'asc').offset(skip).limit(limit).get();
    const counts = await Promise.all(docsSnap.docs.map((d) => countOrderItems(d.id)));
    return {
      data: docsSnap.docs.map((d, i) => toDto(d.id, d.data() as GiftPackageDoc, counts[i])),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getById(id: string) {
    const doc = await packages().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Gift package not found');
    const c = await countOrderItems(id);
    return toDto(doc.id, doc.data() as GiftPackageDoc, c);
  },

  async create(input: CreateGiftPackageInput) {
    if (await findByName(input.name)) {
      throw new AppError(409, 'Gift package with this name already exists');
    }
    const itemsEmbed = await buildItemEmbeds(input.items);
    const ref = packages().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      name: input.name,
      nameLower: input.name.toLowerCase(),
      description: input.description ?? null,
      priceCents: toCents(input.price),
      compareAtPriceCents:
        input.compareAtPrice !== undefined ? toCents(input.compareAtPrice) : null,
      image: input.image ?? null,
      occasions: input.occasions ?? [],
      allowCustomization: input.allowCustomization ?? false,
      sortOrder: input.sortOrder ?? 0,
      isActive: true,
      items: itemsEmbed,
      createdAt: now,
      updatedAt: now,
    });
    const after = await ref.get();
    return toDto(ref.id, after.data() as GiftPackageDoc, 0);
  },

  async update(id: string, input: UpdateGiftPackageInput) {
    const ref = packages().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Gift package not found');

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.description !== undefined) patch.description = input.description ?? null;
    if (input.price !== undefined) patch.priceCents = toCents(input.price);
    if (input.compareAtPrice !== undefined) {
      patch.compareAtPriceCents =
        input.compareAtPrice === null ? null : toCents(input.compareAtPrice);
    }
    if (input.image !== undefined) patch.image = input.image ?? null;
    if (input.occasions !== undefined) patch.occasions = input.occasions;
    if (input.allowCustomization !== undefined) {
      patch.allowCustomization = input.allowCustomization;
    }
    if (input.sortOrder !== undefined) patch.sortOrder = input.sortOrder;
    if (input.isActive !== undefined) patch.isActive = input.isActive;
    if (input.items !== undefined) {
      patch.items = await buildItemEmbeds(input.items);
    }

    await ref.update(patch);
    const after = await ref.get();
    const c = await countOrderItems(id);
    return toDto(ref.id, after.data() as GiftPackageDoc, c);
  },

  async delete(id: string) {
    const ref = packages().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Gift package not found');
    const c = await countOrderItems(id);
    if (c > 0) {
      await ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
      const after = await ref.get();
      return toDto(ref.id, after.data() as GiftPackageDoc, c);
    }
    await ref.delete();
    return { message: 'Gift package deleted' };
  },

  async listActive() {
    const snap = await packages()
      .where('isActive', '==', true)
      .orderBy('sortOrder', 'asc')
      .get();
    return snap.docs.map((d) => toDto(d.id, d.data() as GiftPackageDoc, 0));
  },

  async getActiveById(id: string) {
    const doc = await packages().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Gift package not found');
    const data = doc.data() as GiftPackageDoc;
    if (!data.isActive) throw new AppError(404, 'Gift package not found');
    return toDto(doc.id, data, 0);
  },

  /**
   * Fetch a set of active gift packages by id. Used by the public
   * storefront when validating a gift order's package ids — returns only
   * packages that exist AND are active. Caller compares the returned
   * length to the requested length to detect missing/inactive ids.
   */
  async listByIds(ids: string[]) {
    if (ids.length === 0) return [];
    const refs = ids.map((id) => packages().doc(id));
    const snaps = await packages().firestore.getAll(...refs);
    const out: ReturnType<typeof toDto>[] = [];
    for (const s of snaps) {
      if (!s.exists) continue;
      const data = s.data() as GiftPackageDoc;
      if (!data.isActive) continue;
      out.push(toDto(s.id, data, 0));
    }
    return out;
  },

  async bulkImport(
    rows: Array<{
      name?: string;
      description?: string;
      price?: string;
      compareAtPrice?: string;
      image?: string;
      occasions?: string;
      customizable?: string;
      items?: string;
    }>
  ) {
    const created: number[] = [];
    let skipped = 0;
    const errors: Array<{ row: number; message: string }> = [];

    // Existing names (lowercase) for duplicate detection.
    const existingSnap = await packages().get();
    const existingNames = new Set(
      existingSnap.docs.map((d) => (d.data() as GiftPackageDoc).nameLower)
    );

    // All products for name/SKU resolution. For the import flow we accept
    // "Product Name x Qty" or SKU; we resolve by querying the products
    // collection once and building an in-memory index.
    const productsSnap = await products().get();
    const productByName = new Map<string, string>();
    const productBySku = new Map<string, string>();
    for (const p of productsSnap.docs) {
      const data = p.data() as { name: string; sku: string | null };
      productByName.set(data.name.toLowerCase().trim(), p.id);
      if (data.sku) productBySku.set(data.sku.toLowerCase().trim(), p.id);
    }

    for (let i = 0; i < rows.length; i++) {
      const row = rows[i];
      const rowNum = i + 2;

      const name = row.name?.trim();
      if (!name) {
        errors.push({ row: rowNum, message: 'Package name is required' });
        continue;
      }
      if (existingNames.has(name.toLowerCase())) {
        skipped++;
        errors.push({ row: rowNum, message: `Package "${name}" already exists (skipped)` });
        continue;
      }

      const price = parseFloat(row.price || '');
      if (isNaN(price) || price <= 0) {
        errors.push({ row: rowNum, message: `Invalid price for "${name}"` });
        continue;
      }

      const compareAtPrice = row.compareAtPrice ? parseFloat(row.compareAtPrice) : undefined;
      const validCompareAt =
        compareAtPrice && !isNaN(compareAtPrice) && compareAtPrice > 0 ? compareAtPrice : undefined;

      const occasions = row.occasions
        ? row.occasions.split(';').map((o) => o.trim()).filter(Boolean)
        : [];
      const customizable = ['yes', 'true', '1'].includes(
        (row.customizable || '').toLowerCase().trim()
      );

      const itemsRaw = row.items?.trim();
      if (!itemsRaw) {
        errors.push({ row: rowNum, message: `Items are required for "${name}"` });
        continue;
      }

      const itemParts = itemsRaw.split(',').map((s) => s.trim()).filter(Boolean);
      const items: GiftPackageItemInput[] = [];
      const itemErrors: string[] = [];
      for (const part of itemParts) {
        const match = part.match(/^(.+?)\s*x\s*(\d+)$/i);
        const productName = match ? match[1].trim() : part.trim();
        const qty = match ? parseInt(match[2]) : 1;
        const productId =
          productByName.get(productName.toLowerCase()) ||
          productBySku.get(productName.toLowerCase());
        if (!productId) itemErrors.push(productName);
        else items.push({ productId, quantity: qty, isOptional: false, isDefault: true });
      }

      if (items.length === 0) {
        errors.push({
          row: rowNum,
          message: `No valid products found for "${name}". Unknown: ${itemErrors.join(', ')}`,
        });
        continue;
      }
      if (itemErrors.length > 0) {
        errors.push({
          row: rowNum,
          message: `Created "${name}" but skipped unknown products: ${itemErrors.join(', ')}`,
        });
      }

      try {
        await this.create({
          name,
          description: row.description?.trim() || undefined,
          price,
          compareAtPrice: validCompareAt,
          image: row.image?.trim() || undefined,
          occasions,
          allowCustomization: customizable,
          items,
        });
        created.push(rowNum);
        existingNames.add(name.toLowerCase());
      } catch (err) {
        const msg = err instanceof Error ? err.message : 'unknown error';
        errors.push({ row: rowNum, message: `Failed to create "${name}": ${msg}` });
      }
    }

    return { created: created.length, skipped, errors };
  },
};
