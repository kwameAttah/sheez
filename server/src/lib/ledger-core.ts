/**
 * Pure double-entry helpers for the Finance accounting module (Phase 1).
 *
 * Nothing in here touches Firestore or the clock, so the rules that make the
 * ledger a ledger — a journal balances, money is integer pesewas, a correction
 * is a reversal — are unit-tested without an emulator
 * (`server/scripts/test-ledger-core.ts`).
 *
 * The PRD assumed PostgreSQL, where "a journal whose debits and credits differ
 * cannot be saved" is a CHECK constraint. Firestore has no constraints, so the
 * guarantee lives here instead: `validateJournalLines` runs inside the posting
 * transaction (`ledger-posting.ts`), which is the ONLY code path that writes a
 * journal, and client SDK writes to every `ledger_*` collection are denied in
 * `firestore.rules`.
 */

import type { AccountType } from '../constants/chart-of-accounts.js';

export interface JournalLineInput {
  accountCode: string;
  debitCents: number;
  creditCents: number;
  branchId?: string | null;
  note?: string | null;
}

/** Plain shape (not a discriminated union): the server builds without strictNullChecks, which would defeat narrowing. */
export interface ValidationResult {
  ok: boolean;
  error: string | null;
  totalCents: number;
}

const fail = (error: string): ValidationResult => ({ ok: false, error, totalCents: 0 });

/**
 * The balance rule. Each line is exactly one side, in whole pesewas, positive;
 * the journal has at least two lines; debits equal credits; and the total is
 * not zero (an all-zero journal records nothing and only adds noise).
 */
export function validateJournalLines(lines: JournalLineInput[]): ValidationResult {
  if (!Array.isArray(lines) || lines.length < 2) {
    return fail('A journal needs at least two lines.');
  }
  if (lines.length > 200) {
    return fail('A journal can have at most 200 lines.');
  }
  let debit = 0;
  let credit = 0;
  for (let i = 0; i < lines.length; i++) {
    const l = lines[i];
    const n = i + 1;
    if (!l.accountCode || typeof l.accountCode !== 'string') {
      return fail(`Line ${n} has no account.`);
    }
    const d = l.debitCents ?? 0;
    const c = l.creditCents ?? 0;
    if (!Number.isInteger(d) || !Number.isInteger(c)) {
      return fail(`Line ${n}: amounts must be whole pesewas.`);
    }
    if (d < 0 || c < 0) {
      return fail(`Line ${n}: amounts cannot be negative.`);
    }
    if ((d > 0 && c > 0) || (d === 0 && c === 0)) {
      return fail(`Line ${n} must have either a debit or a credit, not both.`);
    }
    debit += d;
    credit += c;
  }
  if (debit !== credit) {
    return fail(
      `Debits (${formatCents(debit)}) and credits (${formatCents(credit)}) differ by ${formatCents(
        Math.abs(debit - credit),
      )}.`,
    );
  }
  return { ok: true, error: null, totalCents: debit };
}

/** `1234567` → `"12,345.67"` (GHS shown once in a header, never per cell). */
export function formatCents(cents: number): string {
  const neg = cents < 0;
  const abs = Math.abs(cents);
  const whole = Math.floor(abs / 100)
    .toString()
    .replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  const frac = (abs % 100).toString().padStart(2, '0');
  return `${neg ? '-' : ''}${whole}.${frac}`;
}

/**
 * Merge lines that hit the same account on the same side (and branch), and drop
 * zero lines. Keeps the auto-posted sale journal to one line per account.
 */
export function mergeLines(lines: JournalLineInput[]): JournalLineInput[] {
  const out = new Map<string, JournalLineInput>();
  for (const l of lines) {
    const d = l.debitCents ?? 0;
    const c = l.creditCents ?? 0;
    if (d === 0 && c === 0) continue;
    const side = d > 0 ? 'D' : 'C';
    const key = `${l.accountCode}|${side}|${l.branchId ?? ''}`;
    const prev = out.get(key);
    if (prev) {
      prev.debitCents += d;
      prev.creditCents += c;
    } else {
      out.set(key, {
        accountCode: l.accountCode,
        debitCents: d,
        creditCents: c,
        branchId: l.branchId ?? null,
        note: l.note ?? null,
      });
    }
  }
  return Array.from(out.values());
}

