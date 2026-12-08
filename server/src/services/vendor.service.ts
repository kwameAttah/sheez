import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

export interface CreateVendorInput {
  name: string;
  contactPerson?: string;
  email?: string;
  phone?: string;
  address?: string;
  paymentTermDays?: number;
  notes?: string;
}

export interface UpdateVendorInput {
  name?: string;
  contactPerson?: string | null;
  email?: string | null;
  phone?: string | null;
  address?: string | null;
  paymentTermDays?: number;
  notes?: string | null;
  isActive?: boolean;
}

export interface VendorListParams {
  search?: string;
  isActive?: boolean;
  page?: number;
  limit?: number;
}

interface VendorDoc {
  name: string;
  nameLower: string;
  contactPerson: string | null;
  contactPersonLower: string | null;
  email: string | null;
  emailLower: string | null;
  phone: string | null;
  address: string | null;
  paymentTermDays: number;
  notes: string | null;
  isActive: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface VendorInvoiceDoc {
  vendorId: string;
  totalAmountCents: number;
  amountPaidCents: number;
  balanceDueCents: number;
}

function vendors() {
  return getTenantRoot().collection('vendors');
}

function vendorInvoices() {
  return getTenantRoot().collection('vendor_invoices');
}

function lower(value: string | null | undefined): string | null {
  return value ? value.toLowerCase() : null;
}

function toDto(id: string, data: VendorDoc, invoiceCount: number) {
  return {
    id,
    name: data.name,
    contactPerson: data.contactPerson,
    email: data.email,
    phone: data.phone,
    address: data.address,
    paymentTermDays: data.paymentTermDays,
    notes: data.notes,
    isActive: data.isActive,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    _count: { invoices: invoiceCount },
  };
}

async function findByName(name: string) {
  const snap = await vendors().where('nameLower', '==', name.toLowerCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

async function countInvoices(vendorId: string) {
  const snap = await vendorInvoices().where('vendorId', '==', vendorId).count().get();
  return snap.data().count;
}

async function searchByPrefix(term: string, limit: number) {
  const lowered = term.toLowerCase();
  const end = lowered + '';
  const fields = ['nameLower', 'contactPersonLower', 'emailLower'] as const;
  const merged = new Map<string, FirebaseFirestore.QueryDocumentSnapshot>();
  await Promise.all(
    fields.map(async (field) => {
      const snap = await vendors()
        .where(field, '>=', lowered)
        .where(field, '<=', end)
        .limit(limit)
        .get();
      for (const d of snap.docs) merged.set(d.id, d);
    })
  );
  return Array.from(merged.values());
}

export const vendorService = {
  async list(params: VendorListParams = {}) {
    const { search, isActive, page = 1, limit = 50 } = params;
    const skip = (page - 1) * limit;

    if (search) {
      const candidates = await searchByPrefix(search, limit * 4);
      let rows = candidates.map((d) => ({ id: d.id, data: d.data() as VendorDoc }));
      if (isActive !== undefined) rows = rows.filter((r) => r.data.isActive === isActive);
      rows.sort((a, b) => a.data.name.localeCompare(b.data.name));
      const total = rows.length;
      const paged = rows.slice(skip, skip + limit);
      const counts = await Promise.all(paged.map((r) => countInvoices(r.id)));
      return {
        data: paged.map((r, i) => toDto(r.id, r.data, counts[i])),
        pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
      };
    }

    let q: FirebaseFirestore.Query = vendors();
    if (isActive !== undefined) q = q.where('isActive', '==', isActive);
    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;

    const docsSnap = await q.orderBy('nameLower', 'asc').offset(skip).limit(limit).get();
    const counts = await Promise.all(docsSnap.docs.map((d) => countInvoices(d.id)));
    return {
      data: docsSnap.docs.map((d, i) => toDto(d.id, d.data() as VendorDoc, counts[i])),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getById(id: string) {
    const doc = await vendors().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Vendor not found');

    const invoicesSnap = await vendorInvoices()
      .where('vendorId', '==', id)
      .orderBy('invoiceDate', 'desc')
      .limit(10)
      .get();

    let totalInvoicedCents = 0;
    let totalPaidCents = 0;
    let totalBalanceCents = 0;
    const allInvoicesSnap = await vendorInvoices().where('vendorId', '==', id).get();
    for (const d of allInvoicesSnap.docs) {
      const data = d.data() as VendorInvoiceDoc;
      totalInvoicedCents += data.totalAmountCents ?? 0;
      totalPaidCents += data.amountPaidCents ?? 0;
      totalBalanceCents += data.balanceDueCents ?? 0;
    }

    return {
      ...toDto(doc.id, doc.data() as VendorDoc, allInvoicesSnap.size),
      invoices: invoicesSnap.docs.map((d) => ({
        id: d.id,
        ...(d.data() as Record<string, unknown>),
      })),
      totalInvoiced: fromCents(totalInvoicedCents),
      totalPaid: fromCents(totalPaidCents),
      totalOutstanding: fromCents(totalBalanceCents),
    };
  },

  async create(input: CreateVendorInput) {
    if (await findByName(input.name)) {
      throw new AppError(409, 'Vendor with this name already exists');
    }
    const ref = vendors().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      name: input.name,
      nameLower: input.name.toLowerCase(),
      contactPerson: input.contactPerson ?? null,
      contactPersonLower: lower(input.contactPerson),
      email: input.email ?? null,
      emailLower: lower(input.email),
      phone: input.phone ?? null,
      address: input.address ?? null,
      paymentTermDays: input.paymentTermDays ?? 30,
      notes: input.notes ?? null,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });
    const after = await ref.get();
    return toDto(ref.id, after.data() as VendorDoc, 0);
  },

  async update(id: string, input: UpdateVendorInput) {
    const ref = vendors().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Vendor not found');
    const cur = existing.data() as VendorDoc;

    if (input.name && input.name !== cur.name) {
      if (await findByName(input.name)) {
        throw new AppError(409, 'Vendor with this name already exists');
      }
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.contactPerson !== undefined) {
      patch.contactPerson = input.contactPerson ?? null;
      patch.contactPersonLower = lower(input.contactPerson);
    }
    if (input.email !== undefined) {
      patch.email = input.email ?? null;
      patch.emailLower = lower(input.email);
    }
    if (input.phone !== undefined) patch.phone = input.phone ?? null;
    if (input.address !== undefined) patch.address = input.address ?? null;
    if (input.paymentTermDays !== undefined) patch.paymentTermDays = input.paymentTermDays;
    if (input.notes !== undefined) patch.notes = input.notes ?? null;
    if (input.isActive !== undefined) patch.isActive = input.isActive;

    await ref.update(patch);
    const after = await ref.get();
    const count = await countInvoices(id);
    return toDto(ref.id, after.data() as VendorDoc, count);
  },

  async delete(id: string) {
    const ref = vendors().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Vendor not found');
    const count = await countInvoices(id);
    if (count > 0) {
      await ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
      return { message: 'Vendor deactivated' };
    }
    await ref.delete();
    return { message: 'Vendor deleted' };
  },
};
