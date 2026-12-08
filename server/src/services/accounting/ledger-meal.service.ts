import { FieldValue, Timestamp, type DocumentSnapshot } from 'firebase-admin/firestore';
import { getTenantRoot } from '../../lib/tenant-context.js';
import { businessDateOf } from '../../lib/ledger-core.js';
import {
  DEFAULT_MEAL_ACCOUNTS,
  MEAL_ACCOUNTS_TO_CREATE,
  moneyAccount,
  movementLines,
  openingLines,
  pair,
  statementExtrasCents,
  type MealAccounts,
} from '../../lib/ledger-meal.js';
import { AppError } from '../../middleware/errorHandler.js';
import { auditService } from '../audit.service.js';
import { featureFlagService } from '../feature-flag.service.js';
import { MEAL_PROGRAMMES_FEATURE_KEY } from '../meal-programme.service.js';
import { registerLedgerSweepExtension } from './ledger-autopost.service.js';
import { ledgerCol, runPosting, SYSTEM_ACTOR, todayDate, type Actor, type JournalDoc, type JournalInput } from './ledger-posting.js';
import { getSettings } from './ledger.service.js';

/**
 * Meal programmes in the books (PRD change CR-1). The posting map itself is
 * `lib/ledger-meal.ts`; this file only finds the events and hands them to the
 * ledger's ONE writer, `runPosting`.
 *
 * OFF until a Finance Manager switches it on (`enable`), even for a store with
 * both `finance_accounting` and `meal_programmes`. Switching on is one-way, for
 * the same reason stock tracking is: turning it off would strand the deposits
 * and receivables it had built up. It posts every child's position at that
 * instant as an opening entry, and from then on every later event.
 *
 * Like the rest of auto-posting it is a SWEEP. Nothing in serving, payments or
 * the company flow calls the ledger, so those paths are byte-identical with
 * this on or off, and a ledger fault can never stop a meal being served.
 *
 *   mp_movements          by `at`         every personal balance event
 *   mp_statements         by `updatedAt`  the extras on a company statement, and its withdrawal
 *   mp_company_payments   by `updatedAt`  a company payment, and its reversal
 *   mp_company_credits    by `createdAt`  a credit note
 *
 * Idempotent per source through `ledger_sources`, read inside the posting
 * transaction, so overlapping runs never double-post.
 */

const OVERLAP_MS = 2 * 60 * 1000;
const PAGE = 200;
type Outcome = 'posted' | 'skipped' | 'failed';

interface MealLedgerSettings {
  enabled: boolean;
  startAt: Date | null;
  accounts: MealAccounts;
  cursors: Record<'movements' | 'statements' | 'payments' | 'credits', Date | null>;
}

const root = () => getTenantRoot();
const tsDate = (v: unknown): Date | null => (v instanceof Timestamp ? v.toDate() : null);

async function mealSettings(): Promise<MealLedgerSettings> {
  const d = ((await ledgerCol.settings().get()).data() as any)?.mealProgrammes ?? {};
  return {
    enabled: d.enabled === true,
    startAt: tsDate(d.startAt),
    accounts: {
      ...DEFAULT_MEAL_ACCOUNTS,
      ...(d.accounts ?? {}),
      money: { ...DEFAULT_MEAL_ACCOUNTS.money, ...(d.accounts?.money ?? {}) },
    },
    cursors: {
      movements: tsDate(d.cursors?.movements),
      statements: tsDate(d.cursors?.statements),
      payments: tsDate(d.cursors?.payments),
      credits: tsDate(d.cursors?.credits),
    },
  };
}

async function ensureAccounts() {
  for (const a of MEAL_ACCOUNTS_TO_CREATE) {
    const ref = ledgerCol.accounts().doc(a.code);
    if ((await ref.get()).exists) continue;
    const now = FieldValue.serverTimestamp();
    await ref.set({ ...a, isContra: false, systemKey: null, isActive: true, hasPostings: false, createdAt: now, updatedAt: now });
  }
}

async function fail(key: string, sourceType: string, sourceId: string, err: unknown) {
  const message = err instanceof Error ? err.message : String(err);
  await ledgerCol.exceptions().doc(key).set(
    { sourceType, sourceId, sourceRef: null, message, attempts: FieldValue.increment(1), lastSeenAt: FieldValue.serverTimestamp() },
    { merge: true },
  );
  console.error(`[ledger] could not post ${key}: ${message}`);
}
const clear = (key: string) => ledgerCol.exceptions().doc(key).delete().catch(() => undefined);

const base = (date: string, memo: string, sourceType: string, sourceId: string, sourceRef: string | null) =>
  ({ date, memo, source: 'MEAL_PROGRAMME', sourceType, sourceId, sourceRef, status: 'POSTED', createdBy: SYSTEM_ACTOR, auto: true }) as Omit<JournalInput, 'lines'>;

