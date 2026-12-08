/**
 * The posting engine — the ONLY code that writes a journal or moves a balance.
 *
 * Every posting runs inside one Firestore transaction that, in order:
 *   1. lets the caller read whatever source state it needs (idempotency),
 *   2. reads the periods, accounts and journal counter the journals touch,
 *   3. validates every journal (balanced, accounts exist and are active, the
 *      period accepts it) — a failure here writes NOTHING,
 *   4. writes the journals, bumps `ledger_balances/{period}__{code}` for the
 *      ones that are POSTED, flags accounts as having postings, and writes the
 *      caller's source state.
 *
 * This is how the PRD's PostgreSQL guarantees (L2 balance constraint, L3
 * append-only, L7 period lock checked in the same transaction as the posting)
 * are met on Firestore: there is no other writer, and clients cannot write
 * these collections at all (firestore.rules).
 *
 * Posted journals are never edited. The only later writes to a journal doc are
 * the approval decision on a PENDING one and the `reversedBy*` back-link when a
 * reversal is posted against it.
 */

import { FieldValue, Timestamp, type Transaction, type DocumentReference } from 'firebase-admin/firestore';
import { getTenantRoot } from '../../lib/tenant-context.js';
import { AppError } from '../../middleware/errorHandler.js';
import {
  validateJournalLines,
  periodOf,
  businessDateOf,
  isValidDate,
  type JournalLineInput,
} from '../../lib/ledger-core.js';
import type { AccountType } from '../../constants/chart-of-accounts.js';

// ── Collections ──────────────────────────────────────────────────────────────

export const ledgerCol = {
  accounts: () => getTenantRoot().collection('ledger_accounts'),
  periods: () => getTenantRoot().collection('ledger_periods'),
  journals: () => getTenantRoot().collection('ledger_journals'),
  balances: () => getTenantRoot().collection('ledger_balances'),
  sources: () => getTenantRoot().collection('ledger_sources'),
  exceptions: () => getTenantRoot().collection('ledger_exceptions'),
  /** The ledger's own stock valuation per product (perpetual inventory). */
  stock: () => getTenantRoot().collection('ledger_stock'),
  settings: () => getTenantRoot().collection('settings').doc('accounting'),
  counter: () => getTenantRoot().collection('counters').doc('ledger_journals'),
};

// ── Types ────────────────────────────────────────────────────────────────────

export type JournalStatus = 'POSTED' | 'PENDING_APPROVAL' | 'REJECTED';
export type JournalSource =
  | 'MANUAL'
  | 'SALE'
  | 'SALE_VOID'
  | 'TILL_CLOSE'
  | 'EXPENSE'
  | 'INCOME'
  | 'BILL'
  | 'BILL_PAYMENT'
  | 'STOCK'
  | 'OPENING_STOCK'
  | 'ONLINE_ORDER'
  | 'ORDER_PAYMENT'
  | 'PAYOUT'
  | 'PLATFORM_FEE'
  | 'MEAL_PROGRAMME'
  | 'REVERSAL';
export type PeriodStatus = 'OPEN' | 'CLOSED' | 'LOCKED';

export interface AccountDoc {
  code: string;
  name: string;
  type: AccountType;
  group: string;
  isContra: boolean;
  systemKey: string | null;
  isActive: boolean;
  hasPostings: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

export interface StoredLine {
  accountCode: string;
  accountName: string;
  debitCents: number;
  creditCents: number;
  branchId: string | null;
  note: string | null;
}

export interface JournalDoc {
  number: string;
  date: string;
  period: string;
  status: JournalStatus;
  source: JournalSource;
  sourceType: string | null;
  sourceId: string | null;
  sourceRef: string | null;
  memo: string;
  reason: string | null;
  lines: StoredLine[];
  accountCodes: string[];
  totalCents: number;
  createdById: string;
  createdByName: string;
  createdAt: Timestamp;
  postedAt: Timestamp | null;
  approvedById: string | null;
  approvedByName: string | null;
  approvedAt: Timestamp | null;
  selfApproved: boolean;
  rejectedById: string | null;
  rejectedByName: string | null;
  rejectedAt: Timestamp | null;
  rejectionComment: string | null;
  reversesJournalId: string | null;
  reversesNumber: string | null;
  reversedByJournalId: string | null;
  reversedByNumber: string | null;
  latePostingFromDate: string | null;
  attachments: Array<{ url: string; name: string }>;
  meta: Record<string, unknown> | null;
}

export interface Actor {
  id: string;
  name: string;
}

export const SYSTEM_ACTOR: Actor = { id: 'system', name: 'FoodBase (automatic)' };

export interface JournalInput {
  date: string;
  memo: string;
  reason?: string | null;
  source: JournalSource;
  sourceType?: string | null;
  sourceId?: string | null;
  sourceRef?: string | null;
  lines: JournalLineInput[];
  status: 'POSTED' | 'PENDING_APPROVAL';
  createdBy: Actor;
  /**
   * Automatic postings never fail on a closed period: they land on today's date
   * with `latePostingFromDate` recording when the event really happened. A
   * manual journal into a closed/locked period is refused instead.
   */
  auto: boolean;
  /** Manual journal by an `accounting.manage` holder may adjust a CLOSED (not LOCKED) period. */
  allowClosedPeriod?: boolean;
  reverses?: { id: string; number: string } | null;
  attachments?: Array<{ url: string; name: string }>;
  meta?: Record<string, unknown> | null;
}

export class PostingBatch {
  readonly journals: Array<{ ref: DocumentReference; input: JournalInput }> = [];
  readonly sourceWrites: Array<{ ref: DocumentReference; data: Record<string, unknown> }> = [];
  readonly journalUpdates: Array<{ ref: DocumentReference; data: Record<string, unknown> }> = [];
  /** Ledger-owned side records written in the same transaction (e.g. stock valuation). */
  readonly extraWrites: Array<{ ref: DocumentReference; data: Record<string, unknown> }> = [];

