import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { InvoiceStatus, PaymentMethod } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

export interface InvoiceItemInput {
  description: string;
  quantity: number;
  unitPrice: number;
  categoryId?: string;
}

export interface CreateInvoiceInput {
  vendorId: string;
  invoiceNumber: string;
  invoiceDate: string;
  dueDate: string;
  categoryId?: string;
  items: InvoiceItemInput[];
  taxAmount?: number;
  notes?: string;
  userId: string;
}

export interface RecordPaymentInput {
  amount: number;
  paymentMethod?: PaymentMethod;
  reference?: string;
  notes?: string;
  userId: string;
}

export interface InvoiceListParams {
  vendorId?: string;
  status?: InvoiceStatus;
  startDate?: string;
  endDate?: string;
  overdue?: boolean;
  page?: number;
  limit?: number;
}

interface ItemEmbed {
  id: string;
  description: string;
  quantity: number;
  unitPriceCents: number;
  amountCents: number;
  categoryId: string | null;
  categoryName: string | null;
}

interface InvoiceDoc {
  vendorId: string;
  vendorName: string;
  invoiceNumber: string;
  invoiceDate: Timestamp;
  dueDate: Timestamp;
  paidDate: Timestamp | null;
  subtotalCents: number;
  taxAmountCents: number;
  totalAmountCents: number;
  amountPaidCents: number;
  balanceDueCents: number;
  status: InvoiceStatus;
  categoryId: string | null;
  categoryName: string | null;
  notes: string | null;
  createdById: string;
  items: ItemEmbed[];
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface PaymentDoc {
  invoiceId: string;
  amountCents: number;
  paymentMethod: PaymentMethod;
  reference: string | null;
  notes: string | null;
  paidById: string;
  paymentDate: Timestamp;
}

function invoices() {
  return getTenantRoot().collection('vendor_invoices');
}
function payments() {
  return getTenantRoot().collection('vendor_invoice_payments');
}
function vendors() {
  return getTenantRoot().collection('vendors');
}
function financeCategories() {
  return getTenantRoot().collection('finance_categories');
}
function users() {
  return getTenantRoot().collection('users');
}

function itemId() {
  return invoices().doc().id;
}

function itemToDto(item: ItemEmbed) {
  return {
    id: item.id,
    description: item.description,
    quantity: item.quantity,
    unitPrice: fromCents(item.unitPriceCents),
    amount: fromCents(item.amountCents),
    categoryId: item.categoryId,
    category: item.categoryId
      ? { id: item.categoryId, name: item.categoryName }
      : null,
  };
}

async function userSnapshot(userId: string | null) {
  if (!userId) return null;
  const doc = await users().doc(userId).get();
  if (!doc.exists) return null;
  const data = doc.data() as { name: string };
  return { id: doc.id, name: data.name };
}

function toDto(
  id: string,
  data: InvoiceDoc,
  options: { paymentsList?: Array<{ id: string; data: PaymentDoc; paidBy: { id: string; name: string } | null }>; paymentsCount?: number; itemsCount?: number; createdBy?: { id: string; name: string } | null } = {}
) {
  return {
    id,
    vendorId: data.vendorId,
    vendor: { id: data.vendorId, name: data.vendorName },
    invoiceNumber: data.invoiceNumber,
    invoiceDate: data.invoiceDate.toDate(),
    dueDate: data.dueDate.toDate(),
    paidDate: data.paidDate?.toDate() ?? null,
    subtotal: fromCents(data.subtotalCents),
    taxAmount: fromCents(data.taxAmountCents),
    totalAmount: fromCents(data.totalAmountCents),
    amountPaid: fromCents(data.amountPaidCents),
    balanceDue: fromCents(data.balanceDueCents),
    status: data.status,
    categoryId: data.categoryId,
    category: data.categoryId
      ? { id: data.categoryId, name: data.categoryName }
      : null,
    notes: data.notes,
    createdById: data.createdById,
    createdBy: options.createdBy ?? null,
    items: data.items.map(itemToDto),
    payments: options.paymentsList?.map((p) => ({
      id: p.id,
      invoiceId: p.data.invoiceId,
      amount: fromCents(p.data.amountCents),
      paymentMethod: p.data.paymentMethod,
      reference: p.data.reference,
      notes: p.data.notes,
      paidById: p.data.paidById,
      paidBy: p.paidBy,
      paymentDate: p.data.paymentDate.toDate(),
    })),
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    _count: {
      items: options.itemsCount ?? data.items.length,
      payments: options.paymentsCount ?? 0,
    },
  };
}

async function findByInvoiceNumber(vendorId: string, invoiceNumber: string) {
  const snap = await invoices()
    .where('vendorId', '==', vendorId)
    .where('invoiceNumber', '==', invoiceNumber)
    .limit(1)
    .get();
  return snap.empty ? null : snap.docs[0];
}

async function countPayments(invoiceId: string) {
  const snap = await payments().where('invoiceId', '==', invoiceId).count().get();
  return snap.data().count;
}

export const vendorInvoiceService = {
  async list(params: InvoiceListParams = {}) {
    const { vendorId, status, startDate, endDate, overdue, page = 1, limit = 50 } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = invoices();
    if (vendorId) q = q.where('vendorId', '==', vendorId);
    if (status) q = q.where('status', '==', status);
    if (overdue) {
      q = q
        .where('status', 'in', ['PENDING', 'PARTIALLY_PAID'])
        .where('dueDate', '<', Timestamp.now());
    }
    if (startDate) q = q.where('invoiceDate', '>=', Timestamp.fromDate(new Date(startDate)));
    if (endDate) q = q.where('invoiceDate', '<=', Timestamp.fromDate(new Date(endDate)));

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('dueDate', 'asc').offset(skip).limit(limit).get();

    const enriched = await Promise.all(
      docsSnap.docs.map(async (d) => {
        const data = d.data() as InvoiceDoc;
        const [paymentsCount, createdBy] = await Promise.all([
          countPayments(d.id),
          userSnapshot(data.createdById),
        ]);
        return toDto(d.id, data, {
          paymentsCount,
          itemsCount: data.items.length,
          createdBy,
        });
      })
    );
    return {
      data: enriched,
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getById(id: string) {
    const doc = await invoices().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Invoice not found');
    const data = doc.data() as InvoiceDoc;

    const [paymentsSnap, createdBy] = await Promise.all([
      payments().where('invoiceId', '==', id).orderBy('paymentDate', 'desc').get(),
      userSnapshot(data.createdById),
    ]);

    const paymentsWithUser = await Promise.all(
      paymentsSnap.docs.map(async (p) => {
        const pdata = p.data() as PaymentDoc;
        const paidBy = await userSnapshot(pdata.paidById);
        return { id: p.id, data: pdata, paidBy };
      })
    );

    return toDto(doc.id, data, {
      paymentsList: paymentsWithUser,
      paymentsCount: paymentsSnap.size,
      createdBy,
    });
  },

  async create(input: CreateInvoiceInput) {
    const vendorDoc = await vendors().doc(input.vendorId).get();
    if (!vendorDoc.exists) throw new AppError(404, 'Vendor not found');
    const vendor = vendorDoc.data() as { name: string };

    if (await findByInvoiceNumber(input.vendorId, input.invoiceNumber)) {
      throw new AppError(409, 'Invoice number already exists for this vendor');
    }

    let categoryName: string | null = null;
    if (input.categoryId) {
      const c = await financeCategories().doc(input.categoryId).get();
      if (c.exists) categoryName = (c.data() as { name: string }).name;
    }

    // Snapshot per-item categories.
    const itemsEmbed: ItemEmbed[] = await Promise.all(
      input.items.map(async (item) => {
        let itemCategoryName: string | null = null;
        if (item.categoryId) {
          const c = await financeCategories().doc(item.categoryId).get();
          if (c.exists) itemCategoryName = (c.data() as { name: string }).name;
        }
        const unitPriceCents = toCents(item.unitPrice);
        return {
          id: itemId(),
          description: item.description,
          quantity: item.quantity,
          unitPriceCents,
          // A quantity may be fractional (1.5 kg), but money is whole pesewas.
          amountCents: Math.round(unitPriceCents * item.quantity),
          categoryId: item.categoryId ?? null,
          categoryName: itemCategoryName,
        };
      })
    );

    const subtotalCents = itemsEmbed.reduce((sum, i) => sum + i.amountCents, 0);
    const taxAmountCents = input.taxAmount !== undefined ? toCents(input.taxAmount) : 0;
    const totalAmountCents = subtotalCents + taxAmountCents;

    const ref = invoices().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      vendorId: input.vendorId,
      vendorName: vendor.name,
      invoiceNumber: input.invoiceNumber,
      invoiceDate: Timestamp.fromDate(new Date(input.invoiceDate)),
      dueDate: Timestamp.fromDate(new Date(input.dueDate)),
      paidDate: null,
      subtotalCents,
      taxAmountCents,
      totalAmountCents,
      amountPaidCents: 0,
      balanceDueCents: totalAmountCents,
      status: InvoiceStatus.PENDING,
      categoryId: input.categoryId ?? null,
      categoryName,
      notes: input.notes ?? null,
      createdById: input.userId,
      items: itemsEmbed,
      createdAt: now,
      updatedAt: now,
    });
    const after = await ref.get();
    const createdBy = await userSnapshot(input.userId);
    return toDto(ref.id, after.data() as InvoiceDoc, { createdBy });
  },

  async recordPayment(id: string, input: RecordPaymentInput) {
    const ref = invoices().doc(id);
    const result = await ref.firestore.runTransaction(async (t) => {
      const snap = await t.get(ref);
      if (!snap.exists) throw new AppError(404, 'Invoice not found');
      const cur = snap.data() as InvoiceDoc;
      if (cur.balanceDueCents <= 0) {
        throw new AppError(400, 'Invoice is already fully paid');
      }
      const amountCents = toCents(input.amount);
      if (amountCents > cur.balanceDueCents) {
        throw new AppError(400, 'Payment amount exceeds balance due');
      }
      const newAmountPaidCents = cur.amountPaidCents + amountCents;
      const newBalanceDueCents = cur.totalAmountCents - newAmountPaidCents;
      let newStatus = cur.status;
      if (newBalanceDueCents <= 0) newStatus = InvoiceStatus.PAID;
      else if (newAmountPaidCents > 0) newStatus = InvoiceStatus.PARTIALLY_PAID;

      const paymentRef = payments().doc();
      t.set(paymentRef, {
        invoiceId: id,
        amountCents,
        paymentMethod: input.paymentMethod ?? 'CASH',
        reference: input.reference ?? null,
        notes: input.notes ?? null,
        paidById: input.userId,
        paymentDate: FieldValue.serverTimestamp(),
      });
      t.update(ref, {
        amountPaidCents: newAmountPaidCents,
        balanceDueCents: newBalanceDueCents,
        status: newStatus,
        paidDate: newStatus === InvoiceStatus.PAID ? FieldValue.serverTimestamp() : cur.paidDate,
        updatedAt: FieldValue.serverTimestamp(),
      });
      return paymentRef.id;
    });
    void result;
    return this.getById(id);
  },

  async getAgingReport() {
    const today = Timestamp.now();
    const thirtyDays = new Date();
    thirtyDays.setDate(thirtyDays.getDate() - 30);
    const sixtyDays = new Date();
    sixtyDays.setDate(sixtyDays.getDate() - 60);

    const snap = await invoices()
      .where('status', 'in', ['PENDING', 'PARTIALLY_PAID'])
      .get();
    const buckets = {
      current: { amount: 0, count: 0 },
      over30: { amount: 0, count: 0 },
      over60: { amount: 0, count: 0 },
      over90: { amount: 0, count: 0 },
      total: { amount: 0, count: 0 },
    };
    for (const d of snap.docs) {
      const data = d.data() as InvoiceDoc;
      const dueMs = data.dueDate.toMillis();
      const balance = data.balanceDueCents;
      buckets.total.amount += balance;
      buckets.total.count++;
      if (dueMs >= today.toMillis()) {
        buckets.current.amount += balance;
        buckets.current.count++;
      } else if (dueMs >= thirtyDays.getTime()) {
        buckets.over30.amount += balance;
        buckets.over30.count++;
      } else if (dueMs >= sixtyDays.getTime()) {
        buckets.over60.amount += balance;
        buckets.over60.count++;
      } else {
        buckets.over90.amount += balance;
        buckets.over90.count++;
      }
    }
    return {
      current: { amount: fromCents(buckets.current.amount), count: buckets.current.count },
      over30: { amount: fromCents(buckets.over30.amount), count: buckets.over30.count },
      over60: { amount: fromCents(buckets.over60.amount), count: buckets.over60.count },
      over90: { amount: fromCents(buckets.over90.amount), count: buckets.over90.count },
      total: { amount: fromCents(buckets.total.amount), count: buckets.total.count },
    };
  },
};