/** Post once, keyed. `build` returns null when there is nothing to post. */
async function postOnce(key: string, sourceType: string, sourceId: string, build: () => Promise<JournalInput | null>): Promise<Outcome> {
  const stateRef = ledgerCol.sources().doc(key);
  if ((await stateRef.get()).data()?.done) return 'skipped';
  try {
    const input = await build();
    const res = await runPosting(async (t, batch) => {
      if ((await t.get(stateRef)).data()?.done) return null;
      const journalId = input ? batch.add(input) : null;
      batch.setSource(key, { sourceType, sourceId, done: true, journalId });
      return batch;
    });
    await clear(key);
    return res.length ? 'posted' : 'skipped';
  } catch (err) {
    await fail(key, sourceType, sourceId, err);
    return 'failed';
  }
}

/** Reverse what `key` posted, once. Used when a statement is withdrawn or a company payment reversed. */
async function reverseOnce(key: string, sourceType: string, sourceId: string, memo: string): Promise<Outcome> {
  const stateRef = ledgerCol.sources().doc(key);
  const pre = (await stateRef.get()).data() ?? {};
  if (!pre.done || pre.reversed) return 'skipped';
  try {
    const res = await runPosting(async (t, batch) => {
      const st = (await t.get(stateRef)).data() ?? {};
      if (!st.done || st.reversed) return null;
      if (st.journalId) {
        const orig = await t.get(ledgerCol.journals().doc(st.journalId));
        if (orig.exists) {
          const j = orig.data() as JournalDoc;
          const revId = batch.add({
            ...base(todayDate(), `${memo}: reverses ${j.number}`, sourceType, sourceId, j.sourceRef ?? null),
            source: 'REVERSAL',
            lines: j.lines.map((l) => ({ accountCode: l.accountCode, debitCents: l.creditCents, creditCents: l.debitCents, note: l.note })),
            reverses: { id: orig.id, number: j.number },
          });
          batch.linkReversal(orig.id, revId);
        }
      }
      batch.setSource(key, { reversed: true });
      return batch;
    });
    await clear(`${key}_rev`);
    return res.length ? 'posted' : 'skipped';
  } catch (err) {
    await fail(`${key}_rev`, sourceType, sourceId, err);
    return 'failed';
  }
}

const MOVEMENT_MEMO: Record<string, string> = {
  MEAL_SERVED: 'Meal served',
  MEAL_REVERSED: 'Meal reversed',
  PAYMENT_VERIFIED: 'Meal payment received',
  PAYMENT_REVERSED: 'Meal payment reversed',
  REFUND_APPROVED: 'Meal refund approved',
  REFUND_CANCELLED: 'Meal refund cancelled',
  REFUND_DISBURSED: 'Meal refund paid out',
  OPENING_BALANCE: 'Meal balance brought in',
};

async function postMovement(s: MealLedgerSettings, doc: DocumentSnapshot): Promise<Outcome> {
  const m = doc.data() as any;
  const when = tsDate(m.at);
  // Everything up to the switch-on instant is inside the opening entry.
  if (!when || !s.startAt || when <= s.startAt) return 'skipped';
  return postOnce(`mpm_${doc.id}`, 'meal_movement', doc.id, async () => {
    let method: string | null = null;
    let date: string = typeof m.date === 'string' ? m.date : businessDateOf(when);
    let ref: string | null = null;
    if (m.receiptId) {
      const r = (await root().collection('mp_receipts').doc(m.receiptId).get()).data() as any;
      method = r?.method ?? null;
      ref = r?.number ?? null;
      // The day the money actually arrived, not the day it was typed in.
      if (m.type === 'PAYMENT_VERIFIED' && typeof r?.paidOn === 'string') date = r.paidOn;
    }
    if (m.refundId && m.type === 'REFUND_DISBURSED') {
      const r = (await root().collection('mp_refunds').doc(m.refundId).get()).data() as any;
      method = r?.disbursed?.method ?? null;
      if (typeof r?.disbursed?.paidOn === 'string') date = r.disbursed.paidOn;
    }
    const lines = movementLines(
      { type: m.type, amountCents: Number(m.amountCents ?? 0), advanceDeltaCents: m.advanceDeltaCents, arrearsDeltaCents: m.arrearsDeltaCents, heldDeltaCents: m.heldDeltaCents, billTo: m.billTo, method },
      s.accounts,
    );
    if (!lines) return null;
    const label = MOVEMENT_MEMO[m.type] ?? 'Meal programme';
    return { ...base(date, `${label}${m.slotName ? ` (${m.slotName})` : ''}${ref ? ` ${ref}` : ''}`, 'meal_movement', doc.id, ref), lines, meta: { memberId: m.memberId, programmeId: m.programmeId, type: m.type } };
  });
}

