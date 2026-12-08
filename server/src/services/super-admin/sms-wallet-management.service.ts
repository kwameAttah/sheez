import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { toCents, fromCents } from '../../lib/money.js';
import { AppError } from '../../middleware/errorHandler.js';

const WALLET_DOC = 'wallet';

function tenantDoc(tenantId: string) {
  return appDb().collection('tenants').doc(tenantId);
}

async function firstAdminUid(tenantId: string): Promise<string> {
  const snap = await tenantDoc(tenantId).collection('users').where('role', 'in', ['SYSTEM_ADMIN', 'OWNER', 'ADMIN']).limit(1).get();
  if (snap.empty) throw new AppError(500, 'No admin user found in tenant');
  return snap.docs[0].id;
}

export const smsWalletManagementService = {
  async getTenantSmsBalance(tenantId: string) {
    const doc = await tenantDoc(tenantId).collection('sms_wallet').doc(WALLET_DOC).get();
    if (!doc.exists) {
      return { id: WALLET_DOC, balance: 0, totalTopUps: 0, totalSpent: 0, totalMessages: 0, updatedAt: null };
    }
    const d = doc.data() as any;
    return {
      id: WALLET_DOC,
      balance: fromCents(d.balanceCents ?? 0),
      totalTopUps: fromCents(d.totalTopUpsCents ?? 0),
      totalSpent: fromCents(d.totalSpentCents ?? 0),
      totalMessages: d.totalMessages ?? 0,
      updatedAt: d.updatedAt?.toDate?.() ?? null,
    };
  },

  async adjustTenantSmsBalance(tenantId: string, amount: number, reason: string, superAdminId: string) {
    const db = appDb();
    const adminUid = await firstAdminUid(tenantId);
    const amountCents = toCents(amount);

    // 1. Record adjustment (platform).
    await db.collection('tenant_sms_wallet_adjustments').add({
      tenantId,
      amountCents,
      reason,
      superAdminId,
      createdAt: FieldValue.serverTimestamp(),
    });

    // 2. Apply to the Firestore SMS wallet + ledger atomically.
    const walletRef = tenantDoc(tenantId).collection('sms_wallet').doc(WALLET_DOC);
    return db.runTransaction(async (tx) => {
      const snap = await tx.get(walletRef);
      const cur = (snap.exists ? snap.data() : {}) as any;
      const balanceBeforeCents = cur.balanceCents ?? 0;
      if (amountCents < 0 && balanceBeforeCents + amountCents < 0) {
        throw new AppError(
          400,
          `Insufficient balance. Current: GHS ${fromCents(balanceBeforeCents).toFixed(2)}, deduction: GHS ${fromCents(Math.abs(amountCents)).toFixed(2)}`,
        );
      }
      const balanceAfterCents = balanceBeforeCents + amountCents;

      tx.set(
        walletRef,
        {
          balanceCents: balanceAfterCents,
          totalTopUpsCents: (cur.totalTopUpsCents ?? 0) + (amountCents > 0 ? amountCents : 0),
          totalSpentCents: cur.totalSpentCents ?? 0,
          totalMessages: cur.totalMessages ?? 0,
          updatedAt: FieldValue.serverTimestamp(),
          ...(snap.exists ? {} : { createdAt: FieldValue.serverTimestamp() }),
        },
        { merge: true },
      );

      const txRef = tenantDoc(tenantId).collection('sms_wallet_transactions').doc();
      tx.set(txRef, {
        type: 'ADJUSTMENT',
        amountCents: Math.abs(amountCents),
        balanceBeforeCents,
        balanceAfterCents,
        description: `Super admin adjustment: ${reason}`,
        paystackReference: null,
        paystackStatus: null,
        campaignId: null,
        userId: adminUid,
        createdAt: FieldValue.serverTimestamp(),
      });

      return { id: WALLET_DOC, balance: fromCents(balanceAfterCents) };
    });
  },

  async getTenantSmsTransactions(
    tenantId: string,
    params: { page?: number; limit?: number; type?: string },
  ) {
    const { page = 1, limit = 50, type } = params;

    const snap = await tenantDoc(tenantId).collection('sms_wallet_transactions').get();
    let rows = snap.docs.map((d) => ({ id: d.id, data: d.data() as any }));

    // Hide incomplete top-ups (PENDING Paystack), matching the prior query.
    rows = rows.filter((r) => r.data.type !== 'TOP_UP' || r.data.paystackStatus === 'SUCCESS');
    if (type) rows = rows.filter((r) => r.data.type === type);
    rows.sort((a, b) => (b.data.createdAt?.toMillis?.() ?? 0) - (a.data.createdAt?.toMillis?.() ?? 0));

    const total = rows.length;
    const pageRows = rows.slice((page - 1) * limit, (page - 1) * limit + limit);

    // Enrich user + campaign snapshots.
    const userIds = [...new Set(pageRows.map((r) => r.data.userId).filter(Boolean))] as string[];
    const campaignIds = [...new Set(pageRows.map((r) => r.data.campaignId).filter(Boolean))] as string[];
    const [userDocs, campaignDocs] = await Promise.all([
      Promise.all(userIds.map((id) => tenantDoc(tenantId).collection('users').doc(id).get())),
      Promise.all(campaignIds.map((id) => tenantDoc(tenantId).collection('sms_campaigns').doc(id).get())),
    ]);
    const userMap = new Map(userDocs.filter((d) => d.exists).map((d) => [d.id, d.data() as any]));
    const campaignMap = new Map(campaignDocs.filter((d) => d.exists).map((d) => [d.id, d.data() as any]));

    return {
      data: pageRows.map((r) => ({
        id: r.id,
        type: r.data.type,
        amount: fromCents(r.data.amountCents ?? 0),
        balanceBefore: fromCents(r.data.balanceBeforeCents ?? 0),
        balanceAfter: fromCents(r.data.balanceAfterCents ?? 0),
        description: r.data.description ?? null,
        paystackStatus: r.data.paystackStatus ?? null,
        createdAt: r.data.createdAt?.toDate?.() ?? null,
        user: r.data.userId && userMap.get(r.data.userId)
          ? { id: r.data.userId, name: userMap.get(r.data.userId).name }
          : null,
        campaign: r.data.campaignId && campaignMap.get(r.data.campaignId)
          ? {
              id: r.data.campaignId,
              campaignNumber: campaignMap.get(r.data.campaignId).campaignNumber,
              name: campaignMap.get(r.data.campaignId).name,
            }
          : null,
      })),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },
};
