import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

/**
 * Customer store credit — real money the customer can spend on a later order,
 * issued when an online order is cancelled and the shop offers credit instead of
 * (or alongside) a cash refund. This is CUSTOMER money and is entirely separate
 * from the platform-billing `credit_wallet` (which is tenant→platform credits).
 *
 * Model: each issuance is one ledger entry with a status that walks
 * OUTSTANDING → REDEEMED. Redemption is admin-tracked (staff mark an entry
 * "used/served" when the customer spends it on a later order) — there is no
 * automatic storefront deduction. The customer's spendable balance is the sum of
 * OUTSTANDING entries, mirrored onto `customers/{id}.storeCreditCents` for cheap
 * reads and display on the customer profile.
 *
 * Balance mutations use runTransaction + FieldValue.increment (mirrors
 * credit-wallet.service.ts) so concurrent issue/redeem never lose an update.
 */

export type StoreCreditStatus = 'OUTSTANDING' | 'REDEEMED';
export type StoreCreditType = 'ISSUED' | 'REDEEMED' | 'ADJUSTED';

interface StoreCreditEntryDoc {
  customerId: string;
  customerName: string | null;
  customerPhone: string | null;
  type: StoreCreditType;
  amountCents: number;
  balanceAfterCents: number;
  reason: string;
  // The cancelled order that generated the credit (ISSUED entries).
  sourceOrderId: string | null;
  sourceOrderNumber: string | null;
  // Where the customer spent it (set when REDEEMED). Free text so staff can note
  // an in-store sale, a phone order, or a storefront order number.
  redeemedNote: string | null;
  status: StoreCreditStatus;
  createdByUserId: string | null;
  redeemedByUserId: string | null;
  redeemedAt: Timestamp | null;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function ledger() {
  return getTenantRoot().collection('store_credit_ledger');
}
function customers() {
  return getTenantRoot().collection('customers');
}

function entryToDto(id: string, d: StoreCreditEntryDoc) {
  return {
    id,
    customerId: d.customerId,
    customerName: d.customerName,
    customerPhone: d.customerPhone,
    type: d.type,
    amount: fromCents(d.amountCents),
    balanceAfter: fromCents(d.balanceAfterCents),
    reason: d.reason,
    sourceOrderId: d.sourceOrderId,
    sourceOrderNumber: d.sourceOrderNumber,
    redeemedNote: d.redeemedNote,
    status: d.status,
    redeemedAt: d.redeemedAt?.toDate() ?? null,
    createdAt: d.createdAt?.toDate() ?? null,
  };
}

export const storeCreditService = {
  /** A customer's spendable balance (sum of OUTSTANDING credit), in cents. */
  async getBalanceCents(customerId: string): Promise<number> {
    const snap = await customers().doc(customerId).get();
    if (!snap.exists) return 0;
    const v = (snap.data() as { storeCreditCents?: number }).storeCreditCents;
    return Number.isFinite(v) ? (v as number) : 0;
  },

  /**
   * Issue store credit to a customer (e.g. on cancellation). Creates an
   * OUTSTANDING ledger entry and bumps the customer's balance atomically.
   */
  async issue(input: {
    customerId: string;
    amountCents: number;
    reason: string;
    sourceOrderId?: string | null;
    sourceOrderNumber?: string | null;
    userId?: string | null;
  }) {
    if (!Number.isFinite(input.amountCents) || input.amountCents <= 0) {
      throw new AppError(400, 'Store credit amount must be greater than zero.');
    }
    const custRef = customers().doc(input.customerId);
    const entryRef = ledger().doc();
    await custRef.firestore.runTransaction(async (t) => {
      const custSnap = await t.get(custRef);
      if (!custSnap.exists) throw new AppError(404, 'Customer not found');
      const cust = custSnap.data() as {
        name?: string;
        phone?: string;
        storeCreditCents?: number;
      };
      const before = Number.isFinite(cust.storeCreditCents) ? cust.storeCreditCents! : 0;
      const after = before + input.amountCents;
      t.update(custRef, {
        storeCreditCents: FieldValue.increment(input.amountCents),
        updatedAt: FieldValue.serverTimestamp(),
      });
      t.set(entryRef, {
        customerId: input.customerId,
        customerName: cust.name ?? null,
        customerPhone: cust.phone ?? null,
        type: 'ISSUED',
        amountCents: input.amountCents,
        balanceAfterCents: after,
        reason: input.reason,
        sourceOrderId: input.sourceOrderId ?? null,
        sourceOrderNumber: input.sourceOrderNumber ?? null,
        redeemedNote: null,
        status: 'OUTSTANDING',
        createdByUserId: input.userId ?? null,
        redeemedByUserId: null,
        redeemedAt: null,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    });
    const fresh = await entryRef.get();
    return entryToDto(entryRef.id, fresh.data() as StoreCreditEntryDoc);
  },

  /**
   * Mark an OUTSTANDING credit as redeemed ("served") — the customer spent it on
   * a later order. Flips the entry and decrements the customer's balance.
   */
  async markRedeemed(entryId: string, opts: { note?: string; userId?: string | null }) {
    const entryRef = ledger().doc(entryId);
    await entryRef.firestore.runTransaction(async (t) => {
      const snap = await t.get(entryRef);
      if (!snap.exists) throw new AppError(404, 'Store credit entry not found');
      const entry = snap.data() as StoreCreditEntryDoc;
      if (entry.type !== 'ISSUED') {
        throw new AppError(400, 'Only an issued credit can be marked as used.');
      }
      if (entry.status === 'REDEEMED') {
        throw new AppError(400, 'This credit has already been marked as used.');
      }
      const custRef = customers().doc(entry.customerId);
      const custSnap = await t.get(custRef);
      // Decrement the mirrored balance, floored at 0 (a manual balance edit could
      // otherwise drive it negative).
      const before = custSnap.exists
        ? ((custSnap.data() as { storeCreditCents?: number }).storeCreditCents ?? 0)
        : 0;
      const dec = Math.min(before, entry.amountCents);
      if (custSnap.exists && dec > 0) {
        t.update(custRef, {
          storeCreditCents: FieldValue.increment(-dec),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      t.update(entryRef, {
        status: 'REDEEMED',
        redeemedNote: opts.note?.trim() || null,
        redeemedByUserId: opts.userId ?? null,
        redeemedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    });
    const fresh = await entryRef.get();
    return entryToDto(entryId, fresh.data() as StoreCreditEntryDoc);
  },

  /**
   * List ledger entries, newest first. Filter by `status` (OUTSTANDING /
   * REDEEMED) and/or `customerId`. Paginated.
   */
  async list(params: {
    status?: StoreCreditStatus;
    customerId?: string;
    page?: number;
    limit?: number;
  }) {
    const { status, customerId, page = 1, limit = 50 } = params;
    const skip = (page - 1) * limit;
    let q: FirebaseFirestore.Query = ledger();
    if (customerId) q = q.where('customerId', '==', customerId);
    if (status) q = q.where('status', '==', status);
    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('createdAt', 'desc').offset(skip).limit(limit).get();
    return {
      data: docsSnap.docs.map((d) => entryToDto(d.id, d.data() as StoreCreditEntryDoc)),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  /** Totals for the admin header: outstanding credit + count. */
  async summary() {
    const snap = await ledger().where('status', '==', 'OUTSTANDING').get();
    let outstandingCents = 0;
    for (const d of snap.docs) {
      outstandingCents += (d.data() as StoreCreditEntryDoc).amountCents || 0;
    }
    return { outstanding: fromCents(outstandingCents), outstandingCount: snap.size };
  },
};