async function postStatement(s: MealLedgerSettings, doc: DocumentSnapshot): Promise<Outcome> {
  const st = doc.data() as any;
  const created = tsDate(st.createdAt);
  if (!created || !s.startAt || created <= s.startAt) return 'skipped';
  const key = `mpst_${doc.id}`;
  if (st.status === 'VOID') {
    // Withdrawn before it was ever posted: mark it done so it never posts.
    if (!(await ledgerCol.sources().doc(key).get()).data()?.done) {
      await ledgerCol.sources().doc(key).set({ sourceType: 'meal_statement', sourceId: doc.id, done: true, journalId: null, reversed: true }, { merge: true });
      return 'skipped';
    }
    // Its credit notes go with it: the company account stops counting them the
    // moment the statement is withdrawn, so the books must too.
    const creditSnap = await root().collection('mp_company_credits').where('statementId', '==', doc.id).get();
    for (const c of creditSnap.docs) {
      await reverseOnce(`mpcc_${c.id}`, 'meal_company_credit', c.id, `Credit note withdrawn with statement ${st.number}`);
    }
    return reverseOnce(key, 'meal_statement', doc.id, `Statement ${st.number} withdrawn`);
  }
  return postOnce(key, 'meal_statement', doc.id, async () => {
    // Collected meals were income the day they were handed over. Only what the
    // contract adds on top is new here.
    const lines = pair(s.accounts.receivables, s.accounts.income, statementExtrasCents(st.lines ?? []));
    return lines ? { ...base(st.issuedDate, `Meal statement ${st.number}: uncollected orders and minimum`, 'meal_statement', doc.id, st.number), lines } : null;
  });
}

async function postCompanyPayment(s: MealLedgerSettings, doc: DocumentSnapshot): Promise<Outcome> {
  const p = doc.data() as any;
  const created = tsDate(p.createdAt);
  if (!created || !s.startAt || created <= s.startAt) return 'skipped';
  const key = `mpcp_${doc.id}`;
  if (p.status === 'REVERSED') {
    if (!(await ledgerCol.sources().doc(key).get()).data()?.done) {
      await ledgerCol.sources().doc(key).set({ sourceType: 'meal_company_payment', sourceId: doc.id, done: true, journalId: null, reversed: true }, { merge: true });
      return 'skipped';
    }
    return reverseOnce(key, 'meal_company_payment', doc.id, 'Company meal payment reversed');
  }
  return postOnce(key, 'meal_company_payment', doc.id, async () => {
    const lines = pair(moneyAccount(s.accounts, p.method), s.accounts.receivables, Number(p.amountCents ?? 0));
    return lines ? { ...base(p.receivedDate, `Company meal payment${p.reference ? ` (${p.reference})` : ''}`, 'meal_company_payment', doc.id, p.reference || null), lines } : null;
  });
}

async function postCredit(s: MealLedgerSettings, doc: DocumentSnapshot): Promise<Outcome> {
  const c = doc.data() as any;
  const created = tsDate(c.createdAt);
  if (!created || !s.startAt || created <= s.startAt) return 'skipped';
  return postOnce(`mpcc_${doc.id}`, 'meal_company_credit', doc.id, async () => {
    const st = (await root().collection('mp_statements').doc(c.statementId).get()).data() as any;
    if (st?.status === 'VOID') return null;
    const lines = pair(s.accounts.income, s.accounts.receivables, Number(c.amountCents ?? 0));
    return lines ? { ...base(businessDateOf(created), `Credit note on meal statement ${c.statementNumber}: ${c.reason}`.slice(0, 200), 'meal_company_credit', doc.id, c.statementNumber ?? null), lines } : null;
  });
}

const HANDLERS: Record<string, [string, string, keyof MealLedgerSettings['cursors'], (s: MealLedgerSettings, d: DocumentSnapshot) => Promise<Outcome>]> = {
  meal_movement: ['mp_movements', 'at', 'movements', postMovement],
  meal_statement: ['mp_statements', 'updatedAt', 'statements', postStatement],
  meal_company_payment: ['mp_company_payments', 'updatedAt', 'payments', postCompanyPayment],
  meal_company_credit: ['mp_company_credits', 'createdAt', 'credits', postCredit],
};

