/**
 * Finance accounting (Phase 1): set-up, chart of accounts, periods, manual
 * journals with four-eyes approval, and the trial balance / general ledger.
 *
 * Gated by the `finance_accounting` platform feature (OFF by default) at the
 * route layer; nothing here runs for a tenant that has not been switched on.
 * Writes to journals and balances go through `ledger-posting.ts` only.
 */

import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { AppError } from '../../middleware/errorHandler.js';
import { auditService } from '../audit.service.js';
import { permissionService } from '../permission.service.js';
import { getTenantRoot } from '../../lib/tenant-context.js';
import { UserRole } from '../../constants/enums.js';
import { getStockMode, productTracksStock } from '../stock-mode.js';
import {
  DEFAULT_CHART,
  DEFAULT_PAYMENT_ACCOUNTS,
  DEFAULT_RECEIPT_ACCOUNTS,
  type AccountType,
  type SystemAccountKey,
} from '../../constants/chart-of-accounts.js';
import {
  addDays,
  daysBetween,
  firstDayOfPeriod,
  isValidDate,
  isValidPeriod,
  normalBalance,
  normalSide,
  periodOf,
  periodsBetween,
  reverseLines,
  validateJournalLines,
  type JournalLineInput,
} from '../../lib/ledger-core.js';
import {
  approvePendingJournal,
  ledgerCol,
  periodStatusOf,
  runPosting,
  todayDate,
  type AccountDoc,
  type Actor,
  type JournalDoc,
  type JournalSource,
  type JournalStatus,
  type PeriodStatus,
} from './ledger-posting.js';

export const ACCOUNTING_FEATURE_KEY = 'finance_accounting';

// ── Settings ─────────────────────────────────────────────────────────────────

export interface AccountingLimits {
  /** Manual journals above this total need a second person (four-eyes). */
  journalApprovalThresholdCents: number;
  /** How far back a manual journal may be dated, in days. */
  backdateDays: number;
  /** Till over/short above this needs approval before it posts. */
  tillToleranceCents: number;
}

export interface AccountingSettings {
  initialized: boolean;
  startDate: string | null;
  initializedAt: Date | null;
  initializedByName: string | null;
  limits: AccountingLimits;
  receiptAccounts: Record<string, string>;
  paymentAccounts: Record<string, string>;
  /** finance category id → account code (overrides the defaults). */
  categoryAccounts: Record<string, string>;
  /** POS product category id → revenue account (unmapped = Food sales). */
  revenueAccounts: Record<string, string>;
  systemAccounts: Record<SystemAccountKey, string>;
  /**
   * VAT-registered (PRD V1): input tax on supplier bills is recoverable (VAT
   * input asset). Off = tax on a bill is part of what the goods cost. Absent
   * means off.
   */
  vatRegistered: boolean;
  /** Where a supplier-bill line with no category is charged (default Food cost). */
  defaultPurchaseAccount: string;
  /**
   * PERIODIC (default, how every store started): purchases are cost when
   * recorded. PERPETUAL: stock is valued in the books at weighted average cost;
   * each sale moves its cost out of Inventory. Switched on once, with an
   * opening stock journal, by `enableStockTracking`.
   */
  inventoryMode: 'PERIODIC' | 'PERPETUAL';
  /** The instant stock tracking began: sales and movements before it are not costed. */
  inventoryStartAt: Date | null;
  /** Where a payout from the central gateway lands (default MTN MoMo wallet). */
  payoutAccount: string;
  sweep: {
    salesCursor: Date | null;
    sessionsCursor: Date | null;
    financeCursor: Date | null;
    billsCursor: Date | null;
    billPaymentsCursor: Date | null;
    stockCursor: Date | null;
    ordersCursor: Date | null;
    payoutCreditsCursor: Date | null;
    payoutsCursor: Date | null;
    lastRunAt: Date | null;
    lastRunSummary: Record<string, unknown> | null;
  };
}

export const DEFAULT_LIMITS: AccountingLimits = {
  journalApprovalThresholdCents: 100_000, // GHS 1,000.00
  backdateDays: 31,
  tillToleranceCents: 500, // GHS 5.00
};

function defaultSystemAccounts(): Record<SystemAccountKey, string> {
  const out = {} as Record<SystemAccountKey, string>;
  for (const a of DEFAULT_CHART) if (a.systemKey) out[a.systemKey] = a.code;
  return out;
}

function tsToDate(v: unknown): Date | null {
  return v instanceof Timestamp ? v.toDate() : null;
}

/** Absent fields resolve to defaults on read — no backfill ever needed. */
export async function getSettings(): Promise<AccountingSettings> {
  const snap = await ledgerCol.settings().get();
  const d = (snap.exists ? snap.data() : {}) as Record<string, any>;
  const limits = { ...DEFAULT_LIMITS, ...(d.limits ?? {}) } as AccountingLimits;
  return {
    initialized: !!d.startDate,
    startDate: d.startDate ?? null,
    initializedAt: tsToDate(d.initializedAt),
    initializedByName: d.initializedByName ?? null,
    limits,
    receiptAccounts: { ...DEFAULT_RECEIPT_ACCOUNTS, ...(d.receiptAccounts ?? {}) },
    paymentAccounts: { ...DEFAULT_PAYMENT_ACCOUNTS, ...(d.paymentAccounts ?? {}) },
    categoryAccounts: { ...(d.categoryAccounts ?? {}) },
    revenueAccounts: { ...(d.revenueAccounts ?? {}) },
    systemAccounts: { ...defaultSystemAccounts(), ...(d.systemAccounts ?? {}) },
    vatRegistered: d.vatRegistered === true,
    defaultPurchaseAccount: typeof d.defaultPurchaseAccount === 'string' ? d.defaultPurchaseAccount : '5000',
    inventoryMode: d.inventoryMode === 'PERPETUAL' ? 'PERPETUAL' : 'PERIODIC',
    inventoryStartAt: tsToDate(d.inventoryStartAt),
    payoutAccount: typeof d.payoutAccount === 'string' ? d.payoutAccount : '1110',
    sweep: {
      salesCursor: tsToDate(d.sweep?.salesCursor),
      sessionsCursor: tsToDate(d.sweep?.sessionsCursor),
      financeCursor: tsToDate(d.sweep?.financeCursor),
      // Cursors added after Phase 1: a store set up before them starts from
      // its start date (posting is idempotent, so that is only a re-scan).
      billsCursor: tsToDate(d.sweep?.billsCursor) ?? (d.startDate ? new Date(`${d.startDate}T00:00:00Z`) : null),
      billPaymentsCursor:
        tsToDate(d.sweep?.billPaymentsCursor) ?? (d.startDate ? new Date(`${d.startDate}T00:00:00Z`) : null),
      stockCursor: tsToDate(d.sweep?.stockCursor) ?? tsToDate(d.inventoryStartAt),
      ordersCursor: tsToDate(d.sweep?.ordersCursor) ?? (d.startDate ? new Date(`${d.startDate}T00:00:00Z`) : null),
      payoutCreditsCursor:
        tsToDate(d.sweep?.payoutCreditsCursor) ?? (d.startDate ? new Date(`${d.startDate}T00:00:00Z`) : null),
      payoutsCursor: tsToDate(d.sweep?.payoutsCursor) ?? (d.startDate ? new Date(`${d.startDate}T00:00:00Z`) : null),
      lastRunAt: tsToDate(d.sweep?.lastRunAt),
      lastRunSummary: d.sweep?.lastRunSummary ?? null,
    },
  };
}