  /** Queue a journal; returns the id it will have. */
  add(input: JournalInput): string {
    const ref = ledgerCol.journals().doc();
    this.journals.push({ ref, input });
    return ref.id;
  }

  setSource(key: string, data: Record<string, unknown>) {
    this.sourceWrites.push({
      ref: ledgerCol.sources().doc(key),
      data: { ...data, updatedAt: FieldValue.serverTimestamp() },
    });
  }

  linkReversal(originalId: string, reversalId: string) {
    this.journalUpdates.push({
      ref: ledgerCol.journals().doc(originalId),
      data: { reversedByJournalId: reversalId },
    });
  }

  /** Only for `ledger_*` documents; merged, with `updatedAt` stamped. */
  write(ref: DocumentReference, data: Record<string, unknown>) {
    this.extraWrites.push({ ref, data: { ...data, updatedAt: FieldValue.serverTimestamp() } });
  }

  get isEmpty() {
    return this.journals.length === 0 && this.sourceWrites.length === 0 && this.extraWrites.length === 0;
  }
}

export function todayDate(now: Date = new Date()): string {
  return businessDateOf(now);
}

export function journalNumber(seq: number): string {
  return `JNL-${String(seq).padStart(6, '0')}`;
}

export function periodStatusOf(snap: FirebaseFirestore.DocumentSnapshot | undefined): PeriodStatus {
  if (!snap || !snap.exists) return 'OPEN';
  const s = (snap.data() as { status?: PeriodStatus }).status;
  return s === 'CLOSED' || s === 'LOCKED' ? s : 'OPEN';
}

/** Increment the per-period balance rows for a set of lines (POSTED only). */
function bumpBalances(t: Transaction, period: string, lines: StoredLine[]) {
  const agg = new Map<string, { d: number; c: number }>();
  for (const l of lines) {
    const cur = agg.get(l.accountCode) ?? { d: 0, c: 0 };
    cur.d += l.debitCents;
    cur.c += l.creditCents;
    agg.set(l.accountCode, cur);
  }
  for (const [code, v] of agg) {
    t.set(
      ledgerCol.balances().doc(`${period}__${code}`),
      {
        period,
        accountCode: code,
        debitCents: FieldValue.increment(v.d),
        creditCents: FieldValue.increment(v.c),
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
  }
}

/**
 * Run a posting. `build` gets the transaction (to read source state with
 * `t.get`) and fills a batch; return `null` (or leave it empty) to write nothing.
 *
 * Returns the ids + numbers of the journals written, in batch order.
 */
export async function runPosting(
  build: (t: Transaction, batch: PostingBatch) => Promise<PostingBatch | null | void>,
  opts: { now?: Date } = {},
): Promise<Array<{ id: string; number: string; date: string; status: JournalStatus }>> {
  const db = getTenantRoot().firestore;
  return db.runTransaction(async (t) => {
    const batch = new PostingBatch();
    const built = await build(t, batch);
    const b: PostingBatch = (built as PostingBatch | null | undefined) ?? batch;
    if (b.isEmpty) return [];

    const today = todayDate(opts.now);

    // ---- reads (all before any write) ----
    for (const j of b.journals) {
      if (!isValidDate(j.input.date)) throw new AppError(400, `Invalid journal date "${j.input.date}".`);
    }
    const periodKeys = new Set<string>([periodOf(today)]);
    const codes = new Set<string>();
    for (const j of b.journals) {
      periodKeys.add(periodOf(j.input.date));
      for (const l of j.input.lines) codes.add(l.accountCode);
    }
    const periodList = Array.from(periodKeys);
    const codeList = Array.from(codes);
    const [periodSnaps, accountSnaps, counterSnap] = await Promise.all([
      periodList.length ? t.getAll(...periodList.map((p) => ledgerCol.periods().doc(p))) : Promise.resolve([]),
      codeList.length ? t.getAll(...codeList.map((c) => ledgerCol.accounts().doc(c))) : Promise.resolve([]),
      b.journals.length ? t.get(ledgerCol.counter()) : Promise.resolve(null),
    ]);
    const periodStatus = new Map<string, PeriodStatus>();
    periodList.forEach((p, i) => periodStatus.set(p, periodStatusOf(periodSnaps[i])));
    const accounts = new Map<string, AccountDoc>();
    accountSnaps.forEach((s) => {
      if (s.exists) accounts.set(s.id, s.data() as AccountDoc);
    });

    // ---- validate + resolve every journal before writing any ----
    const prepared: Array<{
      ref: DocumentReference;
      input: JournalInput;
      date: string;
      period: string;
      lateFrom: string | null;
      lines: StoredLine[];
      total: number;
    }> = [];
    for (const j of b.journals) {
      const v = validateJournalLines(j.input.lines);
      if (!v.ok) throw new AppError(400, v.error);
      for (const l of j.input.lines) {
        const acc = accounts.get(l.accountCode);
        if (!acc) throw new AppError(400, `Account ${l.accountCode} does not exist in the chart of accounts.`);
        if (!acc.isActive) throw new AppError(400, `Account ${l.accountCode} (${acc.name}) is inactive.`);
      }
      let date = j.input.date;
      let lateFrom: string | null = null;
      const status = periodStatus.get(periodOf(date)) ?? 'OPEN';
      if (j.input.auto) {
        if (status !== 'OPEN') {
          lateFrom = date;
          date = today;
          if ((periodStatus.get(periodOf(today)) ?? 'OPEN') !== 'OPEN') {
            throw new AppError(
              409,
              `The current period ${periodOf(today)} is not open, so automatic postings cannot be made.`,
              true,
              'PERIOD_NOT_OPEN',
            );
          }
        }
      } else if (status === 'LOCKED') {
        throw new AppError(409, `Period ${periodOf(date)} is locked. A Finance Manager must reopen it first.`, true, 'PERIOD_LOCKED');
      } else if (status === 'CLOSED' && !j.input.allowClosedPeriod) {
        throw new AppError(
          409,
          `Period ${periodOf(date)} is closed. Only a Finance Manager can post adjustments into it.`,
          true,
          'PERIOD_CLOSED',
        );
      }
      const lines: StoredLine[] = j.input.lines.map((l) => ({
        accountCode: l.accountCode,
        accountName: accounts.get(l.accountCode)!.name,
        debitCents: l.debitCents ?? 0,
        creditCents: l.creditCents ?? 0,
        branchId: l.branchId ?? null,
        note: l.note ?? null,
      }));
      prepared.push({ ref: j.ref, input: j.input, date, period: periodOf(date), lateFrom, lines, total: v.totalCents });
    }

    // ---- writes ----
    let seq = counterSnap && counterSnap.exists ? ((counterSnap.data() as { lastSeq?: number }).lastSeq ?? 0) : 0;
    const results: Array<{ id: string; number: string; date: string; status: JournalStatus }> = [];
    const numberById = new Map<string, string>();
    for (const p of prepared) {
      seq += 1;
      numberById.set(p.ref.id, journalNumber(seq));
    }
    // A reversal of a journal written in this SAME batch (a sale voided before
    // it was ever posted) is linked on the original's own doc, not by a second
    // write to it.
    const inBatchLinks = new Map<string, string>();
    const laterUpdates: Array<{ ref: DocumentReference; data: Record<string, unknown> }> = [];
    for (const u of b.journalUpdates) {
      const target = u.data.reversedByJournalId;
      if (numberById.has(u.ref.id) && typeof target === 'string') inBatchLinks.set(u.ref.id, target);
      else laterUpdates.push(u);
    }
    const touchedAccounts = new Set<string>();
    for (const p of prepared) {
      const number = numberById.get(p.ref.id)!;
      const posted = p.input.status === 'POSTED';
      const linkedReversal = inBatchLinks.get(p.ref.id) ?? null;
      const doc: Omit<JournalDoc, 'createdAt' | 'postedAt'> & { createdAt: unknown; postedAt: unknown } = {
        number,
        date: p.date,
        period: p.period,
        status: p.input.status,
        source: p.input.source,
        sourceType: p.input.sourceType ?? null,
        sourceId: p.input.sourceId ?? null,
        sourceRef: p.input.sourceRef ?? null,
        memo: p.input.memo,
        reason: p.input.reason ?? null,
        lines: p.lines,
        accountCodes: Array.from(new Set(p.lines.map((l) => l.accountCode))),
        totalCents: p.total,
        createdById: p.input.createdBy.id,
        createdByName: p.input.createdBy.name,
        createdAt: FieldValue.serverTimestamp(),
        postedAt: posted ? FieldValue.serverTimestamp() : null,
        approvedById: null,
        approvedByName: null,
        approvedAt: null,
        selfApproved: false,
        rejectedById: null,
        rejectedByName: null,
        rejectedAt: null,
        rejectionComment: null,
        reversesJournalId: p.input.reverses?.id ?? null,
        reversesNumber: p.input.reverses
          ? p.input.reverses.number || numberById.get(p.input.reverses.id) || null
          : null,
        reversedByJournalId: linkedReversal,
        reversedByNumber: linkedReversal ? numberById.get(linkedReversal) ?? null : null,
        latePostingFromDate: p.lateFrom,
        attachments: p.input.attachments ?? [],
        meta: p.input.meta ?? null,
      };
      t.set(p.ref, doc);
      if (posted) {
        bumpBalances(t, p.period, p.lines);
        for (const l of p.lines) touchedAccounts.add(l.accountCode);
      }
      results.push({ id: p.ref.id, number, date: p.date, status: p.input.status });
    }
    if (prepared.length) {
      t.set(ledgerCol.counter(), { lastSeq: seq, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    }
    for (const code of touchedAccounts) {
      if (!accounts.get(code)?.hasPostings) {
        t.update(ledgerCol.accounts().doc(code), { hasPostings: true, updatedAt: FieldValue.serverTimestamp() });
      }
    }
    for (const u of laterUpdates) {
      const data = { ...u.data };
      if (typeof data.reversedByJournalId === 'string') {
        data.reversedByNumber = numberById.get(data.reversedByJournalId as string) ?? null;
      }
      t.update(u.ref, data);
    }
    for (const s of b.sourceWrites) t.set(s.ref, s.data, { merge: true });
    for (const w of b.extraWrites) t.set(w.ref, w.data, { merge: true });
    return results;
  });
}

/**
 * Approve a PENDING journal: it becomes POSTED and only now moves balances.
 * The period check runs again here — a journal raised in an open month that has
 * since been locked cannot be slipped in by approving it.
 */
export async function approvePendingJournal(
  journalId: string,
  approver: Actor,
  opts: { selfApproved: boolean; allowClosedPeriod: boolean },
): Promise<JournalDoc> {
  const db = getTenantRoot().firestore;
  const ref = ledgerCol.journals().doc(journalId);
  await db.runTransaction(async (t) => {
    const snap = await t.get(ref);
    if (!snap.exists) throw new AppError(404, 'Journal not found');
    const j = snap.data() as JournalDoc;
    if (j.status !== 'PENDING_APPROVAL') throw new AppError(409, `This journal is ${j.status.toLowerCase().replace('_', ' ')}, not waiting for approval.`);
    const [periodSnap, ...accSnaps] = await Promise.all([
      t.get(ledgerCol.periods().doc(j.period)),
      ...j.accountCodes.map((c) => t.get(ledgerCol.accounts().doc(c))),
    ]);
    const status = periodStatusOf(periodSnap);
    if (status === 'LOCKED') {
      throw new AppError(409, `Period ${j.period} is locked, so this journal cannot be posted into it. Reject it, or reopen the period.`, true, 'PERIOD_LOCKED');
    }
    if (status === 'CLOSED' && !opts.allowClosedPeriod) {
      throw new AppError(409, `Period ${j.period} is closed. Only a Finance Manager can post into it.`, true, 'PERIOD_CLOSED');
    }
    for (const s of accSnaps) {
      if (!s.exists) throw new AppError(400, `Account ${s.id} no longer exists.`);
      if (!(s.data() as AccountDoc).isActive) throw new AppError(400, `Account ${s.id} is inactive.`);
    }
    t.update(ref, {
      status: 'POSTED',
      postedAt: FieldValue.serverTimestamp(),
      approvedById: approver.id,
      approvedByName: approver.name,
      approvedAt: FieldValue.serverTimestamp(),
      selfApproved: opts.selfApproved,
    });
    bumpBalances(t, j.period, j.lines);
    accSnaps.forEach((s) => {
      if (!(s.data() as AccountDoc).hasPostings) {
        t.update(s.ref, { hasPostings: true, updatedAt: FieldValue.serverTimestamp() });
      }
    });
    if (j.reversesJournalId) {
      t.update(ledgerCol.journals().doc(j.reversesJournalId), {
        reversedByJournalId: ref.id,
        reversedByNumber: j.number,
      });
    }
  });
  return (await ref.get()).data() as JournalDoc;
}
