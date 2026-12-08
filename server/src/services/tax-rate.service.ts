import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';
import { TaxType } from '../constants/enums.js';

export interface CreateTaxRateInput {
  name: string;
  code?: string;
  type?: TaxType;
  rate: number;
  appliesToAll?: boolean;
  isDefault?: boolean;
  description?: string;
  showOnReceipt?: boolean;
  computeOrder?: number;
  isCompounding?: boolean;
}

export interface UpdateTaxRateInput {
  name?: string;
  code?: string | null;
  type?: TaxType;
  rate?: number;
  appliesToAll?: boolean;
  isDefault?: boolean;
  description?: string | null;
  isActive?: boolean;
  showOnReceipt?: boolean;
  computeOrder?: number;
  isCompounding?: boolean;
}

interface TaxRateDoc {
  name: string;
  nameLower: string;
  code: string | null;
  type: TaxType;
  rate: number; // percentage; e.g. 16.00
  appliesToAll: boolean;
  isDefault: boolean;
  isActive: boolean;
  description: string | null;
  showOnReceipt: boolean;
  computeOrder: number;
  isCompounding: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function taxRates() {
  return getTenantRoot().collection('tax_rates');
}

function productTaxRates() {
  return getTenantRoot().collection('product_tax_rates');
}

function taxCollected() {
  return getTenantRoot().collection('tax_collected');
}

function toDto(id: string, data: TaxRateDoc, productCount?: number, taxCollectedCount?: number) {
  return {
    id,
    name: data.name,
    code: data.code,
    type: data.type,
    rate: data.rate,
    appliesToAll: data.appliesToAll,
    isDefault: data.isDefault,
    isActive: data.isActive,
    description: data.description,
    showOnReceipt: data.showOnReceipt,
    computeOrder: data.computeOrder,
    isCompounding: data.isCompounding,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    _count: {
      productTaxRates: productCount ?? 0,
      taxCollected: taxCollectedCount ?? 0,
    },
  };
}

async function findByName(name: string) {
  const snap = await taxRates().where('nameLower', '==', name.toLowerCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

async function unsetOtherDefaults(excludeId?: string) {
  const snap = await taxRates().where('isDefault', '==', true).get();
  const writes = snap.docs
    .filter((d) => d.id !== excludeId)
    .map((d) => d.ref.update({ isDefault: false, updatedAt: FieldValue.serverTimestamp() }));
  await Promise.all(writes);
}

async function countProductTaxRates(taxRateId: string) {
  const snap = await productTaxRates().where('taxRateId', '==', taxRateId).count().get();
  return snap.data().count;
}

async function countTaxCollected(taxRateId: string) {
  const snap = await taxCollected().where('taxRateId', '==', taxRateId).count().get();
  return snap.data().count;
}

export const taxRateService = {
  async list() {
    const snap = await taxRates().orderBy('computeOrder', 'asc').get();
    const docs = snap.docs.map((d) => ({ id: d.id, data: d.data() as TaxRateDoc }));

    const enriched = await Promise.all(
      docs.map(async (r) => {
        const [pCount, tCount] = await Promise.all([
          countProductTaxRates(r.id),
          countTaxCollected(r.id),
        ]);
        return toDto(r.id, r.data, pCount, tCount);
      })
    );

    enriched.sort((a, b) => {
      if (a.computeOrder !== b.computeOrder) return a.computeOrder - b.computeOrder;
      if (a.isDefault !== b.isDefault) return a.isDefault ? -1 : 1;
      return a.name.localeCompare(b.name);
    });

    return enriched;
  },

  async getById(id: string) {
    const doc = await taxRates().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Tax rate not found');
    const ptrSnap = await productTaxRates().where('taxRateId', '==', id).get();
    const productIds = ptrSnap.docs.map((d) => (d.data() as { productId: string }).productId);

    const productSummaries = await Promise.all(
      productIds.map(async (pid) => {
        const p = await getTenantRoot().collection('products').doc(pid).get();
        if (!p.exists) return null;
        const data = p.data() as { name: string; sku: string | null };
        return { id: p.id, name: data.name, sku: data.sku };
      })
    );

    const dto = toDto(doc.id, doc.data() as TaxRateDoc, productIds.length);
    return {
      ...dto,
      productTaxRates: ptrSnap.docs.map((d, i) => ({
        id: d.id,
        ...(d.data() as Record<string, unknown>),
        product: productSummaries[i],
      })),
    };
  },

  async create(input: CreateTaxRateInput) {
    if (await findByName(input.name)) {
      throw new AppError(409, 'Tax rate with this name already exists');
    }
    if (input.isDefault) await unsetOtherDefaults();

    const ref = taxRates().doc();
    const now = FieldValue.serverTimestamp();
    const data = {
      name: input.name,
      nameLower: input.name.toLowerCase(),
      code: input.code ?? null,
      type: (input.type ?? 'VAT') as TaxType,
      rate: input.rate,
      appliesToAll: input.appliesToAll ?? true,
      isDefault: input.isDefault ?? false,
      isActive: true,
      description: input.description ?? null,
      showOnReceipt: input.showOnReceipt ?? true,
      computeOrder: input.computeOrder ?? 0,
      isCompounding: input.isCompounding ?? false,
      createdAt: now,
      updatedAt: now,
    };
    await ref.set(data);
    const created = await ref.get();
    return toDto(ref.id, created.data() as TaxRateDoc);
  },

  async update(id: string, input: UpdateTaxRateInput) {
    const ref = taxRates().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Tax rate not found');
    const cur = existing.data() as TaxRateDoc;

    if (input.name && input.name !== cur.name) {
      if (await findByName(input.name)) {
        throw new AppError(409, 'Tax rate with this name already exists');
      }
    }
    if (input.isDefault && !cur.isDefault) {
      await unsetOtherDefaults(id);
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.code !== undefined) patch.code = input.code ?? null;
    if (input.type !== undefined) patch.type = input.type;
    if (input.rate !== undefined) patch.rate = input.rate;
    if (input.appliesToAll !== undefined) patch.appliesToAll = input.appliesToAll;
    if (input.isDefault !== undefined) patch.isDefault = input.isDefault;
    if (input.description !== undefined) patch.description = input.description ?? null;
    if (input.isActive !== undefined) patch.isActive = input.isActive;
    if (input.showOnReceipt !== undefined) patch.showOnReceipt = input.showOnReceipt;
    if (input.computeOrder !== undefined) patch.computeOrder = input.computeOrder;
    if (input.isCompounding !== undefined) patch.isCompounding = input.isCompounding;

    await ref.update(patch);
    const after = await ref.get();
    return toDto(ref.id, after.data() as TaxRateDoc);
  },

  async delete(id: string) {
    const ref = taxRates().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Tax rate not found');

    const tcCount = await countTaxCollected(id);
    if (tcCount > 0) {
      await ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
      return { message: 'Tax rate deactivated' };
    }
    await ref.delete();
    return { message: 'Tax rate deleted' };
  },

  /**
   * TODO Phase 3: tax collected analytics. Depends on the sales / tax_collected
   * collections being populated by the Firestore-backed pos.service. Until
   * pos.service is swapped, returning zeroes prevents the report from crashing.
   */
  async getTaxCollectedSummary(_startDate: string, _endDate: string) {
    return {
      byTaxRate: [],
      totals: { totalTaxable: 0, totalTax: 0, totalTransactions: 0 },
    };
  },

  /**
   * TODO Phase 3: needs Firestore-backed sales + vendor-invoice collections
   * before it can produce real numbers. Returns a stub period so callers don't
   * crash; the missing computation will be wired up once those services land.
   */
  async createTaxPeriodSummary(periodStart: string, periodEnd: string) {
    return {
      id: 'pending-migration',
      periodStart: new Date(periodStart),
      periodEnd: new Date(periodEnd),
      totalSales: 0,
      totalTaxCollected: 0,
      totalPurchases: 0,
      totalTaxPaid: 0,
      netTaxLiability: 0,
      generatedAt: new Date(),
    };
  },
};
