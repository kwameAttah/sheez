import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import crypto from 'crypto';
import { WalletTxnType, PaystackPaymentStatus } from '../constants/enums.js';
import { getTenantRoot, getTenantId, getTenantSlug } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';
import { smsConfigService } from './sms-config.service.js';
import { paystackService } from './paystack.service.js';
import { smsAuditService } from './sms-audit.service.js';

const WALLET_DOC = 'wallet';

/**
 * Wallet docs live under `sms_wallet/{walletKey}`. The default `'wallet'` doc
 * is the original (and, in unified walletMode, only) messaging wallet; in
 * `separate` mode EMAIL and AI charges route to their own docs. Every function
 * below defaults `walletKey` to `'wallet'`, so all pre-existing call sites are
 * byte-identical.
 */
export type WalletKey = 'wallet' | 'email' | 'ai';
export const WALLET_KEYS: WalletKey[] = ['wallet', 'email', 'ai'];

interface WalletDoc {
  balanceCents: number;
  totalTopUpsCents: number;
  totalSpentCents: number;
  totalMessages: number;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface WalletTxnDoc {
  type: WalletTxnType;
  amountCents: number;
  balanceBeforeCents: number;
  balanceAfterCents: number;
  description: string | null;
  paystackReference: string | null;
  paystackStatus: PaystackPaymentStatus | null;
  // MANUAL = credited by platform staff for an OFFLINE payment (bank/momo/cash),
  // with an optional note and proof-of-payment image. Absent on Paystack-collected
  // top-ups. Lets getTransactions surface manual top-ups (which carry no
  // paystackStatus) without also showing incomplete Paystack ones.
  source?: 'PAYSTACK' | 'MANUAL' | null;
  note?: string | null;
  proofUrl?: string | null;
  // Which wallet doc this row moved money in. Absent/null = the default
  // 'wallet' (all rows written before walletMode existed).
  walletKey?: WalletKey | null;
  // Which service a DEBIT/REFUND was for (SMS | WHATSAPP | EMAIL | AI). Absent
  // on old rows and on top-ups.
  channel?: string | null;
  campaignId: string | null;
  userId: string;
  /**
   * The top-up was collected on Paystack TEST keys, so no real money moved even
   * though the credit is real and spendable. Tagged here so a test top-up is
   * never mistaken for revenue when reconciling the ledger.
   */
  isTest?: boolean;
  createdAt: Timestamp;
}

const DEFAULTS: Omit<WalletDoc, 'createdAt' | 'updatedAt'> = {
  balanceCents: 0,
  totalTopUpsCents: 0,
  totalSpentCents: 0,
  totalMessages: 0,
};

function walletRef(walletKey: WalletKey = WALLET_DOC) {
  return getTenantRoot().collection('sms_wallet').doc(walletKey);
}
function txns() {
  return getTenantRoot().collection('sms_wallet_transactions');
}
function campaigns() {
  return getTenantRoot().collection('sms_campaigns');
}
function users() {
  return getTenantRoot().collection('users');
}

async function ensureWallet(walletKey: WalletKey = WALLET_DOC): Promise<WalletDoc> {
  const ref = walletRef(walletKey);
  const doc = await ref.get();
  if (!doc.exists) {
    const now = FieldValue.serverTimestamp();
    await ref.set({ ...DEFAULTS, createdAt: now, updatedAt: now });
    return (await ref.get()).data() as WalletDoc;
  }
  return doc.data() as WalletDoc;
}

function walletToDto(data: WalletDoc, resellPrice: number, walletKey: WalletKey = WALLET_DOC) {
  const balance = fromCents(data.balanceCents);
  const estimatedMessagesRemaining = resellPrice > 0 ? Math.floor(balance / resellPrice) : 0;
  return {
    id: walletKey,
    balance,
    totalTopUps: fromCents(data.totalTopUpsCents),
    totalSpent: fromCents(data.totalSpentCents),
    totalMessages: data.totalMessages,
    estimatedMessagesRemaining,
    updatedAt: data.updatedAt.toDate(),
  };
}

async function userSnapshot(userId: string | null) {
  if (!userId) return null;
  const doc = await users().doc(userId).get();
  if (!doc.exists) return null;
  return { id: doc.id, name: (doc.data() as { name: string }).name };
}

async function campaignSnapshot(campaignId: string | null) {
  if (!campaignId) return null;
  const doc = await campaigns().doc(campaignId).get();
  if (!doc.exists) return null;
  const data = doc.data() as { campaignNumber: string; name: string };
  return { id: doc.id, campaignNumber: data.campaignNumber, name: data.name };
}

export const smsWalletService = {
  async getBalance(walletKey: WalletKey = WALLET_DOC) {
    const data = await ensureWallet(walletKey);
    const config = await smsConfigService.getRaw();
    return walletToDto(data, config.resellPrice, walletKey);
  },

  /**
   * Has this wallet EVER been topped up? The metering "no-op until funded"
   * gate: a tenant that never funded a wallet is never charged (and the wallet
   * doc may not even exist — that reads as unfunded, not as an error).
   */
  async isFunded(walletKey: WalletKey = WALLET_DOC): Promise<boolean> {
    const doc = await walletRef(walletKey).get();
    if (!doc.exists) return false;
    return ((doc.data() as WalletDoc).totalTopUpsCents ?? 0) > 0;
  },

  async getTransactions(params: {
    page?: number;
    limit?: number;
    type?: WalletTxnType;
    startDate?: string;
    endDate?: string;
    walletKey?: WalletKey;
  }) {
    const { page = 1, limit = 50, type, startDate, endDate, walletKey } = params;
    const skip = (page - 1) * limit;

    // A non-default wallet ('email' / 'ai') has few rows: fetch them by the
    // single-field walletKey index (no composite needed), sort + page in
    // memory. The default path stays the indexed createdAt query and treats
    // rows with no walletKey (all pre-walletMode history) as 'wallet'.
    if (walletKey && walletKey !== WALLET_DOC) {
      const snap = await txns().where('walletKey', '==', walletKey).limit(500).get();
      const rows = snap.docs
        .filter((d) => {
          const data = d.data() as WalletTxnDoc;
          if (type && data.type !== type) return false;
          if (
            data.type === 'TOP_UP' &&
            data.source !== 'MANUAL' &&
            data.paystackStatus !== 'SUCCESS'
          ) {
            return false;
          }
          return true;
        })
        .sort(
          (a, b) =>
            ((b.data() as WalletTxnDoc).createdAt?.toMillis?.() ?? 0) -
            ((a.data() as WalletTxnDoc).createdAt?.toMillis?.() ?? 0),
        );
      const pageDocs = rows.slice(skip, skip + limit);
      const enrichedAlt = await Promise.all(pageDocs.map((d) => this._enrichTxn(d)));
      return {
        data: enrichedAlt,
        pagination: {
          page,
          limit,
          total: rows.length,
          totalPages: Math.ceil(rows.length / limit) || 1,
        },
      };
    }

    let q: FirebaseFirestore.Query = txns();
    if (type) q = q.where('type', '==', type);
    if (startDate) q = q.where('createdAt', '>=', Timestamp.fromDate(new Date(startDate)));
    if (endDate) q = q.where('createdAt', '<=', Timestamp.fromDate(new Date(endDate)));

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('createdAt', 'desc').offset(skip).limit(limit).get();

    // Hide incomplete top-ups (PENDING/FAILED Paystack payments).
    const filtered = docsSnap.docs.filter((d) => {
      const data = d.data() as WalletTxnDoc;
      // Hide only INCOMPLETE Paystack top-ups. Manual (offline) top-ups have no
      // paystackStatus but are always real and complete, so they must show.
      if (
        data.type === 'TOP_UP' &&
        data.source !== 'MANUAL' &&
        data.paystackStatus !== 'SUCCESS'
      ) {
        return false;
      }
      // When a wallet is explicitly requested, scope to it (missing field on
      // old rows = the default wallet).
      if (walletKey && (data.walletKey ?? WALLET_DOC) !== walletKey) {
        return false;
      }
      return true;
    });

    const enriched = await Promise.all(filtered.map((d) => this._enrichTxn(d)));
    return {
      data: enriched,
      pagination: { page, limit, total: filtered.length, totalPages: Math.ceil(total / limit) },
    };
  },

  /** Shared ledger-row shaping (user + campaign snapshots, cents → GHS). */
  async _enrichTxn(d: FirebaseFirestore.QueryDocumentSnapshot) {
    const data = d.data() as WalletTxnDoc;
    const [user, campaign] = await Promise.all([
      userSnapshot(data.userId),
      campaignSnapshot(data.campaignId),
    ]);
    return {
      id: d.id,
      type: data.type,
      amount: fromCents(data.amountCents),
      balanceBefore: fromCents(data.balanceBeforeCents),
      balanceAfter: fromCents(data.balanceAfterCents),
      description: data.description,
      paystackReference: data.paystackReference,
      paystackStatus: data.paystackStatus,
      source: data.source ?? null,
      note: data.note ?? null,
      proofUrl: data.proofUrl ?? null,
      walletKey: data.walletKey ?? WALLET_DOC,
      channel: data.channel ?? null,
      campaignId: data.campaignId,
      campaign,
      userId: data.userId,
      user,
      createdAt: data.createdAt.toDate(),
    };
  },

  async initTopUp(input: {
    amount: number;
    email: string;
    callbackUrl: string;
    userId: string;
    // Which wallet doc to credit (separate walletMode routes EMAIL/AI top-ups
    // to their own docs). Default: the original messaging wallet.
    walletKey?: WalletKey;
  }) {
    const walletKey: WalletKey = input.walletKey ?? WALLET_DOC;
    // ALWAYS the central Sheez account — a top-up buys platform credit, so
    // the money must land where the Hubtel bill is paid from. Never the tenant's
    // own keys (see getWalletPaystackKeys).
    const keys = await smsConfigService.getWalletPaystackKeys();
    if (!keys.secretKey) {
      throw new AppError(
        400,
        'Top-ups are unavailable — the Sheez payment gateway is not configured yet.',
      );
    }
    const config = await smsConfigService.getRaw();
    const minTopUp = config.minTopUpAmount;
    if (input.amount < minTopUp) {
      throw new AppError(400, `Minimum top-up amount is GHS ${minTopUp.toFixed(2)}`);
    }

    const reference = `sms-topup-${Date.now()}-${crypto.randomBytes(4).toString('hex')}`;
    const wallet = await ensureWallet(walletKey);
    const amountCents = toCents(input.amount);

    const walletLabel = walletKey === WALLET_DOC ? 'Wallet' : `${walletKey.toUpperCase()} wallet`;
    const txnRef = txns().doc();
    await txnRef.set({
      type: 'TOP_UP' as WalletTxnType,
      amountCents,
      balanceBeforeCents: wallet.balanceCents,
      balanceAfterCents: wallet.balanceCents,
      description: keys.testMode
        ? `${walletLabel} top-up via Paystack — TEST MODE, no real money (GHS ${input.amount.toFixed(2)})`
        : `${walletLabel} top-up via Paystack (GHS ${input.amount.toFixed(2)})`,
      paystackReference: reference,
      paystackStatus: 'PENDING' as PaystackPaymentStatus,
      walletKey,
      campaignId: null,
      userId: input.userId,
      isTest: keys.testMode,
      createdAt: FieldValue.serverTimestamp(),
    });

    const result = await paystackService.initializeTransaction({
      email: input.email,
      amount: input.amount,
      reference,
      callbackUrl: input.callbackUrl,
      secretKey: keys.secretKey,
      metadata: {
        type: 'sms_wallet_topup',
        userId: input.userId,
        // The webhook route runs BEFORE resolveTenant, so it has no tenant
        // context of its own — without these it cannot find the wallet to credit
        // and the only thing that ever completed a top-up was the customer
        // remembering to come back and tap "Verify payment".
        tenantId: getTenantId(),
        tenantSlug: getTenantSlug(),
        // Informational: verifyTopUp reads the authoritative walletKey off the
        // PENDING txn row, so the webhook needs no change for separate wallets.
        walletKey,
      },
    });

    if (!result.success) {
      await txnRef.update({ paystackStatus: 'FAILED' });
      throw new AppError(400, result.errorMessage || 'Failed to initialize payment');
    }

    return {
      authorizationUrl: result.authorizationUrl,
      reference,
      accessCode: result.accessCode,
      testMode: keys.testMode,
    };
  },

  async verifyTopUp(reference: string, userId: string, ipAddress?: string) {
    // Same account the charge was initialized on — verifying a central charge
    // against a tenant's own secret key would simply 404 at Paystack.
    const keys = await smsConfigService.getWalletPaystackKeys();
    if (!keys.secretKey) {
      throw new AppError(
        400,
        'Top-ups are unavailable — the Sheez payment gateway is not configured yet.',
      );
    }

    const txSnap = await txns().where('paystackReference', '==', reference).limit(1).get();
    if (txSnap.empty) throw new AppError(404, 'Transaction not found');
    const txnDoc = txSnap.docs[0];
    const txnData = txnDoc.data() as WalletTxnDoc;

    if (txnData.paystackStatus === 'SUCCESS') {
      return { message: 'Transaction already verified', balance: await this.getBalance() };
    }

    const result = await paystackService.verifyTransaction(reference, keys.secretKey);
    if (!result.success) {
      await txnDoc.ref.update({ paystackStatus: 'FAILED' });
      throw new AppError(400, result.errorMessage || 'Payment verification failed');
    }

    const amount = result.amount!;
    const amountCents = toCents(amount);
    // Credit the wallet the top-up was INITIALIZED for — recorded on the
    // PENDING row, so the webhook path routes correctly with no change.
    const creditKey: WalletKey = txnData.walletKey ?? WALLET_DOC;
    const ref = walletRef(creditKey);

    // Claim the PENDING -> SUCCESS flip INSIDE the transaction, and let only the
    // winner credit the balance.
    //
    // Two callers now complete a top-up — the Paystack webhook and the client's
    // /verify — and they routinely race, because Paystack fires the webhook while
    // the customer is still being redirected back. The old code read the SUCCESS
    // guard above, outside the transaction, so both callers could see PENDING and
    // both run `FieldValue.increment`: one payment, two credits. (It never bit
    // before only because the webhook branch was broken and never ran.)
    const credited = await ref.firestore.runTransaction(async (t) => {
      // All reads must precede all writes in a Firestore transaction.
      const txnSnap = await t.get(txnDoc.ref);
      if (!txnSnap.exists) return false;
      if ((txnSnap.data() as WalletTxnDoc).paystackStatus === 'SUCCESS') return false;

      const snap = await t.get(ref);
      const cur: WalletDoc = snap.exists
        ? (snap.data() as WalletDoc)
        : ({
            ...DEFAULTS,
            createdAt: Timestamp.now(),
            updatedAt: Timestamp.now(),
          } as WalletDoc);
      const newBalance = cur.balanceCents + amountCents;
      if (snap.exists) {
        t.update(ref, {
          balanceCents: FieldValue.increment(amountCents),
          totalTopUpsCents: FieldValue.increment(amountCents),
          updatedAt: FieldValue.serverTimestamp(),
        });
      } else {
        t.set(ref, {
          ...DEFAULTS,
          balanceCents: amountCents,
          totalTopUpsCents: amountCents,
          createdAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      t.update(txnDoc.ref, {
        amountCents,
        balanceAfterCents: newBalance,
        paystackStatus: 'SUCCESS',
      });
      return true;
    });

    if (!credited) {
      return { message: 'Transaction already verified', balance: await this.getBalance(creditKey) };
    }

    await smsAuditService.log({
      action: 'WALLET_TOPPED_UP',
      entityType: 'SmsWallet',
      entityId: creditKey,
      details: { amount, reference, paystackStatus: 'SUCCESS' },
      userId,
      ipAddress,
    });

    return {
      message: `Successfully topped up GHS ${amount.toFixed(2)}`,
      balance: await this.getBalance(creditKey),
    };
  },

  /**
   * Credit the wallet for an OFFLINE / MANUAL payment (bank transfer, momo, cash)
   * — platform staff only, no Paystack. Records a MANUAL top-up transaction with
   * an optional note and proof-of-payment image URL. The credit and the ledger
   * row are written in one Firestore transaction so the balance and history can
   * never disagree.
   */
  async manualTopUp(
    input: { amount?: number; note?: string; proofUrl?: string; walletKey?: WalletKey },
    userId: string,
    ipAddress?: string,
  ) {
    const amount = input.amount ?? 0;
    if (!Number.isFinite(amount) || amount <= 0) {
      throw new AppError(400, 'Top-up amount must be greater than zero');
    }
    const walletKey: WalletKey = input.walletKey ?? WALLET_DOC;
    const amountCents = toCents(amount);
    const ref = walletRef(walletKey);
    const txnRef = txns().doc();

    const balanceAfterCents = await ref.firestore.runTransaction(async (t) => {
      const snap = await t.get(ref);
      const before = snap.exists ? (snap.data() as WalletDoc).balanceCents : 0;
      const after = before + amountCents;
      if (snap.exists) {
        t.update(ref, {
          balanceCents: FieldValue.increment(amountCents),
          totalTopUpsCents: FieldValue.increment(amountCents),
          updatedAt: FieldValue.serverTimestamp(),
        });
      } else {
        t.set(ref, {
          ...DEFAULTS,
          balanceCents: amountCents,
          totalTopUpsCents: amountCents,
          createdAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      t.set(txnRef, {
        type: 'TOP_UP' as WalletTxnType,
        source: 'MANUAL',
        amountCents,
        balanceBeforeCents: before,
        balanceAfterCents: after,
        description: `Manual top-up by platform staff (GHS ${amount.toFixed(2)})`,
        note: input.note?.trim() || null,
        proofUrl: input.proofUrl?.trim() || null,
        walletKey,
        paystackReference: null,
        paystackStatus: null,
        campaignId: null,
        userId,
        createdAt: FieldValue.serverTimestamp(),
      });
      return after;
    });

    await smsAuditService.log({
      action: 'WALLET_TOPPED_UP',
      entityType: 'SmsWallet',
      entityId: walletKey,
      details: {
        amount,
        source: 'MANUAL',
        note: input.note ?? null,
        hasProof: !!input.proofUrl,
      },
      userId,
      ipAddress,
    });

    return {
      message: `Manually topped up GHS ${amount.toFixed(2)}`,
      balance: await this.getBalance(walletKey),
      balanceAfterCents,
    };
  },

  async debit(input: {
    amount: number;
    description: string;
    campaignId?: string;
    userId: string;
    walletKey?: WalletKey;
    channel?: string;
  }) {
    const walletKey: WalletKey = input.walletKey ?? WALLET_DOC;
    const ref = walletRef(walletKey);
    const amountCents = toCents(input.amount);
    await ref.firestore.runTransaction(async (t) => {
      const snap = await t.get(ref);
      if (!snap.exists) throw new AppError(400, 'Insufficient wallet balance');
      const cur = snap.data() as WalletDoc;
      if (cur.balanceCents < amountCents) {
        throw new AppError(400, 'Insufficient wallet balance');
      }
      t.update(ref, {
        balanceCents: FieldValue.increment(-amountCents),
        totalSpentCents: FieldValue.increment(amountCents),
        updatedAt: FieldValue.serverTimestamp(),
      });
      const txnRef = txns().doc();
      t.set(txnRef, {
        type: 'DEBIT' as WalletTxnType,
        amountCents,
        balanceBeforeCents: cur.balanceCents,
        balanceAfterCents: cur.balanceCents - amountCents,
        description: input.description,
        walletKey,
        channel: input.channel ?? null,
        paystackReference: null,
        paystackStatus: null,
        campaignId: input.campaignId ?? null,
        userId: input.userId,
        createdAt: FieldValue.serverTimestamp(),
      });
    });
    return this.getBalance(walletKey);
  },

  async refund(input: {
    amount: number;
    description: string;
    campaignId?: string;
    userId: string;
    walletKey?: WalletKey;
    channel?: string;
  }) {
    const walletKey: WalletKey = input.walletKey ?? WALLET_DOC;
    const ref = walletRef(walletKey);
    const amountCents = toCents(input.amount);
    await ref.firestore.runTransaction(async (t) => {
      const snap = await t.get(ref);
      if (!snap.exists) throw new AppError(500, 'Wallet not found');
      const cur = snap.data() as WalletDoc;
      t.update(ref, {
        balanceCents: FieldValue.increment(amountCents),
        totalSpentCents: FieldValue.increment(-amountCents),
        updatedAt: FieldValue.serverTimestamp(),
      });
      const txnRef = txns().doc();
      t.set(txnRef, {
        type: 'REFUND' as WalletTxnType,
        amountCents,
        balanceBeforeCents: cur.balanceCents,
        balanceAfterCents: cur.balanceCents + amountCents,
        description: input.description,
        walletKey,
        channel: input.channel ?? null,
        paystackReference: null,
        paystackStatus: null,
        campaignId: input.campaignId ?? null,
        userId: input.userId,
        createdAt: FieldValue.serverTimestamp(),
      });
    });
    return this.getBalance(walletKey);
  },
};