/** The mirror image of a journal — how every correction is made (L3). */
export function reverseLines(lines: JournalLineInput[]): JournalLineInput[] {
  return lines.map((l) => ({
    accountCode: l.accountCode,
    debitCents: l.creditCents,
    creditCents: l.debitCents,
    branchId: l.branchId ?? null,
    note: l.note ?? null,
  }));
}

// ── Dates & periods ──────────────────────────────────────────────────────────
// Ghana is UTC+0 all year with no DST, so the business date in Africa/Accra is
// exactly the UTC date. No timezone library needed — and none would be correct
// for a tenant elsewhere either; the PRD scopes this to Ghana.

export const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;
export const PERIOD_RE = /^\d{4}-\d{2}$/;

export function isValidDate(s: unknown): s is string {
  if (typeof s !== 'string' || !DATE_RE.test(s)) return false;
  const d = new Date(`${s}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === s;
}

export function isValidPeriod(s: unknown): s is string {
  return typeof s === 'string' && PERIOD_RE.test(s) && Number(s.slice(5)) >= 1 && Number(s.slice(5)) <= 12;
}

export function businessDateOf(d: Date): string {
  return d.toISOString().slice(0, 10);
}

export function periodOf(date: string): string {
  return date.slice(0, 7);
}

export function addDays(date: string, days: number): string {
  const d = new Date(`${date}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + days);
  return businessDateOf(d);
}

export function firstDayOfPeriod(period: string): string {
  return `${period}-01`;
}

export function nextPeriod(period: string): string {
  let y = Number(period.slice(0, 4));
  let m = Number(period.slice(5, 7)) + 1;
  if (m > 12) {
    m = 1;
    y++;
  }
  return `${y}-${String(m).padStart(2, '0')}`;
}

/** Inclusive list of periods from `from` to `to` (capped to keep it sane). */
export function periodsBetween(from: string, to: string, cap = 240): string[] {
  const out: string[] = [];
  let p = from;
  while (p <= to && out.length < cap) {
    out.push(p);
    p = nextPeriod(p);
  }
  return out;
}

export function daysBetween(a: string, b: string): number {
  const ms = new Date(`${b}T00:00:00Z`).getTime() - new Date(`${a}T00:00:00Z`).getTime();
  return Math.round(ms / 86_400_000);
}

// ── Balances ─────────────────────────────────────────────────────────────────

export function normalSide(type: AccountType, isContra = false): 'DEBIT' | 'CREDIT' {
  const debitNormal = type === 'ASSET' || type === 'EXPENSE';
  return debitNormal !== isContra ? 'DEBIT' : 'CREDIT';
}

/** Net balance in the account's own normal direction (positive = normal). */
export function normalBalance(
  type: AccountType,
  isContra: boolean,
  debitCents: number,
  creditCents: number,
): number {
  return normalSide(type, isContra) === 'DEBIT' ? debitCents - creditCents : creditCents - debitCents;
}

// ── Journal builders (what the auto-poster posts) ────────────────────────────

export interface SalePaymentInput {
  method: string;
  amountCents: number;
  changeCents: number;
  /** Money that went to the online gateway, not into the till (settled online orders). */
  paidOnline?: boolean;
}

export interface SaleJournalInput {
  subtotalCents: number;
  discountCents: number;
  couponDiscountCents: number;
  taxCents: number;
  totalCents: number;
  payments: SalePaymentInput[];
  /** Revenue split by account; must sum to the subtotal. Omit to post it all to `revenue`. */
  revenueSplit?: Array<{ accountCode: string; amountCents: number }>;
  /**
   * The sale's tax by liability account (VAT, NHIL, GETFund… each to its own,
   * PRD V8), from the per-rate rows the POS records. Whatever part of
   * `taxCents` it does not explain goes to `accounts.taxOutput`.
   */
  taxSplit?: Array<{ accountCode: string; amountCents: number }>;
  /**
   * Cost of the items sold, when stock is kept in the books (perpetual): each
   * entry posts Dr its cost account, Cr Inventory. A self-contained pair, so it
   * never affects the revenue/receipt balancing above it.
   */
  costOfSales?: Array<{ costAccount: string; amountCents: number }>;
  inventoryAccount?: string;
  /** Settled online order: any unexplained remainder is its delivery fee. */
  isOnlineOrder: boolean;
  branchId: string | null;
  accounts: {
    revenue: string;
    discounts: string;
    taxOutput: string;
    deliveryIncome: string;
    rounding: string;
    onlineClearing: string;
    receiptFor: (method: string) => string;
  };
}

