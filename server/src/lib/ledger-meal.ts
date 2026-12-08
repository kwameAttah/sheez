import type { JournalLineInput } from './ledger-core.js';

/**
 * How meal-programme events reach the books (PRD change CR-1). Pure: no clock,
 * no database, so the posting map can be read and tested on its own.
 *
 * The map (integer pesewas; every journal balances by construction):
 *
 *   Guardian's payment verified   Dr money account      Cr Customer deposits (paid ahead)
 *                                                       Cr Receivables (settling meals owed)
 *   Meal served                   Dr Customer deposits (from money paid ahead)
 *                                 Dr Receivables (served on credit)   Cr Meal income
 *   Meal served, company pays     Dr Receivables        Cr Meal income
 *   Meal reversed                 the exact opposite of the meal
 *   Payment reversed              the exact opposite of the payment
 *   Transfer between siblings     nothing: deposits to deposits
 *   Refund approved               Dr Customer deposits  Cr Refunds payable
 *   Refund cancelled              the opposite
 *   Refund paid out               Dr Refunds payable    Cr money account
 *   Balance brought in at cutover Dr Receivables / Cr Customer deposits, against Opening balance equity
 *   Company statement, extras     Dr Receivables        Cr Meal income   (uncollected orders, minimum shortfall)
 *   Company credit note           Dr Meal income        Cr Receivables
 *   Company payment               Dr money account      Cr Receivables
 *
 * Paying off a meal already eaten is never income a second time: the meal was
 * the income, the payment only clears the receivable.
 *
 * NO TAX is posted on programme meals. That is this build's assumption until
 * finance says otherwise; if they are taxable, the tax split belongs here.
 */

export interface MealAccounts {
  income: string;
  deposits: string;
  receivables: string;
  refundsPayable: string;
  openingEquity: string;
  /** Where money arrives or leaves, by method. `OTHER` is the fallback. */
  money: Record<string, string>;
}

export const DEFAULT_MEAL_ACCOUNTS: MealAccounts = {
  income: '4050',
  deposits: '2320',
  receivables: '1200',
  refundsPayable: '2330',
  openingEquity: '3900',
  money: { CASH: '1000', MOBILE_MONEY: '1110', BANK_TRANSFER: '1020', CHEQUE: '1020', OTHER: '1020' },
};

/** Accounts this posting needs that a store's chart may not have yet. */
export const MEAL_ACCOUNTS_TO_CREATE = [
  { code: '4050', name: 'Meal programme income', type: 'REVENUE' as const, group: 'Revenue' },
  { code: '2330', name: 'Meal refunds payable', type: 'LIABILITY' as const, group: 'Customer liabilities' },
];

export const moneyAccount = (a: MealAccounts, method: string | null | undefined) =>
  a.money[String(method ?? 'OTHER')] ?? a.money.OTHER;

export interface MealMovement {
  type: string;
  amountCents: number;
  advanceDeltaCents?: number;
  arrearsDeltaCents?: number;
  heldDeltaCents?: number;
  billTo?: string | null;
  /** How the money moved, for payments and refunds paid out. */
  method?: string | null;
}

const dr = (accountCode: string, cents: number, note?: string): JournalLineInput => ({ accountCode, debitCents: cents, creditCents: 0, note: note ?? null });
const cr = (accountCode: string, cents: number, note?: string): JournalLineInput => ({ accountCode, debitCents: 0, creditCents: cents, note: note ?? null });

/**
 * The journal lines for one balance movement, or null when it moves nothing in
 * the books (a sibling transfer, a zero amount, a type this map does not know).
 *
 * The three personal positions map straight onto three accounts: money paid
 * ahead is a liability (deposits), money owed is an asset (receivables), a
 * refund waiting to be paid is a liability (refunds payable). Whatever is left
 * over is the other side of the event: money, income, or opening equity.
 */
export function movementLines(m: MealMovement, a: MealAccounts): JournalLineInput[] | null {
  const company = m.billTo === 'INSTITUTION';
  const adv = Math.trunc(m.advanceDeltaCents ?? 0);
  const arr = Math.trunc(m.arrearsDeltaCents ?? 0);
  const held = Math.trunc(m.heldDeltaCents ?? 0);
  const lines: JournalLineInput[] = [];
  let net = 0; // debits minus credits so far
  const push = (code: string, signedDebit: number) => {
    if (signedDebit === 0) return;
    lines.push(signedDebit > 0 ? dr(code, signedDebit) : cr(code, -signedDebit));
    net += signedDebit;
  };

  let other: string | null;
  switch (m.type) {
    case 'MEAL_SERVED':
    case 'MEAL_REVERSED': {
      other = a.income;
      if (company) {
        // No personal balance moves: the company owes for the meal.
        push(a.receivables, m.type === 'MEAL_SERVED' ? m.amountCents : -m.amountCents);
      }
      break;
    }
    case 'PAYMENT_VERIFIED':
    case 'PAYMENT_REVERSED':
    case 'REFUND_DISBURSED':
      other = moneyAccount(a, m.method);
      break;
    case 'OPENING_BALANCE':
      other = a.openingEquity;
      break;
    case 'REFUND_APPROVED':
    case 'REFUND_CANCELLED':
      other = null; // deposits against refunds payable; nothing left over
      break;
    default:
      return null; // transfers and anything unknown: no entry
  }
  push(a.deposits, -adv); // more paid ahead = more owed back = credit
  push(a.receivables, arr); // more owed to us = debit
  push(a.refundsPayable, -held);
  if (net !== 0) {
    if (!other) return null; // would not balance: refuse rather than invent a side
    push(other, -net);
  }
  return lines.length >= 2 ? lines : null;
}

/** Two-sided entry helper for the company-side documents. */
export function pair(debit: string, credit: string, cents: number): JournalLineInput[] | null {
  return cents > 0 ? [dr(debit, cents), cr(credit, cents)] : null;
}

/** The part of a company statement that was not already earned when a meal was handed over. */
export function statementExtrasCents(lines: Array<{ kind: string; amountCents: number }>): number {
  return lines.filter((l) => l.kind !== 'COLLECTED').reduce((n, l) => n + Math.trunc(l.amountCents), 0);
}

/** What the books should hold at cutover: every child's position, against opening equity. */
export function openingLines(totals: { advanceCents: number; arrearsCents: number; heldCents: number }, a: MealAccounts): JournalLineInput[] | null {
  return movementLines(
    { type: 'OPENING_BALANCE', amountCents: 0, advanceDeltaCents: totals.advanceCents, arrearsDeltaCents: totals.arrearsCents, heldDeltaCents: totals.heldCents },
    a,
  );
}
