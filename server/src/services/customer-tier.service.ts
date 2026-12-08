import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

export interface CreateTierInput {
  name: string;
  color?: string;
  sortOrder?: number;
  minOrders?: number | null;
  minSpent?: number | null;
  ruleLogic?: string;
  isDefault?: boolean;
  isActive?: boolean;
}

export interface UpdateTierInput {
  name?: string;
  color?: string;
  sortOrder?: number;
  minOrders?: number | null;
  minSpent?: number | null;
  ruleLogic?: string;
  isDefault?: boolean;
  isActive?: boolean;
}

interface TierDoc {
  name: string;
  nameLower: string;
  color: string;
  sortOrder: number;
  minOrders: number | null;
  minSpentCents: number | null;
  ruleLogic: 'AND' | 'OR';
  isDefault: boolean;
  isActive: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function tiers() {
  return getTenantRoot().collection('customer_tiers');
}

function customers() {
  return getTenantRoot().collection('customers');
}

function toDto(id: string, data: TierDoc, customerCount: number) {
  return {
    id,
    name: data.name,
    color: data.color,
    sortOrder: data.sortOrder,
    minOrders: data.minOrders,
    minSpent: data.minSpentCents !== null ? fromCents(data.minSpentCents) : null,
    ruleLogic: data.ruleLogic,
    isDefault: data.isDefault,
    isActive: data.isActive,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    _count: { customers: customerCount },
  };
}

async function countTierCustomers(tierId: string) {
  const snap = await customers().where('tierId', '==', tierId).count().get();
  return snap.data().count;
}

async function findByName(name: string) {
  const snap = await tiers().where('nameLower', '==', name.toLowerCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

async function unsetOtherDefaults(excludeId?: string) {
  const snap = await tiers().where('isDefault', '==', true).get();
  await Promise.all(
    snap.docs
      .filter((d) => d.id !== excludeId)
      .map((d) => d.ref.update({ isDefault: false, updatedAt: FieldValue.serverTimestamp() }))
  );
}

export const customerTierService = {
  async list() {
    const snap = await tiers().orderBy('sortOrder', 'desc').get();
    const docs = snap.docs;
    const counts = await Promise.all(docs.map((d) => countTierCustomers(d.id)));
    return docs.map((d, i) => toDto(d.id, d.data() as TierDoc, counts[i]));
  },

  async getById(id: string) {
    const doc = await tiers().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Customer tier not found');
    const count = await countTierCustomers(id);
    return toDto(doc.id, doc.data() as TierDoc, count);
  },

  async create(input: CreateTierInput) {
    if (await findByName(input.name)) {
      throw new AppError(409, 'A tier with this name already exists');
    }
    if (input.isDefault) await unsetOtherDefaults();

    const ref = tiers().doc();
    const now = FieldValue.serverTimestamp();
    const data = {
      name: input.name,
      nameLower: input.name.toLowerCase(),
      color: input.color ?? '#9CA3AF',
      sortOrder: input.sortOrder ?? 0,
      minOrders: input.minOrders ?? null,
      minSpentCents:
        input.minSpent !== null && input.minSpent !== undefined ? toCents(input.minSpent) : null,
      ruleLogic: ((input.ruleLogic ?? 'AND') as 'AND' | 'OR'),
      isDefault: input.isDefault ?? false,
      isActive: input.isActive ?? true,
      createdAt: now,
      updatedAt: now,
    };
    await ref.set(data);
    const after = await ref.get();
    return toDto(ref.id, after.data() as TierDoc, 0);
  },

  async update(id: string, input: UpdateTierInput) {
    const ref = tiers().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Customer tier not found');
    const cur = existing.data() as TierDoc;

    if (input.name && input.name !== cur.name) {
      if (await findByName(input.name)) {
        throw new AppError(409, 'A tier with this name already exists');
      }
    }
    if (input.isDefault && !cur.isDefault) await unsetOtherDefaults(id);

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.color !== undefined) patch.color = input.color;
    if (input.sortOrder !== undefined) patch.sortOrder = input.sortOrder;
    if (input.minOrders !== undefined) patch.minOrders = input.minOrders;
    if (input.minSpent !== undefined) {
      patch.minSpentCents = input.minSpent === null ? null : toCents(input.minSpent);
    }
    if (input.ruleLogic !== undefined) patch.ruleLogic = input.ruleLogic;
    if (input.isDefault !== undefined) patch.isDefault = input.isDefault;
    if (input.isActive !== undefined) patch.isActive = input.isActive;

    await ref.update(patch);
    const after = await ref.get();
    const count = await countTierCustomers(id);
    return toDto(ref.id, after.data() as TierDoc, count);
  },

  async delete(id: string) {
    const ref = tiers().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Customer tier not found');
    const cur = doc.data() as TierDoc;
    if (cur.isDefault) throw new AppError(400, 'Cannot delete the default tier');

    const customerCount = await countTierCustomers(id);
    if (customerCount > 0) {
      // Reassign customers to default tier (or null if no default exists).
      const defaultSnap = await tiers().where('isDefault', '==', true).limit(1).get();
      const defaultTierId = defaultSnap.empty ? null : defaultSnap.docs[0].id;

      const affected = await customers().where('tierId', '==', id).get();
      // Chunk into 400-write batches.
      for (let i = 0; i < affected.docs.length; i += 400) {
        const slice = affected.docs.slice(i, i + 400);
        const batch = customers().firestore.batch();
        slice.forEach((d) =>
          batch.update(d.ref, {
            tierId: defaultTierId,
            updatedAt: FieldValue.serverTimestamp(),
          })
        );
        await batch.commit();
      }
    }

    await ref.delete();
    return { message: 'Tier deleted successfully' };
  },

  /**
   * Re-evaluate a customer's tier based on stored counters (totalOrders, totalSpentCents).
   * Reads tiers + the single customer; writes to customer doc only on change.
   */
  async evaluateTier(customerId: string) {
    const customerRef = customers().doc(customerId);
    const customerDoc = await customerRef.get();
    if (!customerDoc.exists) return;
    const customer = customerDoc.data() as {
      totalOrders: number;
      totalSpentCents: number;
      tierId: string | null;
      tierManualOverride: boolean;
    };
    if (customer.tierManualOverride) return;

    const tiersSnap = await tiers()
      .where('isActive', '==', true)
      .orderBy('sortOrder', 'desc')
      .get();
    const allTiers = tiersSnap.docs.map((d) => ({ id: d.id, data: d.data() as TierDoc }));

    let matchedId: string | null = null;
    for (const t of allTiers) {
      if (t.data.isDefault) continue;
      const conditions: boolean[] = [];
      if (t.data.minOrders !== null) {
        conditions.push(customer.totalOrders >= t.data.minOrders);
      }
      if (t.data.minSpentCents !== null) {
        conditions.push(customer.totalSpentCents >= t.data.minSpentCents);
      }
      if (conditions.length === 0) continue;
      const matches =
        t.data.ruleLogic === 'OR' ? conditions.some((c) => c) : conditions.every((c) => c);
      if (matches) {
        matchedId = t.id;
        break;
      }
    }
    if (!matchedId) {
      const def = allTiers.find((t) => t.data.isDefault);
      matchedId = def?.id ?? null;
    }

    if (matchedId !== customer.tierId) {
      await customerRef.update({
        tierId: matchedId,
        updatedAt: FieldValue.serverTimestamp(),
      });
    }
  },

  async setManualTier(customerId: string, tierId: string) {
    const customerRef = customers().doc(customerId);
    const customerDoc = await customerRef.get();
    if (!customerDoc.exists) throw new AppError(404, 'Customer not found');

    const tierDoc = await tiers().doc(tierId).get();
    if (!tierDoc.exists) throw new AppError(404, 'Tier not found');
    const tierData = tierDoc.data() as TierDoc;

    await customerRef.update({
      tierId,
      tierManualOverride: true,
      updatedAt: FieldValue.serverTimestamp(),
    });

    const after = await customerRef.get();
    return {
      ...(after.data() as Record<string, unknown>),
      id: customerId,
      tier: { id: tierId, name: tierData.name, color: tierData.color },
    };
  },

  async clearManualOverride(customerId: string) {
    const customerRef = customers().doc(customerId);
    const customerDoc = await customerRef.get();
    if (!customerDoc.exists) throw new AppError(404, 'Customer not found');

    await customerRef.update({
      tierManualOverride: false,
      updatedAt: FieldValue.serverTimestamp(),
    });

    await this.evaluateTier(customerId);

    const after = await customerRef.get();
    const data = after.data() as { tierId: string | null };
    let tier: { id: string; name: string; color: string } | null = null;
    if (data.tierId) {
      const t = await tiers().doc(data.tierId).get();
      if (t.exists) {
        const td = t.data() as TierDoc;
        tier = { id: t.id, name: td.name, color: td.color };
      }
    }
    return { ...(after.data() as Record<string, unknown>), id: customerId, tier };
  },

  async reEvaluateAll() {
    const snap = await customers().where('tierManualOverride', '==', false).get();
    let updated = 0;
    for (const doc of snap.docs) {
      const before = (doc.data() as { tierId: string | null }).tierId;
      await this.evaluateTier(doc.id);
      const after = (await doc.ref.get()).data() as { tierId: string | null };
      if (after.tierId !== before) updated++;
    }
    return { evaluated: snap.docs.length, updated };
  },
};