/**
 * The journal a sale posts on close (F6/F7):
 *
 *   Dr  receipt account per payment method (net of change)
 *   Dr  Discounts given (manual discount + coupon) — never netted silently
 *     Cr  Revenue (by category when mapped)
 *     Cr  Output VAT and levies
 *     Cr  Delivery fee income (settled online orders: what is left over)
 *
 * Any remainder that is NOT a delivery fee goes to Rounding differences, so the
 * journal always balances and the difference is visible rather than hidden.
 * Returns `null` for a sale that moved no money (a fully discounted order).
 */
export function buildSaleLines(input: SaleJournalInput): JournalLineInput[] | null {
  const b = input.branchId ?? null;
  const a = input.accounts;
  const lines: JournalLineInput[] = [];

  for (const p of input.payments) {
    const net = (p.amountCents ?? 0) - (p.changeCents ?? 0);
    if (net === 0) continue;
    const account = p.paidOnline ? a.onlineClearing : a.receiptFor(p.method);
    lines.push(
      net > 0
        ? { accountCode: account, debitCents: net, creditCents: 0, branchId: b }
        : { accountCode: account, debitCents: 0, creditCents: -net, branchId: b },
    );
  }

  const discount = (input.discountCents ?? 0) + (input.couponDiscountCents ?? 0);
  if (discount > 0) lines.push({ accountCode: a.discounts, debitCents: discount, creditCents: 0, branchId: b });

  const split =
    input.revenueSplit && input.revenueSplit.length > 0
      ? input.revenueSplit
      : [{ accountCode: a.revenue, amountCents: input.subtotalCents }];
  const splitTotal = split.reduce((s, r) => s + r.amountCents, 0);
  for (const r of split) {
    if (r.amountCents > 0) lines.push({ accountCode: r.accountCode, debitCents: 0, creditCents: r.amountCents, branchId: b });
  }
  // A split that does not add up to the subtotal (e.g. a product since deleted)
  // tops up / trims the default revenue account rather than unbalancing.
  const splitGap = input.subtotalCents - splitTotal;
  if (splitGap > 0) lines.push({ accountCode: a.revenue, debitCents: 0, creditCents: splitGap, branchId: b });
  if (splitGap < 0) lines.push({ accountCode: a.revenue, debitCents: -splitGap, creditCents: 0, branchId: b });

  if (input.taxCents > 0) {
    let explained = 0;
    for (const t of input.taxSplit ?? []) {
      const amt = Math.min(Math.max(0, t.amountCents), input.taxCents - explained);
      if (amt <= 0) continue;
      explained += amt;
      lines.push({ accountCode: t.accountCode, debitCents: 0, creditCents: amt, branchId: b });
    }
    if (input.taxCents - explained > 0) {
      lines.push({ accountCode: a.taxOutput, debitCents: 0, creditCents: input.taxCents - explained, branchId: b });
    }
  }

  const merged = mergeLines(lines);
  const debit = merged.reduce((s, l) => s + l.debitCents, 0);
  const credit = merged.reduce((s, l) => s + l.creditCents, 0);
  const residual = debit - credit;
  if (residual > 0) {
    merged.push({
      accountCode: input.isOnlineOrder ? a.deliveryIncome : a.rounding,
      debitCents: 0,
      creditCents: residual,
      branchId: b,
    });
  } else if (residual < 0) {
    merged.push({ accountCode: a.rounding, debitCents: -residual, creditCents: 0, branchId: b });
  }
  for (const c of input.costOfSales ?? []) {
    const amt = Math.round(c.amountCents);
    if (amt <= 0 || !input.inventoryAccount) continue;
    merged.push({ accountCode: c.costAccount, debitCents: amt, creditCents: 0, branchId: b });
    merged.push({ accountCode: input.inventoryAccount, debitCents: 0, creditCents: amt, branchId: b });
  }
  const final = mergeLines(merged);
  return final.length >= 2 ? final : null;
}

