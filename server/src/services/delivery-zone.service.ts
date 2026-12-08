import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

export interface CreateDeliveryZoneInput {
  name: string;
  description?: string;
  areas?: string[];
  deliveryFee: number;
  minOrderAmount?: number;
  estimatedTime?: number;
  sortOrder?: number;
}

export interface UpdateDeliveryZoneInput {
  name?: string;
  description?: string;
  areas?: string[];
  deliveryFee?: number;
  minOrderAmount?: number;
  estimatedTime?: number;
  sortOrder?: number;
  isActive?: boolean;
}

interface ZoneDoc {
  name: string;
  nameLower: string;
  description: string | null;
  areas: string[];
  deliveryFeeCents: number;
  minOrderAmountCents: number;
  estimatedTime: number;
  sortOrder: number;
  isActive: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function zones() {
  return getTenantRoot().collection('delivery_zones');
}

function customerAddresses() {
  return getTenantRoot().collection('customer_addresses');
}

function deliveryOrders() {
  return getTenantRoot().collection('delivery_orders');
}

function toDto(id: string, data: ZoneDoc, addressCount: number, orderCount: number) {
  return {
    id,
    name: data.name,
    description: data.description,
    areas: data.areas,
    deliveryFee: fromCents(data.deliveryFeeCents),
    minOrderAmount: fromCents(data.minOrderAmountCents),
    estimatedTime: data.estimatedTime,
    sortOrder: data.sortOrder,
    isActive: data.isActive,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    _count: { addresses: addressCount, deliveryOrders: orderCount },
  };
}

async function findByName(name: string) {
  const snap = await zones().where('nameLower', '==', name.toLowerCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

async function countRefs(zoneId: string) {
  const [addrs, orders] = await Promise.all([
    customerAddresses().where('deliveryZoneId', '==', zoneId).count().get(),
    deliveryOrders().where('deliveryZoneId', '==', zoneId).count().get(),
  ]);
  return { addresses: addrs.data().count, deliveryOrders: orders.data().count };
}

export const deliveryZoneService = {
  async list(isActive?: boolean) {
    let q: FirebaseFirestore.Query = zones();
    if (isActive !== undefined) q = q.where('isActive', '==', isActive);
    const snap = await q.orderBy('sortOrder', 'asc').get();
    const counts = await Promise.all(snap.docs.map((d) => countRefs(d.id)));
    return snap.docs.map((d, i) =>
      toDto(d.id, d.data() as ZoneDoc, counts[i].addresses, counts[i].deliveryOrders)
    );
  },

  /**
   * Active zones for customer-facing storefronts. Skips the per-zone
   * address/order count() queries `list()` runs — public pages only need
   * the zone, its fee, and its ordering constraints.
   */
  async listActivePublic() {
    const snap = await zones().where('isActive', '==', true).orderBy('sortOrder', 'asc').get();
    return snap.docs.map((d) => {
      const data = d.data() as ZoneDoc;
      return {
        id: d.id,
        name: data.name,
        description: data.description,
        areas: data.areas,
        deliveryFee: fromCents(data.deliveryFeeCents),
        minOrderAmount: fromCents(data.minOrderAmountCents),
        estimatedTime: data.estimatedTime,
      };
    });
  },

  async getById(id: string) {
    const doc = await zones().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Delivery zone not found');
    const c = await countRefs(id);
    return toDto(doc.id, doc.data() as ZoneDoc, c.addresses, c.deliveryOrders);
  },

  async create(input: CreateDeliveryZoneInput) {
    if (await findByName(input.name)) {
      throw new AppError(409, 'Delivery zone with this name already exists');
    }
    const ref = zones().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      name: input.name,
      nameLower: input.name.toLowerCase(),
      description: input.description ?? null,
      areas: input.areas ?? [],
      deliveryFeeCents: toCents(input.deliveryFee),
      minOrderAmountCents: toCents(input.minOrderAmount ?? 0),
      estimatedTime: input.estimatedTime ?? 30,
      sortOrder: input.sortOrder ?? 0,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });
    const created = await ref.get();
    return toDto(ref.id, created.data() as ZoneDoc, 0, 0);
  },

  async update(id: string, input: UpdateDeliveryZoneInput) {
    const ref = zones().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Delivery zone not found');
    const cur = existing.data() as ZoneDoc;

    if (input.name && input.name !== cur.name) {
      if (await findByName(input.name)) {
        throw new AppError(409, 'Delivery zone with this name already exists');
      }
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.description !== undefined) patch.description = input.description ?? null;
    if (input.areas !== undefined) patch.areas = input.areas;
    if (input.deliveryFee !== undefined) patch.deliveryFeeCents = toCents(input.deliveryFee);
    if (input.minOrderAmount !== undefined) patch.minOrderAmountCents = toCents(input.minOrderAmount);
    if (input.estimatedTime !== undefined) patch.estimatedTime = input.estimatedTime;
    if (input.sortOrder !== undefined) patch.sortOrder = input.sortOrder;
    if (input.isActive !== undefined) patch.isActive = input.isActive;

    await ref.update(patch);
    const after = await ref.get();
    const c = await countRefs(id);
    return toDto(ref.id, after.data() as ZoneDoc, c.addresses, c.deliveryOrders);
  },

  async delete(id: string) {
    const ref = zones().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Delivery zone not found');
    await ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
    return { message: 'Delivery zone deactivated' };
  },
};