async function scan(s: MealLedgerSettings, sourceType: string, deadline: number) {
  const [collection, field, cursorKey, handle] = HANDLERS[sourceType];
  const counts = { posted: 0, skipped: 0, failed: 0 };
  const cursor = s.cursors[cursorKey] ?? s.startAt;
  const since = new Date((cursor ?? new Date(0)).getTime() - OVERLAP_MS);
  let maxSeen = cursor;
  let last: DocumentSnapshot | null = null;
  let truncated = false;
  for (;;) {
    let q = root().collection(collection).where(field, '>=', Timestamp.fromDate(since)).orderBy(field, 'asc').limit(PAGE);
    if (last) q = q.startAfter(last);
    const snap = await q.get();
    for (const d of snap.docs) {
      counts[await handle(s, d)]++;
      const v = tsDate(d.get(field));
      if (v && (!maxSeen || v > maxSeen)) maxSeen = v;
      if (Date.now() > deadline) {
        truncated = true;
        break;
      }
    }
    if (truncated || snap.size < PAGE) break;
    last = snap.docs[snap.docs.length - 1];
  }
  return { counts, cursor: maxSeen, truncated };
}

export const ledgerMealService = {
  async status() {
    const [s, on] = await Promise.all([mealSettings(), featureFlagService.isEnabled(MEAL_PROGRAMMES_FEATURE_KEY, {})]);
    return { available: on, enabled: s.enabled, startAt: s.startAt?.toISOString() ?? null, accounts: s.accounts };
  },

  /**
   * Start posting meal programmes to the books. One-way. Posts every child's
   * position as it stands (money paid ahead, money owed, refunds waiting) as an
   * opening entry against Opening balance equity, then every later event.
   * Do it when nobody is serving or verifying a payment: an event in the same
   * instant could be counted in both the opening entry and the sweep.
   */
  async enable(actor: Actor) {
    const settings = await getSettings();
    if (!settings.initialized) throw new AppError(409, 'Set up the books first.');
    if (!(await featureFlagService.isEnabled(MEAL_PROGRAMMES_FEATURE_KEY, {}))) {
      throw new AppError(409, 'Meal programmes are not switched on for this store.');
    }
    const s = await mealSettings();
    if (s.enabled) throw new AppError(409, 'Meal programmes are already posted to the books.');
    await ensureAccounts();
    const startAt = new Date();
    const balances = await root().collection('mp_balances').get();
    const totals = { advanceCents: 0, arrearsCents: 0, heldCents: 0 };
    for (const d of balances.docs) {
      const b = d.data() as any;
      totals.advanceCents += Number(b.advanceCents ?? 0);
      totals.arrearsCents += Number(b.arrearsCents ?? 0);
      totals.heldCents += Number(b.refundHeldCents ?? 0);
    }
    const lines = openingLines(totals, s.accounts);
    if (lines) {
      await runPosting(async (_t, batch) => {
        batch.add({
          ...base(todayDate(startAt), 'Meal programmes: balances brought into the books', 'meal_opening', 'opening', null),
          lines,
          createdBy: actor,
          meta: totals,
        });
        return batch;
      });
    }
    await ledgerCol.settings().set(
      { mealProgrammes: { enabled: true, startAt: Timestamp.fromDate(startAt), enabledBy: actor, accounts: s.accounts } },
      { merge: true },
    );
    await auditService.log({
      userId: actor.id,
      userName: actor.name,
      action: 'MEAL_PROGRAMME_POSTING_ENABLED',
      category: 'ACCOUNTING',
      entityType: 'settings',
      entityId: 'accounting',
      details: totals,
    } as any);
    return { ...(await this.status()), opening: totals };
  },

  /** One pass. Called by the ledger sweep; a store that has not switched this on returns at once. */
  async sync(deadline: number) {
    const s = await mealSettings();
    if (!s.enabled || !s.startAt) return { status: 'off' as const, truncated: false };
    if (!(await featureFlagService.isEnabled(MEAL_PROGRAMMES_FEATURE_KEY, {}))) return { status: 'off' as const, truncated: false };

    // Anything that failed last time, first: the cursor has moved past it.
    let retried = 0;
    const ex = await ledgerCol.exceptions().limit(100).get();
    for (const e of ex.docs) {
      const { sourceType, sourceId } = e.data() as { sourceType: string; sourceId: string };
      const h = HANDLERS[sourceType];
      if (!h || Date.now() > deadline) continue;
      const src = await root().collection(h[0]).doc(sourceId).get();
      if (!src.exists) await e.ref.delete();
      else {
        await h[3](s, src);
        retried++;
      }
    }

    const out: Record<string, unknown> = { status: 'ok', retried };
    const cursors: Record<string, Timestamp> = {};
    let truncated = false;
    for (const type of Object.keys(HANDLERS)) {
      const r = await scan(s, type, deadline);
      out[HANDLERS[type][2]] = r.counts;
      if (r.cursor) cursors[HANDLERS[type][2]] = Timestamp.fromDate(r.cursor);
      truncated = truncated || r.truncated;
    }
    await ledgerCol.settings().set({ mealProgrammes: { cursors } }, { merge: true });
    return { ...out, truncated };
  },
};

registerLedgerSweepExtension('mealProgrammes', (deadline) => ledgerMealService.sync(deadline));