export interface FinanceTxnJournalInput {
  type: 'INCOME' | 'EXPENSE';
  amountCents: number;
  isPaid: boolean;
  categoryAccount: string;
  /** Cash/MoMo/bank account the money moved through (when paid). */
  moneyAccount: string;
  payables: string;
  receivables: string;
}

/**
 * An expense: Dr the category's account, Cr the money account it was paid from
 * (or Trade payables while unpaid). Income is the mirror. `null` for zero.
 */
export function buildFinanceTxnLines(input: FinanceTxnJournalInput): JournalLineInput[] | null {
  if (!Number.isInteger(input.amountCents) || input.amountCents <= 0) return null;
  const amt = input.amountCents;
  if (input.type === 'EXPENSE') {
    return [
      { accountCode: input.categoryAccount, debitCents: amt, creditCents: 0 },
      { accountCode: input.isPaid ? input.moneyAccount : input.payables, debitCents: 0, creditCents: amt },
    ];
  }
  return [
    { accountCode: input.isPaid ? input.moneyAccount : input.receivables, debitCents: amt, creditCents: 0 },
    { accountCode: input.categoryAccount, debitCents: 0, creditCents: amt },
  ];
}

/**
 * Till over/short (F9). Short: Dr Cash over/short, Cr Cash. Over: the reverse.
 * `null` when the count was exact.
 */
export function buildTillDifferenceLines(
  differenceCents: number,
  cashAccount: string,
  overShortAccount: string,
  branchId: string | null,
): JournalLineInput[] | null {
  if (!Number.isInteger(differenceCents) || differenceCents === 0) return null;
  const amt = Math.abs(differenceCents);
  return differenceCents < 0
    ? [
        { accountCode: overShortAccount, debitCents: amt, creditCents: 0, branchId },
        { accountCode: cashAccount, debitCents: 0, creditCents: amt, branchId },
      ]
    : [
        { accountCode: cashAccount, debitCents: amt, creditCents: 0, branchId },
        { accountCode: overShortAccount, debitCents: 0, creditCents: amt, branchId },
      ];
}

/** Cash the till should hold: opening float + cash taken, net of change given. */
export function expectedTillCash(
  openingCashCents: number,
  cashPayments: Array<{ amountCents: number; changeCents: number }>,
): number {
  return cashPayments.reduce((s, p) => s + (p.amountCents ?? 0) - (p.changeCents ?? 0), openingCashCents ?? 0);
}

/** Stable fingerprint of what a source SHOULD post, to detect edits. */
export function fingerprintOf(value: unknown): string {
  return JSON.stringify(value, (_k, v) =>
    v && typeof v === 'object' && !Array.isArray(v)
      ? Object.keys(v)
          .sort()
          .reduce<Record<string, unknown>>((acc, k) => {
            acc[k] = (v as Record<string, unknown>)[k];
            return acc;
          }, {})
      : v,
  );
}

// ── Supplier bills (Phase 2) ─────────────────────────────────────────────────

export interface BillJournalInput {
  /** One entry per bill line: the account it is charged to and its amount. */
  lines: Array<{ accountCode: string; amountCents: number; note?: string | null }>;
  taxCents: number;
  /** VAT-registered: input tax is recoverable (an asset). Otherwise it is a cost. */
  vatRegistered: boolean;
  /** What the supplier is owed — the bill's own total, whatever the lines sum to. */
  totalCents: number;
  accounts: { payables: string; vatInput: string; rounding: string };
}

/**
 * A supplier bill (F12): Dr each line's account (+ Dr VAT input when the
 * business is VAT-registered; otherwise the tax is part of the cost and goes on
 * the largest line), Cr Trade payables for the bill total. Amounts are rounded
 * to whole pesewas per line (a bill line may carry a fractional quantity), and
 * any difference against the bill total lands on Rounding differences so the
 * payable always equals what the supplier is actually owed.
 */