function requireInitialized(s: AccountingSettings) {
  if (!s.initialized) {
    throw new AppError(409, 'Set up your books first (Accounting → Set up).', true, 'ACCOUNTING_NOT_SET_UP');
  }
}

// ── DTOs ─────────────────────────────────────────────────────────────────────

function accountDto(a: AccountDoc) {
  return {
    code: a.code,
    name: a.name,
    type: a.type,
    group: a.group,
    isContra: !!a.isContra,
    normalSide: normalSide(a.type, !!a.isContra),
    systemKey: a.systemKey ?? null,
    isActive: a.isActive !== false,
    hasPostings: !!a.hasPostings,
  };
}

export function journalDto(id: string, j: JournalDoc) {
  return {
    id,
    number: j.number,
    date: j.date,
    period: j.period,
    status: j.status,
    source: j.source,
    sourceType: j.sourceType,
    sourceId: j.sourceId,
    sourceRef: j.sourceRef,
    memo: j.memo,
    reason: j.reason,
    lines: j.lines,
    totalCents: j.totalCents,
    createdById: j.createdById,
    createdByName: j.createdByName,
    createdAt: tsToDate(j.createdAt),
    postedAt: tsToDate(j.postedAt),
    approvedByName: j.approvedByName,
    approvedAt: tsToDate(j.approvedAt),
    selfApproved: !!j.selfApproved,
    rejectedByName: j.rejectedByName,
    rejectedAt: tsToDate(j.rejectedAt),
    rejectionComment: j.rejectionComment,
    reversesJournalId: j.reversesJournalId,
    reversesNumber: j.reversesNumber,
    reversedByJournalId: j.reversedByJournalId,
    reversedByNumber: j.reversedByNumber,
    latePostingFromDate: j.latePostingFromDate,
    attachments: j.attachments ?? [],
    meta: j.meta ?? null,
  };
}

// ── Helpers ──────────────────────────────────────────────────────────────────

async function loadAccounts(): Promise<Map<string, AccountDoc>> {
  const snap = await ledgerCol.accounts().get();
  const m = new Map<string, AccountDoc>();
  snap.docs.forEach((d) => m.set(d.id, d.data() as AccountDoc));
  return m;
}

/**
 * Does anyone OTHER than `excludeUserId` hold `accounting.approve`? When not,
 * the business is effectively one person and self-approval is allowed (but
 * flagged) — the PRD's "provision for small businesses".
 */
export async function anotherApproverExists(excludeUserId: string): Promise<boolean> {
  const snap = await getTenantRoot().collection('users').where('isActive', '==', true).get();
  const roleCache = new Map<string, boolean>();
  for (const d of snap.docs) {
    if (d.id === excludeUserId) continue;
    const role = (d.data() as { role?: UserRole }).role;
    if (!role || role === UserRole.SYSTEM_ADMIN) continue;
    if (!roleCache.has(role)) {
      roleCache.set(role, await permissionService.hasPermission(role, 'accounting.approve'));
    }
    if (roleCache.get(role)) return true;
  }
  return false;
}

// ── Service ──────────────────────────────────────────────────────────────────

