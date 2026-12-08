import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import crypto from 'crypto';
import { appDb } from '../lib/firestore.js';
import { fromCents } from '../lib/money.js';
import { getTenantRoot, getTenantId, getTenantSlug } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';
import { paystackService } from './paystack.service.js';
import { smsConfigService } from './sms-config.service.js';

/**
 * Credit wallet — singleton per tenant. The wallet stores integer credit
 * counts (these are platform-internal credits, NOT money).
 *
 * Credit packages/pricing are platform data in Firestore
 * (platform_credit_packages / platform_credit_pricing); package price is stored
 * as priceCents.
 */

const WALLET_DOC = 'wallet';

interface WalletDoc {
  balance: number;
  totalPurchased: number;
  totalSpent: number;
  totalRefunded: number;
  totalGranted: number;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface CreditTransactionDoc {
  type: 'PURCHASE' | 'DEBIT' | 'REFUND' | 'ADMIN_GRANT' | 'TRIAL_GRANT';
  amount: number;
  balanceBefore: number;
  balanceAfter: number;
  description: string;
  featureType: string | null;
  featureEntityId: string | null;
  purchaseAmountCents: number | null;
  paystackReference: string | null;
  paystackStatus: 'PENDING' | 'SUCCESS' | 'FAILED' | null;
  userId: string | null;
  createdAt: Timestamp;
}

function walletRef() {
  return getTenantRoot().collection('credit_wallet').doc(WALLET_DOC);
}

function creditTransactions() {
  return getTenantRoot().collection('credit_transactions');
}

let pricingCache: Map<string, number> | null = null;
let pricingCacheTime = 0;
const PRICING_CACHE_TTL = 60_000;

const DEFAULT_WALLET: Omit<WalletDoc, 'createdAt' | 'updatedAt'> = {
  balance: 0,
  totalPurchased: 0,
  totalSpent: 0,
  totalRefunded: 0,
  totalGranted: 0,
};

function walletToDto(data: WalletDoc) {
  return {
    id: WALLET_DOC,
    balance: data.balance,
    totalPurchased: data.totalPurchased,
    totalSpent: data.totalSpent,
    totalRefunded: data.totalRefunded,
    totalGranted: data.totalGranted,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
  };
}

async function ensureWallet() {
  const ref = walletRef();
  const doc = await ref.get();
  if (!doc.exists) {
    const now = FieldValue.serverTimestamp();
    await ref.set({ ...DEFAULT_WALLET, createdAt: now, updatedAt: now });
    return (await ref.get()).data() as WalletDoc;
  }
  return doc.data() as WalletDoc;
}

export const creditWalletService = {
  async getBalance() {
    const data = await ensureWallet();
    return walletToDto(data);
  },

  async getTransactions(params: {
    page?: number;
    limit?: number;
    type?: string;
    featureType?: string;
    startDate?: string;
    endDate?: string;
  }) {
    const { page = 1, limit = 50, type, featureType, startDate, endDate } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = creditTransactions();
    if (type) q = q.where('type', '==', type);
    if (featureType) q = q.where('featureType', '==', featureType);
    if (startDate) q = q.where('createdAt', '>=', Timestamp.fromDate(new Date(startDate)));
    if (endDate) q = q.where('createdAt', '<=', Timestamp.fromDate(new Date(endDate)));

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('createdAt', 'desc').offset(skip).limit(limit).get();
    return {
      data: docsSnap.docs.map((d) => {
        const data = d.data() as CreditTransactionDoc;
        return {
          id: d.id,
          type: data.type,
          amount: data.amount,
          balanceBefore: data.balanceBefore,
          balanceAfter: data.balanceAfter,
          description: data.description,
          featureType: data.featureType,
          featureEntityId: data.featureEntityId,
          purchaseAmount:
            data.purchaseAmountCents !== null ? data.purchaseAmountCents / 100 : null,
          paystackReference: data.paystackReference,
          paystackStatus: data.paystackStatus,
          userId: data.userId,
          createdAt: data.createdAt.toDate(),
        };
      }),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async initPurchase(input: {
    packageId: string;
    email: string;
    callbackUrl: string;
    userId: string;
  }) {
    const pkgDoc = await appDb().collection('platform_credit_packages').doc(input.packageId).get();
    const pkg = pkgDoc.exists ? (pkgDoc.data() as any) : null;
    if (!pkg || !pkg.isActive) {
      throw new AppError(404, 'Credit package not found or inactive');
    }

    const totalCredits = pkg.credits + pkg.bonusCredits;
    const reference = `credit-purchase-${Date.now()}-${crypto.randomBytes(4).toString('hex')}`;

    const wallet = await ensureWallet();

    const txRef = creditTransactions().doc();
    await txRef.set({
      type: 'PURCHASE',
      amount: totalCredits,
      balanceBefore: wallet.balance,
      balanceAfter: wallet.balance,
      description: `Credit purchase: ${pkg.name} (${totalCredits} credits)`,
      featureType: null,
      featureEntityId: null,
      purchaseAmountCents: pkg.priceCents ?? 0,
      paystackReference: reference,
      paystackStatus: 'PENDING',
      userId: input.userId,
      createdAt: FieldValue.serverTimestamp(),
    });

    // Credits are platform currency, so the purchase collects into the central
    // Sheez account — never the tenant's own keys (see getWalletPaystackKeys).
    const keys = await smsConfigService.getWalletPaystackKeys();
    if (!keys.secretKey) {
      throw new AppError(
        400,
        'Credit purchases are unavailable — the Sheez payment gateway is not configured yet.',
      );
    }

    const result = await paystackService.initializeTransaction({
      email: input.email,
      amount: fromCents(pkg.priceCents ?? 0),
      reference,
      callbackUrl: input.callbackUrl,
      secretKey: keys.secretKey,
      metadata: {
        type: 'credit_wallet_purchase',
        packageId: input.packageId,
        credits: totalCredits,
        userId: input.userId,
        // The webhook has no tenant context of its own — see initTopUp.
        tenantId: getTenantId(),
        tenantSlug: getTenantSlug(),
      },
    });

    if (!result.success) {
      await txRef.update({ paystackStatus: 'FAILED' });
      throw new AppError(400, result.errorMessage || 'Failed to initialize payment');
    }

    return {
      authorizationUrl: result.authorizationUrl,
      reference,
      accessCode: result.accessCode,
    };
  },

  async verifyPurchase(reference: string, _userId: string) {
    // Same (central) account the charge was initialized on.
    const keys = await smsConfigService.getWalletPaystackKeys();
    if (!keys.secretKey) {
      throw new AppError(
        400,
        'Credit purchases are unavailable — the Sheez payment gateway is not configured yet.',
      );
    }

    const txSnap = await creditTransactions()
      .where('paystackReference', '==', reference)
      .limit(1)
      .get();
    if (txSnap.empty) throw new AppError(404, 'Transaction not found');
    const txDoc = txSnap.docs[0];
    const txData = txDoc.data() as CreditTransactionDoc;

    if (txData.paystackStatus === 'SUCCESS') {
      return { message: 'Transaction already verified', balance: await this.getBalance() };
    }

    const result = await paystackService.verifyTransaction(reference, keys.secretKey);
    if (!result.success) {
      await txDoc.ref.update({ paystackStatus: 'FAILED' });
      throw new AppError(400, result.errorMessage || 'Payment verification failed');
    }

    const credits = txData.amount;
    const ref = walletRef();
    // Claim the PENDING -> SUCCESS flip inside the transaction so only one caller
    // credits: the Paystack webhook and the client's /verify both complete a
    // purchase now, and they race. See smsWalletService.verifyTopUp.
    const updatedWallet = await ref.firestore.runTransaction(async (t) => {
      // All reads before any writes.
      const txSnapInTxn = await t.get(txDoc.ref);
      if (
        !txSnapInTxn.exists ||
        (txSnapInTxn.data() as CreditTransactionDoc).paystackStatus === 'SUCCESS'
      ) {
        return null;
      }

      const snap = await t.get(ref);
      const cur = snap.exists
        ? (snap.data() as WalletDoc)
        : ({
            ...DEFAULT_WALLET,
            createdAt: Timestamp.now(),
            updatedAt: Timestamp.now(),
          } as WalletDoc);
      const newBalance = cur.balance + credits;
      const newWallet: WalletDoc = {
        ...cur,
        balance: newBalance,
        totalPurchased: cur.totalPurchased + credits,
        updatedAt: Timestamp.now(),
      };
      if (snap.exists) {
        t.update(ref, {
          balance: FieldValue.increment(credits),
          totalPurchased: FieldValue.increment(credits),
          updatedAt: FieldValue.serverTimestamp(),
        });
      } else {
        t.set(ref, {
          ...DEFAULT_WALLET,
          balance: credits,
          totalPurchased: credits,
          createdAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      t.update(txDoc.ref, {
        balanceAfter: newBalance,
        paystackStatus: 'SUCCESS',
      });
      return newWallet;
    });

    if (!updatedWallet) {
      return { message: 'Transaction already verified', balance: await this.getBalance() };
    }

    return {
      message: `Successfully purchased ${credits} credits`,
      balance: walletToDto(updatedWallet),
    };
  },

  async debit(input: {
    featureType: string;
    amount: number;
    description: string;
    featureEntityId?: string;
    userId: string;
  }) {
    const ref = walletRef();
    const result = await ref.firestore.runTransaction(async (t) => {
      const snap = await t.get(ref);
      if (!snap.exists) {
        throw new AppError(402, 'Insufficient credits. Please purchase more credits.');
      }
      const cur = snap.data() as WalletDoc;
      if (cur.balance < input.amount) {
        throw new AppError(402, 'Insufficient credits. Please purchase more credits.');
      }
      const newBalance = cur.balance - input.amount;
      t.update(ref, {
        balance: FieldValue.increment(-input.amount),
        totalSpent: FieldValue.increment(input.amount),
        updatedAt: FieldValue.serverTimestamp(),
      });
      const txRef = creditTransactions().doc();
      t.set(txRef, {
        type: 'DEBIT',
        amount: input.amount,
        balanceBefore: cur.balance,
        balanceAfter: newBalance,
        description: input.description,
        featureType: input.featureType,
        featureEntityId: input.featureEntityId ?? null,
        purchaseAmountCents: null,
        paystackReference: null,
        paystackStatus: null,
        userId: input.userId,
        createdAt: FieldValue.serverTimestamp(),
      });
      return { ...cur, balance: newBalance, totalSpent: cur.totalSpent + input.amount };
    });
    return walletToDto(result as WalletDoc);
  },

  async refund(input: {
    featureType: string;
    amount: number;
    description: string;
    featureEntityId?: string;
    userId: string;
  }) {
    const ref = walletRef();
    const result = await ref.firestore.runTransaction(async (t) => {
      const snap = await t.get(ref);
      if (!snap.exists) throw new AppError(500, 'Credit wallet not found');
      const cur = snap.data() as WalletDoc;
      const newBalance = cur.balance + input.amount;
      t.update(ref, {
        balance: FieldValue.increment(input.amount),
        totalRefunded: FieldValue.increment(input.amount),
        updatedAt: FieldValue.serverTimestamp(),
      });
      const txRef = creditTransactions().doc();
      t.set(txRef, {
        type: 'REFUND',
        amount: input.amount,
        balanceBefore: cur.balance,
        balanceAfter: newBalance,
        description: input.description,
        featureType: input.featureType,
        featureEntityId: input.featureEntityId ?? null,
        purchaseAmountCents: null,
        paystackReference: null,
        paystackStatus: null,
        userId: input.userId,
        createdAt: FieldValue.serverTimestamp(),
      });
      return { ...cur, balance: newBalance, totalRefunded: cur.totalRefunded + input.amount };
    });
    return walletToDto(result as WalletDoc);
  },

  async grant(input: { amount: number; description: string; userId: string }) {
    const ref = walletRef();
    const result = await ref.firestore.runTransaction(async (t) => {
      const snap = await t.get(ref);
      const cur: WalletDoc = snap.exists
        ? (snap.data() as WalletDoc)
        : ({
            ...DEFAULT_WALLET,
            createdAt: Timestamp.now(),
            updatedAt: Timestamp.now(),
          } as WalletDoc);
      const newBalance = cur.balance + input.amount;
      if (snap.exists) {
        t.update(ref, {
          balance: FieldValue.increment(input.amount),
          totalGranted: FieldValue.increment(input.amount),
          updatedAt: FieldValue.serverTimestamp(),
        });
      } else {
        t.set(ref, {
          ...DEFAULT_WALLET,
          balance: input.amount,
          totalGranted: input.amount,
          createdAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      const txRef = creditTransactions().doc();
      t.set(txRef, {
        type: 'ADMIN_GRANT',
        amount: input.amount,
        balanceBefore: cur.balance,
        balanceAfter: newBalance,
        description: input.description,
        featureType: null,
        featureEntityId: null,
        purchaseAmountCents: null,
        paystackReference: null,
        paystackStatus: null,
        userId: input.userId,
        createdAt: FieldValue.serverTimestamp(),
      });
      return { ...cur, balance: newBalance, totalGranted: cur.totalGranted + input.amount };
    });
    return walletToDto(result as WalletDoc);
  },

  async grantTrial(amount: number, userId: string) {
    return this.grant({
      amount,
      description: `Trial credits grant: ${amount} credits`,
      userId,
    });
  },

  async hasCredits(amount: number): Promise<boolean> {
    const doc = await walletRef().get();
    if (!doc.exists) return false;
    const data = doc.data() as WalletDoc;
    return data.balance >= amount;
  },

  async getFeatureCost(featureType: string): Promise<number> {
    if (pricingCache && Date.now() - pricingCacheTime < PRICING_CACHE_TTL) {
      return pricingCache.get(featureType) ?? 0;
    }
    const snap = await appDb().collection('platform_credit_pricing').where('isActive', '==', true).get();
    pricingCache = new Map();
    for (const d of snap.docs) {
      const record = d.data() as { actionKey: string; creditsRequired: number };
      pricingCache.set(record.actionKey, record.creditsRequired);
    }
    pricingCacheTime = Date.now();
    return pricingCache.get(featureType) ?? 0;
  },
};