export function buildBillLines(input: BillJournalInput): JournalLineInput[] | null {
  const lines: JournalLineInput[] = input.lines
    .map((l) => ({
      accountCode: l.accountCode,
      debitCents: Math.round(l.amountCents),
      creditCents: 0,
      note: l.note ?? null,
    }))
    .filter((l) => l.debitCents > 0);
  const tax = Math.round(input.taxCents ?? 0);
  if (tax > 0) {
    if (input.vatRegistered || lines.length === 0) {
      lines.push({ accountCode: input.accounts.vatInput, debitCents: tax, creditCents: 0, note: 'Input tax' });
    } else {
      const largest = lines.reduce((a, b) => (b.debitCents > a.debitCents ? b : a));
      largest.debitCents += tax;
    }
  }
  const total = Math.round(input.totalCents);
  if (total <= 0) return null;
  const debits = lines.reduce((s, l) => s + l.debitCents, 0);
  const gap = total - debits;
  if (gap > 0) lines.push({ accountCode: input.accounts.rounding, debitCents: gap, creditCents: 0 });
  if (gap < 0) lines.push({ accountCode: input.accounts.rounding, debitCents: 0, creditCents: -gap });
  lines.push({ accountCode: input.accounts.payables, debitCents: 0, creditCents: total });
  const merged = mergeLines(lines);
  return merged.length >= 2 ? merged : null;
}

/** Paying a supplier: Dr Trade payables, Cr the account the money left from. */
export function buildBillPaymentLines(
  amountCents: number,
  payables: string,
  moneyAccount: string,
): JournalLineInput[] | null {
  const amt = Math.round(amountCents);
  if (amt <= 0) return null;
  return [
    { accountCode: payables, debitCents: amt, creditCents: 0 },
    { accountCode: moneyAccount, debitCents: 0, creditCents: amt },
  ];
}

/** Tax rate type (the POS `tax_rates.type`) → its own liability account. */
export const TAX_TYPE_ACCOUNTS: Record<string, string> = {
  VAT: '2100',
  GST: '2100',
  SALES_TAX: '2100',
  SERVICE_TAX: '2100',
  NHIL: '2110',
  GETFUND_LEVY: '2120',
  COVID_LEVY: '2130',
  TOURISM_LEVY: '2140',
};

// ── Stock at weighted average cost (Phase 2b, perpetual inventory) ───────────

/** The ledger's own valuation of one product: units on hand and their cost. */
export interface StockState {
  qty: number;
  valueCents: number;
}

/** Current average unit cost, or the fallback when there is nothing to average. */
export function averageUnitCost(state: StockState, fallbackUnitCents: number): number {
  return state.qty > 0 && state.valueCents > 0 ? state.valueCents / state.qty : Math.max(0, fallbackUnitCents || 0);
}

/**
 * Take `qty` units out at average cost. Taking the last units takes the whole
 * remaining value, so rounding never strands a few pesewas in stock.
 */
export function issueStock(state: StockState, qty: number, fallbackUnitCents: number) {
  const unit = averageUnitCost(state, fallbackUnitCents);
  const valueCents = state.qty > 0 && qty >= state.qty && state.valueCents > 0 ? state.valueCents : Math.round(unit * qty);
  return { valueCents, next: { qty: state.qty - qty, valueCents: state.valueCents - valueCents } };
}

/** Put `qty` units in at `unitCents` each (a receipt, a count gain, a void). */
export function receiveStock(state: StockState, qty: number, unitCents: number) {
  const valueCents = Math.round(qty * Math.max(0, unitCents));
  return { valueCents, next: { qty: state.qty + qty, valueCents: state.valueCents + valueCents } };
}

/** Dr `debit`, Cr `credit` for a positive amount; null for nothing to post. */
export function pairLines(debit: string, credit: string, amountCents: number, branchId: string | null = null): JournalLineInput[] | null {
  const amt = Math.round(amountCents);
  if (amt <= 0) return null;
  return [
    { accountCode: debit, debitCents: amt, creditCents: 0, branchId },
    { accountCode: credit, debitCents: 0, creditCents: amt, branchId },
  ];
}