export const ledgerService = {
  getSettings,

  /**
   * First-time set-up: seed the chart of accounts (idempotent — only missing
   * codes are written) and fix the posting start date. Sales, till closes and
   * expenses dated on or after the start date post automatically; nothing
   * before it is touched.
   */
  async setup(input: { startDate: string }, actor: Actor) {
    if (!isValidDate(input.startDate)) throw new AppError(400, 'startDate must be YYYY-MM-DD');
    if (input.startDate > todayDate()) throw new AppError(400, 'The start date cannot be in the future.');
    const existing = await getSettings();
    if (existing.initialized) throw new AppError(409, 'Your books are already set up.');

    const accSnap = await ledgerCol.accounts().get();
    const have = new Set(accSnap.docs.map((d) => d.id));
    const batch = getTenantRoot().firestore.batch();
    const now = FieldValue.serverTimestamp();
    let created = 0;
    for (const a of DEFAULT_CHART) {
      if (have.has(a.code)) continue;
      created++;
      batch.set(ledgerCol.accounts().doc(a.code), {
        code: a.code,
        name: a.name,
        type: a.type,
        group: a.group,
        isContra: !!a.isContra,
        systemKey: a.systemKey ?? null,
        isActive: true,
        hasPostings: false,
        createdAt: now,
        updatedAt: now,
      });
    }
    const cursor = Timestamp.fromDate(new Date(`${input.startDate}T00:00:00Z`));
    batch.set(
      ledgerCol.settings(),
      {
        startDate: input.startDate,
        initializedAt: now,
        initializedById: actor.id,
        initializedByName: actor.name,
        limits: DEFAULT_LIMITS,
        sweep: {
          salesCursor: cursor,
          sessionsCursor: cursor,
          financeCursor: cursor,
          billsCursor: cursor,
          billPaymentsCursor: cursor,
        },
        updatedAt: now,
      },
      { merge: true },
    );
    await batch.commit();
    await auditService.log({
      userId: actor.id,
      userName: actor.name,
      action: 'ACCOUNTING_SETUP',
      category: 'ACCOUNTING',
      details: { startDate: input.startDate, accountsCreated: created },
    });
    return { accountsCreated: created, settings: await getSettings() };
  },

  async updateSettings(
    patch: {
      limits?: Partial<AccountingLimits>;
      receiptAccounts?: Record<string, string>;
      paymentAccounts?: Record<string, string>;
      categoryAccounts?: Record<string, string>;
      revenueAccounts?: Record<string, string>;
      startDate?: string;
      vatRegistered?: boolean;
      defaultPurchaseAccount?: string;
    },
    actor: Actor,
  ) {
    const before = await getSettings();
    requireInitialized(before);
    const accounts = await loadAccounts();
    const checkCodes = (m: Record<string, string> | undefined, label: string, types?: AccountType[]) => {
      if (!m) return;
      for (const [k, code] of Object.entries(m)) {
        if (code === '' || code === null) continue;
        const a = accounts.get(code);
        if (!a) throw new AppError(400, `${label} "${k}": account ${code} does not exist.`);
        if (a.isActive === false) throw new AppError(400, `${label} "${k}": account ${code} is inactive.`);
        if (types && !types.includes(a.type)) {
          throw new AppError(400, `${label} "${k}": account ${code} is ${a.type.toLowerCase()}, expected ${types.join(' or ').toLowerCase()}.`);
        }
      }
    };
    checkCodes(patch.receiptAccounts, 'Receipt account', ['ASSET', 'LIABILITY']);
    checkCodes(patch.paymentAccounts, 'Payment account', ['ASSET', 'LIABILITY']);
    checkCodes(patch.categoryAccounts, 'Category account');
    checkCodes(patch.revenueAccounts, 'Revenue account', ['REVENUE']);

    const update: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (patch.limits) {
      const l = { ...before.limits, ...patch.limits };
      for (const [k, v] of Object.entries(l)) {
        if (!Number.isInteger(v) || (v as number) < 0) throw new AppError(400, `Limit ${k} must be a whole, non-negative number.`);
      }
      if (l.backdateDays > 366) throw new AppError(400, 'Back-dating window cannot exceed 366 days.');
      update.limits = l;
    }
    const clean = (m: Record<string, string>) =>
      Object.fromEntries(Object.entries(m).filter(([, v]) => typeof v === 'string' && v.length > 0));
    if (patch.receiptAccounts) update.receiptAccounts = clean({ ...before.receiptAccounts, ...patch.receiptAccounts });
    if (patch.paymentAccounts) update.paymentAccounts = clean({ ...before.paymentAccounts, ...patch.paymentAccounts });
    // Category maps are replaced whole: removing a key is how a mapping is reset.
    if (patch.categoryAccounts) update.categoryAccounts = clean(patch.categoryAccounts);
    if (patch.revenueAccounts) update.revenueAccounts = clean(patch.revenueAccounts);
    if (patch.defaultPurchaseAccount !== undefined) {
      checkCodes({ default: patch.defaultPurchaseAccount }, 'Default purchase account', ['EXPENSE', 'ASSET']);
      update.defaultPurchaseAccount = patch.defaultPurchaseAccount;
    }
    if (patch.vatRegistered !== undefined && patch.vatRegistered !== before.vatRegistered) {
      // V1: switching VAT on/off is a Finance Manager decision and is audited
      // (the audit row below carries the patch). It applies to bills posted
      // from now on; nothing already posted is rewritten (V9).
      update.vatRegistered = patch.vatRegistered;
    }
    if (patch.startDate !== undefined && patch.startDate !== before.startDate) {
      if (!isValidDate(patch.startDate)) throw new AppError(400, 'startDate must be YYYY-MM-DD');
      if (patch.startDate > todayDate()) throw new AppError(400, 'The start date cannot be in the future.');
      if (patch.startDate > before.startDate!) {
        // Moving it later would orphan journals already posted for the skipped
        // days. Earlier is safe: posting is idempotent, the sweep just backfills.
        const auto = await ledgerCol
          .journals()
          .where('source', 'in', ['SALE', 'TILL_CLOSE', 'EXPENSE', 'INCOME', 'BILL', 'BILL_PAYMENT'])
          .limit(1)
          .get();
        if (!auto.empty) {
          throw new AppError(409, 'Automatic postings already exist, so the start date can only move earlier.');
        }
      }
      update.startDate = patch.startDate;
      const cursor = Timestamp.fromDate(new Date(`${patch.startDate}T00:00:00Z`));
      update['sweep'] = {
        salesCursor: cursor,
        sessionsCursor: cursor,
        financeCursor: cursor,
        billsCursor: cursor,
        billPaymentsCursor: cursor,
      };
    }
    await ledgerCol.settings().set(update, { merge: true });
    await auditService.log({
      userId: actor.id,
      userName: actor.name,
      action: 'ACCOUNTING_SETTINGS_UPDATE',
      category: 'ACCOUNTING',
      details: {
        before: { limits: before.limits, startDate: before.startDate, vatRegistered: before.vatRegistered },
        patch,
      },
    });
    return getSettings();
  },

  // ── Chart of accounts ──

  async listAccounts() {
    const accounts = await loadAccounts();
    return Array.from(accounts.values())
      .map(accountDto)
      .sort((a, b) => a.code.localeCompare(b.code));
  },

  async createAccount(
    input: { code: string; name: string; type: AccountType; group: string; isContra?: boolean },
    actor: Actor,
  ) {
    requireInitialized(await getSettings());
    if (!/^\d{3,6}$/.test(input.code)) throw new AppError(400, 'Account code must be 3 to 6 digits.');
    const name = input.name?.trim();
    if (!name) throw new AppError(400, 'Account name is required.');
    const ref = ledgerCol.accounts().doc(input.code);
    await getTenantRoot().firestore.runTransaction(async (t) => {
      const snap = await t.get(ref);
      if (snap.exists) throw new AppError(409, `Account code ${input.code} is already used.`);
      const now = FieldValue.serverTimestamp();
      t.set(ref, {
        code: input.code,
        name,
        type: input.type,
        group: input.group?.trim() || 'Other',
        isContra: !!input.isContra,
        systemKey: null,
        isActive: true,
        hasPostings: false,
        createdAt: now,
        updatedAt: now,
      });
    });
    await auditService.log({
      userId: actor.id,
      userName: actor.name,
      action: 'ACCOUNT_CREATE',
      category: 'ACCOUNTING',
      entityType: 'ledger_account',
      entityId: input.code,
      details: { ...input },
    });
    return accountDto((await ref.get()).data() as AccountDoc);
  },

  async updateAccount(
    code: string,
    patch: { name?: string; group?: string; isActive?: boolean; type?: AccountType; isContra?: boolean },
    actor: Actor,
  ) {
    const settings = await getSettings();
    requireInitialized(settings);
    const ref = ledgerCol.accounts().doc(code);
    const snap = await ref.get();
    if (!snap.exists) throw new AppError(404, 'Account not found');
    const cur = snap.data() as AccountDoc;
    const update: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (patch.name !== undefined) {
      if (!patch.name.trim()) throw new AppError(400, 'Account name is required.');
      update.name = patch.name.trim();
    }
    if (patch.group !== undefined) update.group = patch.group.trim() || 'Other';
    if ((patch.type !== undefined && patch.type !== cur.type) || (patch.isContra !== undefined && patch.isContra !== !!cur.isContra)) {
      if (cur.hasPostings) {
        throw new AppError(409, 'This account has postings, so its type cannot change. Create a new account instead.');
      }
      if (patch.type !== undefined) update.type = patch.type;
      if (patch.isContra !== undefined) update.isContra = patch.isContra;
    }
    if (patch.isActive === false && cur.isActive !== false) {
      const inUse = accountInUse(code, cur, settings);
      if (inUse) throw new AppError(409, `Account ${code} cannot be deactivated: ${inUse}.`);
    }
    if (patch.isActive !== undefined) update.isActive = patch.isActive;
    await ref.update(update);
    await auditService.log({
      userId: actor.id,
      userName: actor.name,
      action: 'ACCOUNT_UPDATE',
      category: 'ACCOUNTING',
      entityType: 'ledger_account',
      entityId: code,
      details: { before: accountDto(cur), patch },
    });
    return accountDto((await ref.get()).data() as AccountDoc);
  },

  /** Only an account that has never been posted to can be deleted (F2). */
  async deleteAccount(code: string, actor: Actor) {
    const settings = await getSettings();
    requireInitialized(settings);
    const ref = ledgerCol.accounts().doc(code);
    const snap = await ref.get();
    if (!snap.exists) throw new AppError(404, 'Account not found');
    const cur = snap.data() as AccountDoc;
    if (cur.hasPostings) {
      throw new AppError(409, 'This account has postings and cannot be deleted. Deactivate it instead.');
    }
    const pending = await ledgerCol.journals().where('accountCodes', 'array-contains', code).limit(1).get();
    if (!pending.empty) throw new AppError(409, 'A journal uses this account, so it cannot be deleted. Deactivate it instead.');
    const inUse = accountInUse(code, cur, settings);
    if (inUse) throw new AppError(409, `Account ${code} cannot be deleted: ${inUse}.`);
    await ref.delete();
    await auditService.log({
      userId: actor.id,
      userName: actor.name,
      action: 'ACCOUNT_DELETE',
      category: 'ACCOUNTING',
      entityType: 'ledger_account',
      entityId: code,
      details: accountDto(cur),
    });
    return { deleted: true };
  },

  // ── Periods ──

  async listPeriods() {
    const settings = await getSettings();
    requireInitialized(settings);
    const snap = await ledgerCol.periods().get();
    const stored = new Map(snap.docs.map((d) => [d.id, d.data() as Record<string, any>]));
    const from = periodOf(settings.startDate!);
    const to = periodOf(todayDate());
    const keys = new Set<string>([...periodsBetween(from, to), ...stored.keys()]);
    const pending = await ledgerCol.journals().where('status', '==', 'PENDING_APPROVAL').get();
    const pendingBy = new Map<string, number>();
    pending.docs.forEach((d) => {
      const p = (d.data() as JournalDoc).period;
      pendingBy.set(p, (pendingBy.get(p) ?? 0) + 1);
    });
    return Array.from(keys)
      .sort()
      .reverse()
      .map((p) => {
        const d = stored.get(p) ?? {};
        return {
          period: p,
          status: (d.status as PeriodStatus) ?? 'OPEN',
          closedAt: tsToDate(d.closedAt),
          closedByName: d.closedByName ?? null,
          lockedAt: tsToDate(d.lockedAt),
          lockedByName: d.lockedByName ?? null,
          reopenedAt: tsToDate(d.reopenedAt),
          reopenedByName: d.reopenedByName ?? null,
          reopenReason: d.reopenReason ?? null,
          pendingApprovals: pendingBy.get(p) ?? 0,
        };
      });
  },

  /**
   * OPEN → CLOSED → LOCKED, and back to OPEN only by reopening with a reason.
   * Closing is refused while anything for the period is still waiting (pending
   * approvals, or automatic postings that failed) — the PRD's
   * "billed-versus-posted" check: you cannot close a month the ledger has not
   * caught up with.
   */
  async setPeriodStatus(period: string, action: 'close' | 'lock' | 'reopen', actor: Actor, reason?: string) {
    if (!isValidPeriod(period)) throw new AppError(400, 'Period must be YYYY-MM');
    const settings = await getSettings();
    requireInitialized(settings);
    const today = todayDate();
    if (action !== 'reopen' && period >= periodOf(today)) {
      throw new AppError(409, 'Only a month that has ended can be closed or locked.');
    }
    const ref = ledgerCol.periods().doc(period);
    if (action === 'close') {
      const [pending, exceptions] = await Promise.all([
        ledgerCol.journals().where('status', '==', 'PENDING_APPROVAL').where('period', '==', period).limit(1).get(),
        ledgerCol.exceptions().limit(1).get(),
      ]);
      if (!pending.empty) throw new AppError(409, `Approve or reject the journals waiting in ${period} before closing it.`);
      if (!exceptions.empty) {
        throw new AppError(409, 'Some sales or expenses could not post to the ledger. Fix them (Accounting → Overview) before closing a period.');
      }
    }
    if (action === 'reopen' && !(reason && reason.trim().length >= 3)) {
      throw new AppError(400, 'Say why the period is being reopened.');
    }
    let before: PeriodStatus = 'OPEN';
    await getTenantRoot().firestore.runTransaction(async (t) => {
      const snap = await t.get(ref);
      before = periodStatusOf(snap);
      const now = FieldValue.serverTimestamp();
      if (action === 'close') {
        if (before !== 'OPEN') throw new AppError(409, `Period ${period} is already ${before.toLowerCase()}.`);
        t.set(ref, { period, status: 'CLOSED', closedAt: now, closedById: actor.id, closedByName: actor.name }, { merge: true });
      } else if (action === 'lock') {
        if (before !== 'CLOSED') throw new AppError(409, 'Close the period before locking it.');
        t.set(ref, { period, status: 'LOCKED', lockedAt: now, lockedById: actor.id, lockedByName: actor.name }, { merge: true });
      } else {
        if (before === 'OPEN') throw new AppError(409, `Period ${period} is already open.`);
        t.set(
          ref,
          {
            period,
            status: 'OPEN',
            reopenedAt: now,
            reopenedById: actor.id,
            reopenedByName: actor.name,
            reopenReason: reason!.trim(),
            history: FieldValue.arrayUnion({ from: before, at: Timestamp.now(), byName: actor.name, reason: reason!.trim() }),
          },
          { merge: true },
        );
      }
    });
    await auditService.log({
      userId: actor.id,
      userName: actor.name,
      action: `PERIOD_${action.toUpperCase()}`,
      category: 'ACCOUNTING',
      entityType: 'ledger_period',
      entityId: period,
      details: { before, reason: reason ?? null },
    });
    return (await this.listPeriods()).find((p) => p.period === period);
  },

  // ── Journals ──

  async listJournals(params: {
    from?: string;
    to?: string;
    source?: string;
    status?: string;
    q?: string;
    page?: number;
    limit?: number;
  }) {
    const today = todayDate();
    const to = isValidDate(params.to) ? params.to : today;
    const from = isValidDate(params.from) ? params.from : firstDayOfPeriod(periodOf(to));
    if (from > to) throw new AppError(400, '"from" must be on or before "to".');
    if (daysBetween(from, to) > 366) throw new AppError(400, 'Choose a range of a year or less.');
    const CAP = 5000;
    const snap = await ledgerCol.journals()
      .where('date', '>=', from)
      .where('date', '<=', to)
      .orderBy('date', 'desc')
      .limit(CAP)
      .get();
    let rows = snap.docs.map((d) => ({ id: d.id, j: d.data() as JournalDoc }));
    if (params.source) rows = rows.filter((r) => r.j.source === params.source);
    if (params.status) rows = rows.filter((r) => r.j.status === params.status);
    if (params.q) {
      const q = params.q.toLowerCase();
      rows = rows.filter(
        (r) =>
          r.j.number.toLowerCase().includes(q) ||
          r.j.memo.toLowerCase().includes(q) ||
          (r.j.sourceRef ?? '').toLowerCase().includes(q) ||
          r.j.accountCodes.includes(params.q!),
      );
    }
    rows.sort((a, b) => (a.j.date === b.j.date ? b.j.number.localeCompare(a.j.number) : b.j.date.localeCompare(a.j.date)));
    const limit = Math.min(200, Math.max(1, params.limit ?? 50));
    const page = Math.max(1, params.page ?? 1);
    const total = rows.length;
    return {
      data: rows.slice((page - 1) * limit, page * limit).map((r) => journalDto(r.id, r.j)),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
      range: { from, to },
      truncated: snap.size >= CAP,
    };
  },

  async getJournal(id: string) {
    const snap = await ledgerCol.journals().doc(id).get();
    if (!snap.exists) throw new AppError(404, 'Journal not found');
    return journalDto(snap.id, snap.data() as JournalDoc);
  },

  /**
   * A manual journal (F4): reason required, optional attachments, and four-eyes
   * approval above the threshold — such a journal is saved PENDING and moves no
   * balance until a different person approves it.
   */
  async createManualJournal(
    input: {
      date: string;
      memo: string;
      reason: string;
      lines: JournalLineInput[];
      attachments?: Array<{ url: string; name: string }>;
    },
    actor: Actor,
    caps: { canManage: boolean },
  ) {
    const settings = await getSettings();
    requireInitialized(settings);
    if (!input.reason || input.reason.trim().length < 3) throw new AppError(400, 'Give a reason for this journal.');
    if (!input.memo || !input.memo.trim()) throw new AppError(400, 'Add a short description.');
    if (!isValidDate(input.date)) throw new AppError(400, 'Date must be YYYY-MM-DD');
    const today = todayDate();
    if (input.date > today) throw new AppError(400, 'A journal cannot be dated in the future.');
    const earliest = addDays(today, -settings.limits.backdateDays);
    if (input.date < earliest && !caps.canManage) {
      throw new AppError(
        403,
        `Journals can be back-dated ${settings.limits.backdateDays} days at most (to ${earliest}). Ask a Finance Manager for older adjustments.`,
      );
    }
    const v = validateJournalLines(input.lines);
    if (!v.ok) throw new AppError(400, v.error);
    const needsApproval = v.totalCents > settings.limits.journalApprovalThresholdCents;
    try {
      const [res] = await runPosting(async (_t, batch) => {
        batch.add({
          date: input.date,
          memo: input.memo.trim(),
          reason: input.reason.trim(),
          source: 'MANUAL',
          lines: input.lines.map((l) => ({
            accountCode: String(l.accountCode),
            debitCents: l.debitCents ?? 0,
            creditCents: l.creditCents ?? 0,
            branchId: l.branchId ?? null,
            note: l.note ?? null,
          })),
          status: needsApproval ? 'PENDING_APPROVAL' : 'POSTED',
          createdBy: actor,
          auto: false,
          allowClosedPeriod: caps.canManage,
          attachments: (input.attachments ?? []).slice(0, 8),
        });
        return batch;
      });
      await auditService.log({
        userId: actor.id,
        userName: actor.name,
        action: needsApproval ? 'JOURNAL_SUBMIT' : 'JOURNAL_POST',
        category: 'ACCOUNTING',
        entityType: 'ledger_journal',
        entityId: res.id,
        details: { number: res.number, date: input.date, totalCents: v.totalCents, reason: input.reason },
      });
      return this.getJournal(res.id);
    } catch (err) {
      await logRefusal(err, actor, { date: input.date, totalCents: v.totalCents });
      throw err;
    }
  },

  /**
   * Correct a posted MANUAL journal with its mirror image. Automatic journals
   * are corrected at their source (void the sale, edit the expense) — reversing
   * them here would let the source post its own correction on top.
   */
  async reverseJournal(id: string, input: { date?: string; reason: string }, actor: Actor, caps: { canManage: boolean }) {
    const settings = await getSettings();
    requireInitialized(settings);
    if (!input.reason || input.reason.trim().length < 3) throw new AppError(400, 'Give a reason for the reversal.');
    const snap = await ledgerCol.journals().doc(id).get();
    if (!snap.exists) throw new AppError(404, 'Journal not found');
    const orig = snap.data() as JournalDoc;
    if (orig.source !== 'MANUAL') {
      throw new AppError(409, 'Automatic journals are corrected where they came from: void the sale or edit the expense.');
    }
    if (orig.status !== 'POSTED') throw new AppError(409, 'Only a posted journal can be reversed.');
    if (orig.reversedByJournalId) throw new AppError(409, `Already reversed by ${orig.reversedByNumber}.`);
    const pendingRev = await ledgerCol.journals()
      .where('reversesJournalId', '==', id)
      .where('status', '==', 'PENDING_APPROVAL')
      .limit(1)
      .get();
    if (!pendingRev.empty) throw new AppError(409, 'A reversal of this journal is already waiting for approval.');
    const date = input.date ?? todayDate();
    if (!isValidDate(date) || date > todayDate()) throw new AppError(400, 'Choose a valid date, not in the future.');
    if (date < orig.date) throw new AppError(400, 'A reversal cannot be dated before the journal it reverses.');
    const needsApproval = orig.totalCents > settings.limits.journalApprovalThresholdCents;
    try {
      const [res] = await runPosting(async (t, batch) => {
        const fresh = await t.get(ledgerCol.journals().doc(id));
        if ((fresh.data() as JournalDoc).reversedByJournalId) throw new AppError(409, 'Already reversed.');
        const revId = batch.add({
          date,
          memo: `Reversal of ${orig.number}: ${orig.memo}`,
          reason: input.reason.trim(),
          source: 'MANUAL',
          lines: reverseLines(orig.lines),
          status: needsApproval ? 'PENDING_APPROVAL' : 'POSTED',
          createdBy: actor,
          auto: false,
          allowClosedPeriod: caps.canManage,
          reverses: { id, number: orig.number },
        });
        if (!needsApproval) batch.linkReversal(id, revId);
        return batch;
      });
      await auditService.log({
        userId: actor.id,
        userName: actor.name,
        action: needsApproval ? 'JOURNAL_REVERSAL_SUBMIT' : 'JOURNAL_REVERSE',
        category: 'ACCOUNTING',
        entityType: 'ledger_journal',
        entityId: id,
        details: { reversal: res.number, reason: input.reason },
      });
      return this.getJournal(res.id);
    } catch (err) {
      await logRefusal(err, actor, { reversing: orig.number, date });
      throw err;
    }
  },

  async listApprovals() {
    const snap = await ledgerCol.journals().where('status', '==', 'PENDING_APPROVAL').get();
    return snap.docs
      .map((d) => journalDto(d.id, d.data() as JournalDoc))
      .sort((a, b) => (a.createdAt?.getTime() ?? 0) - (b.createdAt?.getTime() ?? 0));
  },

  /**
   * Four-eyes approval. The person who raised a journal cannot approve it —
   * unless nobody else in the business holds `accounting.approve`, in which
   * case it is allowed and flagged `selfApproved` for the audit report.
   */
  async approveJournal(id: string, actor: Actor, caps: { canManage: boolean }) {
    const snap = await ledgerCol.journals().doc(id).get();
    if (!snap.exists) throw new AppError(404, 'Journal not found');
    const j = snap.data() as JournalDoc;
    let selfApproved = false;
    if (j.createdById === actor.id) {
      if (await anotherApproverExists(actor.id)) {
        await auditService.log({
          userId: actor.id,
          userName: actor.name,
          action: 'JOURNAL_SELF_APPROVAL_BLOCKED',
          category: 'ACCOUNTING',
          entityType: 'ledger_journal',
          entityId: id,
          details: { number: j.number },
        });
        throw new AppError(403, 'You raised this journal, so someone else must approve it.', true, 'SELF_APPROVAL_BLOCKED');
      }
      selfApproved = true;
    }
    try {
      await approvePendingJournal(id, actor, { selfApproved, allowClosedPeriod: caps.canManage });
    } catch (err) {
      await logRefusal(err, actor, { approving: j.number });
      throw err;
    }
    await auditService.log({
      userId: actor.id,
      userName: actor.name,
      action: selfApproved ? 'JOURNAL_APPROVE_SELF' : 'JOURNAL_APPROVE',
      category: 'ACCOUNTING',
      entityType: 'ledger_journal',
      entityId: id,
      details: { number: j.number, totalCents: j.totalCents, raisedBy: j.createdByName, selfApproved },
    });
    return this.getJournal(id);
  },

  async rejectJournal(id: string, comment: string, actor: Actor) {
    if (!comment || comment.trim().length < 3) throw new AppError(400, 'Say why it is being rejected.');
    const ref = ledgerCol.journals().doc(id);
    await getTenantRoot().firestore.runTransaction(async (t) => {
      const snap = await t.get(ref);
      if (!snap.exists) throw new AppError(404, 'Journal not found');
      const j = snap.data() as JournalDoc;
      if (j.status !== 'PENDING_APPROVAL') throw new AppError(409, 'Only a journal waiting for approval can be rejected.');
      t.update(ref, {
        status: 'REJECTED',
        rejectedById: actor.id,
        rejectedByName: actor.name,
        rejectedAt: FieldValue.serverTimestamp(),
        rejectionComment: comment.trim(),
      });
      // A rejected till difference still has to land somewhere: the cash really
      // is short. Mark the source so the auto-poster does not raise it again —
      // the Finance Manager posts whatever adjustment they agree by hand.
      if (j.source === 'TILL_CLOSE' && j.sourceId) {
        t.set(
          ledgerCol.sources().doc(`session_${j.sourceId}`),
          { rejectedJournalId: id, updatedAt: FieldValue.serverTimestamp() },
          { merge: true },
        );
      }
    });
    const j = (await ref.get()).data() as JournalDoc;
    await auditService.log({
      userId: actor.id,
      userName: actor.name,
      action: 'JOURNAL_REJECT',
      category: 'ACCOUNTING',
      entityType: 'ledger_journal',
      entityId: id,
      details: { number: j.number, comment: comment.trim() },
    });
    return journalDto(id, j);
  },

  // ── Reports ──

  /**
   * Trial balance from the per-period balance rows (L6 — never from POS
   * tables). Opening = everything before `from`; movement = from..to; closing =
   * opening + movement, shown on its normal side. Balanced only when total
   * debits equal total credits to the pesewa.
   */
  async trialBalance(params: { from?: string; to?: string }) {
    const settings = await getSettings();
    requireInitialized(settings);
    const to = isValidPeriod(params.to) ? params.to : periodOf(todayDate());
    const from = isValidPeriod(params.from) ? params.from : to;
    if (from > to) throw new AppError(400, '"from" must be on or before "to".');
    const [accounts, balSnap, pendingSnap] = await Promise.all([
      loadAccounts(),
      ledgerCol.balances().where('period', '<=', to).get(),
      ledgerCol.journals().where('status', '==', 'PENDING_APPROVAL').count().get(),
    ]);
    const agg = new Map<string, { oD: number; oC: number; mD: number; mC: number }>();
    for (const d of balSnap.docs) {
      const b = d.data() as { period: string; accountCode: string; debitCents: number; creditCents: number };
      const cur = agg.get(b.accountCode) ?? { oD: 0, oC: 0, mD: 0, mC: 0 };
      if (b.period < from) {
        cur.oD += b.debitCents ?? 0;
        cur.oC += b.creditCents ?? 0;
      } else {
        cur.mD += b.debitCents ?? 0;
        cur.mC += b.creditCents ?? 0;
      }
      agg.set(b.accountCode, cur);
    }
    const rows = [];
    const totals = { openingDebit: 0, openingCredit: 0, debit: 0, credit: 0, closingDebit: 0, closingCredit: 0 };
    for (const [code, v] of agg) {
      const acc = accounts.get(code);
      const openNet = v.oD - v.oC;
      const closeNet = openNet + v.mD - v.mC;
      if (openNet === 0 && v.mD === 0 && v.mC === 0) continue;
      const row = {
        code,
        name: acc?.name ?? `(missing account ${code})`,
        type: acc?.type ?? 'ASSET',
        group: acc?.group ?? '',
        openingDebitCents: openNet > 0 ? openNet : 0,
        openingCreditCents: openNet < 0 ? -openNet : 0,
        debitCents: v.mD,
        creditCents: v.mC,
        closingDebitCents: closeNet > 0 ? closeNet : 0,
        closingCreditCents: closeNet < 0 ? -closeNet : 0,
        balanceCents: acc ? normalBalance(acc.type, !!acc.isContra, v.oD + v.mD, v.oC + v.mC) : closeNet,
      };
      totals.openingDebit += row.openingDebitCents;
      totals.openingCredit += row.openingCreditCents;
      totals.debit += row.debitCents;
      totals.credit += row.creditCents;
      totals.closingDebit += row.closingDebitCents;
      totals.closingCredit += row.closingCreditCents;
      rows.push(row);
    }
    rows.sort((a, b) => a.code.localeCompare(b.code));
    const differenceCents = totals.closingDebit - totals.closingCredit;
    return {
      from,
      to,
      rows,
      totals: {
        openingDebitCents: totals.openingDebit,
        openingCreditCents: totals.openingCredit,
        debitCents: totals.debit,
        creditCents: totals.credit,
        closingDebitCents: totals.closingDebit,
        closingCreditCents: totals.closingCredit,
      },
      balanced: differenceCents === 0 && totals.debit === totals.credit,
      differenceCents,
      pendingApprovals: pendingSnap.data().count,
    };
  },

  /** One account's activity with a running balance (date range ≤ 92 days). */
  async generalLedger(params: { account: string; from?: string; to?: string }) {
    const settings = await getSettings();
    requireInitialized(settings);
    const accSnap = await ledgerCol.accounts().doc(params.account).get();
    if (!accSnap.exists) throw new AppError(404, 'Account not found');
    const acc = accSnap.data() as AccountDoc;
    const to = isValidDate(params.to) ? params.to : todayDate();
    const from = isValidDate(params.from) ? params.from : firstDayOfPeriod(periodOf(to));
    if (from > to) throw new AppError(400, '"from" must be on or before "to".');
    if (daysBetween(from, to) > 92) throw new AppError(400, 'Choose a range of three months or less.');

    const monthStart = firstDayOfPeriod(periodOf(from));
    const [balSnap, jSnap] = await Promise.all([
      ledgerCol.balances().where('accountCode', '==', params.account).get(),
      ledgerCol.journals().where('date', '>=', monthStart).where('date', '<=', to).orderBy('date', 'asc').get(),
    ]);
    let openD = 0;
    let openC = 0;
    balSnap.docs.forEach((d) => {
      const b = d.data() as { period: string; debitCents: number; creditCents: number };
      if (b.period < periodOf(from)) {
        openD += b.debitCents ?? 0;
        openC += b.creditCents ?? 0;
      }
    });
    const entries: Array<{
      journalId: string;
      number: string;
      date: string;
      memo: string;
      source: JournalSource;
      sourceRef: string | null;
      debitCents: number;
      creditCents: number;
      balanceCents: number;
      createdByName: string;
    }> = [];
    const posted = jSnap.docs
      .map((d) => ({ id: d.id, j: d.data() as JournalDoc }))
      .filter((r) => r.j.status === 'POSTED' && r.j.accountCodes.includes(params.account))
      .sort((a, b) => (a.j.date === b.j.date ? a.j.number.localeCompare(b.j.number) : a.j.date.localeCompare(b.j.date)));
    for (const r of posted) {
      let d = 0;
      let c = 0;
      for (const l of r.j.lines) {
        if (l.accountCode !== params.account) continue;
        d += l.debitCents;
        c += l.creditCents;
      }
      if (r.j.date < from) {
        openD += d;
        openC += c;
        continue;
      }
      entries.push({
        journalId: r.id,
        number: r.j.number,
        date: r.j.date,
        memo: r.j.memo,
        source: r.j.source,
        sourceRef: r.j.sourceRef,
        debitCents: d,
        creditCents: c,
        balanceCents: 0,
        createdByName: r.j.createdByName,
      });
    }
    const opening = normalBalance(acc.type, !!acc.isContra, openD, openC);
    let running = opening;
    let totalD = 0;
    let totalC = 0;
    const debitNormal = normalSide(acc.type, !!acc.isContra) === 'DEBIT';
    for (const e of entries) {
      running += debitNormal ? e.debitCents - e.creditCents : e.creditCents - e.debitCents;
      e.balanceCents = running;
      totalD += e.debitCents;
      totalC += e.creditCents;
    }
    return {
      account: accountDto(acc),
      from,
      to,
      openingBalanceCents: opening,
      closingBalanceCents: running,
      totalDebitCents: totalD,
      totalCreditCents: totalC,
      entries,
    };
  },

  trialBalanceCsv(tb: Awaited<ReturnType<typeof ledgerService.trialBalance>>): string {
    const money = (c: number) => (c / 100).toFixed(2);
    const esc = (s: string) => (/[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s);
    const lines = [
      `Trial balance ${tb.from} to ${tb.to} (GHS)`,
      'Code,Account,Opening debit,Opening credit,Debit,Credit,Closing debit,Closing credit',
      ...tb.rows.map((r) =>
        [
          r.code,
          esc(r.name),
          money(r.openingDebitCents),
          money(r.openingCreditCents),
          money(r.debitCents),
          money(r.creditCents),
          money(r.closingDebitCents),
          money(r.closingCreditCents),
        ].join(','),
      ),
      [
        '',
        'Total',
        money(tb.totals.openingDebitCents),
        money(tb.totals.openingCreditCents),
        money(tb.totals.debitCents),
        money(tb.totals.creditCents),
        money(tb.totals.closingDebitCents),
        money(tb.totals.closingCreditCents),
      ].join(','),
    ];
    // UTF-8 BOM so Excel opens it with the right encoding (PRD 6.5).
    return '﻿' + lines.join('\r\n') + '\r\n';
  },

  /**
   * Switch the books to perpetual inventory (PRD F13). Values every tracked
   * product's stock on hand at its catalog cost and posts it as an opening
   * stock journal (Dr Inventory, Cr Opening balance equity), seeding
   * `ledger_stock` per product. From `inventoryStartAt` on, sales move their
   * cost out of stock and stock movements post. One-way on purpose: switching
   * back would strand the Inventory balance.
   */
  async enableStockTracking(actor: Actor) {
    const settings = await getSettings();
    requireInitialized(settings);
    if (settings.inventoryMode === 'PERPETUAL') throw new AppError(409, 'Stock is already tracked in the books.');
    const root = getTenantRoot();
    const [productsSnap, storeSnap, mode] = await Promise.all([
      root.collection('products').get(),
      root.collection('settings').doc('store').get(),
      getStockMode(),
    ]);
    const globalEnabled = (storeSnap.data() as { stockTrackingEnabled?: boolean } | undefined)?.stockTrackingEnabled !== false;
    const qtyByProduct = new Map<string, number>();
    if (mode === 'PER_BRANCH') {
      const branchStock = await root.collection('product_stock').get();
      branchStock.docs.forEach((d) => {
        const b = d.data() as { productId?: string; quantity?: number };
        if (b.productId) qtyByProduct.set(b.productId, (qtyByProduct.get(b.productId) ?? 0) + (b.quantity ?? 0));
      });
    }
    const startAt = new Date();
    const date = todayDate(startAt);
    const items: Array<{ id: string; qty: number; valueCents: number; name: string }> = [];
    for (const d of productsSnap.docs) {
      const p = d.data() as { name?: string; quantity?: number; costPriceCents?: number; trackStock?: boolean; isActive?: boolean };
      if (!productTracksStock(globalEnabled, p)) continue;
      const qty = mode === 'PER_BRANCH' ? qtyByProduct.get(d.id) ?? 0 : p.quantity ?? 0;
      const unit = Math.max(0, p.costPriceCents ?? 0);
      items.push({ id: d.id, qty, valueCents: qty > 0 ? Math.round(qty * unit) : 0, name: p.name ?? d.id });
    }
    // Chunks keep each transaction well under Firestore's 500-write limit.
    const CHUNK = 150;
    let totalCents = 0;
    let journals = 0;
    for (let i = 0; i < items.length || i === 0; i += CHUNK) {
      const chunk = items.slice(i, i + CHUNK);
      const chunkValue = chunk.reduce((sum, it) => sum + it.valueCents, 0);
      await runPosting(async (_t, batch) => {
        if (chunkValue > 0) {
          batch.add({
            date,
            memo: `Opening stock: ${chunk.length} item${chunk.length === 1 ? '' : 's'} valued at catalog cost`,
            reason: 'Stock tracking switched on',
            source: 'OPENING_STOCK',
            lines: [
              { accountCode: '1300', debitCents: chunkValue, creditCents: 0 },
              { accountCode: settings.systemAccounts.OPENING_BALANCE, debitCents: 0, creditCents: chunkValue },
            ],
            status: 'POSTED',
            createdBy: actor,
            auto: true,
            meta: { products: chunk.length },
          });
        }
        for (const it of chunk) {
          batch.write(ledgerCol.stock().doc(it.id), { productId: it.id, productName: it.name, qty: it.qty, valueCents: it.valueCents });
        }
        return batch;
      });
      totalCents += chunkValue;
      if (chunkValue > 0) journals++;
      if (items.length === 0) break;
    }
    const startTs = Timestamp.fromDate(startAt);
    await ledgerCol.settings().set(
      { inventoryMode: 'PERPETUAL', inventoryStartAt: startTs, sweep: { stockCursor: startTs }, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
    await auditService.log({
      userId: actor.id,
      userName: actor.name,
      action: 'ACCOUNTING_STOCK_TRACKING_ON',
      category: 'ACCOUNTING',
      details: { products: items.length, openingValueCents: totalCents, journals },
    });
    return { products: items.length, openingValueCents: totalCents, journals };
  },

  /**
   * Stock as the books see it, per product, next to the till's own count —
   * so a drift between the two (a sale of an untracked item, a count nobody
   * entered) is visible rather than buried in the Inventory balance.
   */
  async stockReport() {
    const settings = await getSettings();
    requireInitialized(settings);
    const root = getTenantRoot();
    const [ledgerSnap, productsSnap, balSnap] = await Promise.all([
      ledgerCol.stock().get(),
      root.collection('products').get(),
      ledgerCol.balances().where('accountCode', '==', '1300').get(),
    ]);
    const products = new Map(productsSnap.docs.map((d) => [d.id, d.data() as { name?: string; quantity?: number; costPriceCents?: number }]));
    const rows = ledgerSnap.docs
      .map((d) => {
        const l = d.data() as { qty?: number; valueCents?: number; productName?: string };
        const p = products.get(d.id);
        const qty = l.qty ?? 0;
        const value = l.valueCents ?? 0;
        return {
          productId: d.id,
          name: p?.name ?? l.productName ?? d.id,
          qty,
          valueCents: value,
          averageCostCents: qty > 0 ? Math.round(value / qty) : null,
          catalogCostCents: p?.costPriceCents ?? null,
          tillQty: p?.quantity ?? null,
        };
      })
      .sort((a, b) => b.valueCents - a.valueCents);
    const inventoryBalance = balSnap.docs.reduce((sum, d) => {
      const b = d.data() as { debitCents?: number; creditCents?: number };
      return sum + (b.debitCents ?? 0) - (b.creditCents ?? 0);
    }, 0);
    return {
      inventoryMode: settings.inventoryMode,
      inventoryStartAt: settings.inventoryStartAt,
      rows,
      totalValueCents: rows.reduce((sum, r) => sum + r.valueCents, 0),
      inventoryAccountCents: inventoryBalance,
    };
  },

  async listExceptions() {
    const snap = await ledgerCol.exceptions().orderBy('lastSeenAt', 'desc').limit(200).get();
    return snap.docs.map((d) => {
      const e = d.data() as Record<string, any>;
      return {
        key: d.id,
        sourceType: e.sourceType,
        sourceId: e.sourceId,
        sourceRef: e.sourceRef ?? null,
        message: e.message,
        attempts: e.attempts ?? 1,
        firstSeenAt: tsToDate(e.firstSeenAt),
        lastSeenAt: tsToDate(e.lastSeenAt),
      };
    });
  },

  /** The overview card: is everything set up, balanced and caught up? */
  async status() {
    const settings = await getSettings();
    if (!settings.initialized) {
      return { initialized: false, settings };
    }
    const [tb, exceptions, currentPeriodSnap] = await Promise.all([
      this.trialBalance({ from: periodOf(settings.startDate!), to: periodOf(todayDate()) }),
      ledgerCol.exceptions().count().get(),
      ledgerCol.periods().doc(periodOf(todayDate())).get(),
    ]);
    return {
      initialized: true,
      settings,
      booksBalanced: tb.balanced,
      differenceCents: tb.differenceCents,
      pendingApprovals: tb.pendingApprovals,
      exceptions: exceptions.data().count,
      currentPeriod: periodOf(todayDate()),
      currentPeriodStatus: periodStatusOf(currentPeriodSnap),
    };
  },
};

/** What still depends on an account — so it can't be deactivated or deleted. */
function accountInUse(code: string, acc: AccountDoc, s: AccountingSettings): string | null {
  if (acc.systemKey) return 'the automatic postings use it';
  const maps: Array<[string, Record<string, string>]> = [
    ['a receipt mapping', s.receiptAccounts],
    ['a payment mapping', s.paymentAccounts],
    ['an expense category mapping', s.categoryAccounts],
    ['a revenue mapping', s.revenueAccounts],
  ];
  for (const [label, m] of maps) if (Object.values(m).includes(code)) return `${label} points at it`;
  if (s.defaultPurchaseAccount === code) return 'it is the default purchase account';
  return null;
}

/** T6: a refused posting (locked period etc.) is written to the audit log. */
async function logRefusal(err: unknown, actor: Actor, details: Record<string, unknown>) {
  if (!(err instanceof AppError) || err.statusCode < 400 || err.statusCode >= 500) return;
  if (err.statusCode !== 409 && err.statusCode !== 403) return;
  await auditService.log({
    userId: actor.id,
    userName: actor.name,
    action: 'POSTING_REFUSED',
    category: 'ACCOUNTING',
    details: { ...details, reason: err.message, code: err.code ?? null },
  });
}

export type { JournalStatus };
