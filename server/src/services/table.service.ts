import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { TableStatus } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';

export interface CreateTableInput {
  number: string;
  name?: string;
  capacity?: number;
  sortOrder?: number;
}

export interface UpdateTableInput {
  number?: string;
  name?: string;
  capacity?: number;
  status?: TableStatus;
  sortOrder?: number;
  isActive?: boolean;
}

interface TableDoc {
  number: string;
  numberLower: string;
  name: string | null;
  capacity: number;
  status: TableStatus;
  sortOrder: number;
  isActive: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function tables() {
  return getTenantRoot().collection('tables');
}

function sales() {
  return getTenantRoot().collection('sales');
}

function toDto(id: string, data: TableDoc, salesCount: number) {
  return {
    id,
    number: data.number,
    name: data.name,
    capacity: data.capacity,
    status: data.status,
    sortOrder: data.sortOrder,
    isActive: data.isActive,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    _count: { sales: salesCount },
  };
}

async function findByNumber(num: string) {
  const snap = await tables().where('numberLower', '==', num.toLowerCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

async function countSales(tableId: string) {
  const snap = await sales().where('tableId', '==', tableId).count().get();
  return snap.data().count;
}

export const tableService = {
  async list(activeOnly?: boolean) {
    let q: FirebaseFirestore.Query = tables();
    if (activeOnly) q = q.where('isActive', '==', true);
    const snap = await q.orderBy('sortOrder', 'asc').get();
    const counts = await Promise.all(snap.docs.map((d) => countSales(d.id)));
    const enriched = snap.docs.map((d, i) => toDto(d.id, d.data() as TableDoc, counts[i]));
    enriched.sort((a, b) => {
      if (a.sortOrder !== b.sortOrder) return a.sortOrder - b.sortOrder;
      return a.number.localeCompare(b.number);
    });
    return enriched;
  },

  async getById(id: string) {
    const doc = await tables().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Table not found');
    const count = await countSales(id);
    return toDto(doc.id, doc.data() as TableDoc, count);
  },

  async getAvailable() {
    const snap = await tables()
      .where('isActive', '==', true)
      .where('status', '==', TableStatus.AVAILABLE)
      .orderBy('sortOrder', 'asc')
      .get();
    const enriched = snap.docs.map((d) => toDto(d.id, d.data() as TableDoc, 0));
    enriched.sort((a, b) => {
      if (a.sortOrder !== b.sortOrder) return a.sortOrder - b.sortOrder;
      return a.number.localeCompare(b.number);
    });
    return enriched;
  },

  async create(input: CreateTableInput) {
    if (await findByNumber(input.number)) {
      throw new AppError(409, 'Table with this number already exists');
    }
    const ref = tables().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      number: input.number,
      numberLower: input.number.toLowerCase(),
      name: input.name ?? null,
      capacity: input.capacity ?? 4,
      status: TableStatus.AVAILABLE,
      sortOrder: input.sortOrder ?? 0,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });
    const created = await ref.get();
    return toDto(ref.id, created.data() as TableDoc, 0);
  },

  async update(id: string, input: UpdateTableInput) {
    const ref = tables().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Table not found');
    const cur = existing.data() as TableDoc;

    if (input.number && input.number !== cur.number) {
      if (await findByNumber(input.number)) {
        throw new AppError(409, 'Table with this number already exists');
      }
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.number !== undefined) {
      patch.number = input.number;
      patch.numberLower = input.number.toLowerCase();
    }
    if (input.name !== undefined) patch.name = input.name ?? null;
    if (input.capacity !== undefined) patch.capacity = input.capacity;
    if (input.status !== undefined) patch.status = input.status;
    if (input.sortOrder !== undefined) patch.sortOrder = input.sortOrder;
    if (input.isActive !== undefined) patch.isActive = input.isActive;

    await ref.update(patch);
    const after = await ref.get();
    return toDto(ref.id, after.data() as TableDoc, await countSales(id));
  },

  async updateStatus(id: string, status: TableStatus) {
    const ref = tables().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Table not found');
    await ref.update({ status, updatedAt: FieldValue.serverTimestamp() });
    const after = await ref.get();
    return toDto(ref.id, after.data() as TableDoc, await countSales(id));
  },

  async delete(id: string) {
    const ref = tables().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Table not found');
    await ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
    return { message: 'Table deactivated' };
  },
};
