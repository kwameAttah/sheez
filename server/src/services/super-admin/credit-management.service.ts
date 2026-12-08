import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { toCents, fromCents } from '../../lib/money.js';
import { AppError } from '../../middleware/errorHandler.js';

const WALLET_DOC = 'wallet';

function creditPricing() {
  return appDb().collection('platform_credit_pricing');
}
function creditPackages() {
  return appDb().collection('platform_credit_packages');
}
function tenantDoc(tenantId: string) {
  return appDb().collection('tenants').doc(tenantId);
}

function pricingDto(id: string, d: any) {
  return {
    id,
    actionKey: d.actionKey,
    name: d.name,
    description: d.description ?? null,
    creditsRequired: d.creditsRequired,
    isActive: d.isActive,
    sortOrder: d.sortOrder,
    createdAt: d.createdAt?.toDate?.() ?? null,
    updatedAt: d.updatedAt?.toDate?.() ?? null,
  };
}
function packageDto(id: string, d: any) {
  return {
    id,
    name: d.name,
    credits: d.credits,
    price: fromCents(d.priceCents ?? 0),
    bonusCredits: d.bonusCredits,
    isActive: d.isActive,
    isPopular: d.isPopular,
    sortOrder: d.sortOrder,
    createdAt: d.createdAt?.toDate?.() ?? null,
    updatedAt: d.updatedAt?.toDate?.() ?? null,
  };
}

async function firstAdminUid(tenantId: string): Promise<string> {
  const snap = await tenantDoc(tenantId).collection('users').where('role', 'in', ['SYSTEM_ADMIN', 'OWNER', 'ADMIN']).limit(1).get();
  if (snap.empty) throw new AppError(500, 'No admin user found in tenant');
  return snap.docs[0].id;
}

export const creditManagementService = {
  async getCreditPricing() {
    const snap = await creditPricing().get();
    return snap.docs
      .map((d) => ({ id: d.id, data: d.data() as any }))
      .sort((a, b) => (a.data.sortOrder ?? 0) - (b.data.sortOrder ?? 0))
      .map((r) => pricingDto(r.id, r.data));
  },

  async updateCreditPricing(actionKey: string, creditsRequired: number) {
    const snap = await creditPricing().where('actionKey', '==', actionKey).limit(1).get();
    if (snap.empty) throw new AppError(404, `Credit pricing not found for action: ${actionKey}`);
    const ref = snap.docs[0].ref;
    await ref.set({ creditsRequired, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    return pricingDto(ref.id, (await ref.get()).data());
  },

  async getCreditPackages() {
    const snap = await creditPackages().get();
    return snap.docs
      .map((d) => ({ id: d.id, data: d.data() as any }))
      .sort((a, b) => (a.data.sortOrder ?? 0) - (b.data.sortOrder ?? 0))
      .map((r) => packageDto(r.id, r.data));
  },

  async createCreditPackage(input: {
    name: string;
    credits: number;
    price: number;
    bonusCredits?: number;
    isActive?: boolean;
    isPopular?: boolean;
    sortOrder?: number;
  }) {
    const now = FieldValue.serverTimestamp();
    const ref = creditPackages().doc();
    await ref.set({
      name: input.name,
      credits: input.credits,
      priceCents: toCents(input.price),
      bonusCredits: input.bonusCredits ?? 0,
      isActive: input.isActive ?? true,
      isPopular: input.isPopular ?? false,
      sortOrder: input.sortOrder ?? 0,
      createdAt: now,
      updatedAt: now,
    });
    return packageDto(ref.id, (await ref.get()).data());
  },

  async updateCreditPackage(
    id: string,
    input: {
      name?: string;
      credits?: number;
      price?: number;
      bonusCredits?: number;
      isActive?: boolean;
      isPopular?: boolean;
      sortOrder?: number;
    },
  ) {
    const ref = creditPackages().doc(id);
    if (!(await ref.get()).exists) throw new AppError(404, 'Credit package not found');

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) patch.name = input.name;
    if (input.credits !== undefined) patch.credits = input.credits;
    if (input.price !== undefined) patch.priceCents = toCents(input.price);
    if (input.bonusCredits !== undefined) patch.bonusCredits = input.bonusCredits;
    if (input.isActive !== undefined) patch.isActive = input.isActive;
    if (input.isPopular !== undefined) patch.isPopular = input.isPopular;
    if (input.sortOrder !== undefined) patch.sortOrder = input.sortOrder;
    await ref.set(patch, { merge: true });
    return packageDto(id, (await ref.get()).data());
  },

  async deleteCreditPackage(id: string) {
    const ref = creditPackages().doc(id);
    if (!(await ref.get()).exists) throw new AppError(404, 'Credit package not found');
    await ref.delete();
    return { success: true };
  },

  async getTenantCreditBalance(tenantId: string) {
    const doc = await tenantDoc(tenantId).collection('credit_wallet').doc(WALLET_DOC).get();
    if (!doc.exists) {
      return { id: WALLET_DOC, balance: 0, totalPurchased: 0, totalGranted: 0, totalSpent: 0, totalRefunded: 0 };
    }
    const d = doc.data() as any;
    return {
      id: WALLET_DOC,
      balance: d.balance ?? 0,
      totalPurchased: d.totalPurchased ?? 0,
      totalGranted: d.totalGranted ?? 0,
      totalSpent: d.totalSpent ?? 0,
      totalRefunded: d.totalRefunded ?? 0,
    };
  },

  async adjustTenantCredits(tenantId: string, amount: number, reason: string, superAdminId: string) {
    const db = appDb();
    const adminUid = await firstAdminUid(tenantId);

    // 1. Record adjustment (platform).
    await db.collection('tenant_credit_adjustments').add({
      tenantId,
      amount,
      reason,
      superAdminId,
      createdAt: FieldValue.serverTimestamp(),
    });

    // 2. Apply to the Firestore credit wallet + ledger atomically.
    const walletRef = tenantDoc(tenantId).collection('credit_wallet').doc(WALLET_DOC);
    return db.runTransaction(async (tx) => {
      const snap = await tx.get(walletRef);
      const cur = (snap.exists ? snap.data() : {}) as any;
      const balanceBefore = cur.balance ?? 0;
      const balanceAfter = balanceBefore + amount;

      tx.set(
        walletRef,
        {
          balance: balanceAfter,
          totalGranted: (cur.totalGranted ?? 0) + (amount > 0 ? amount : 0),
          totalPurchased: cur.totalPurchased ?? 0,
          totalSpent: cur.totalSpent ?? 0,
          totalRefunded: cur.totalRefunded ?? 0,
          updatedAt: FieldValue.serverTimestamp(),
          ...(snap.exists ? {} : { createdAt: FieldValue.serverTimestamp() }),
        },
        { merge: true },
      );

      const txRef = tenantDoc(tenantId).collection('credit_transactions').doc();
      tx.set(txRef, {
        type: 'ADJUSTMENT',
        amount: Math.abs(amount),
        balanceBefore,
        balanceAfter,
        description: `Super admin adjustment: ${reason}`,
        featureType: null,
        featureEntityId: null,
        purchaseAmountCents: null,
        paystackReference: null,
        paystackStatus: null,
        userId: adminUid,
        createdAt: FieldValue.serverTimestamp(),
      });

      return { id: WALLET_DOC, balance: balanceAfter };
    });
  },
};
