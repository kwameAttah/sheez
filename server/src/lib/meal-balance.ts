/**
 * Pure money rules for a child's meal balance (docs/prd/meal-programmes-prd.md
 * section 5; finance review MP-014, MP-015, MP-017, MP-031, UAT-05 to UAT-14).
 *
 * A balance is two non-negative numbers of pesewas: `advanceCents` (money paid
 * and not yet eaten) and `arrearsCents` (meals eaten and not yet paid). They
 * are never netted against each other silently, and neither ever goes
 * negative. No Firestore and no clock here: the service applies these inside
 * its transaction, and scripts/test-meal-balance.ts drives this file alone.
 */

export interface Balance {
  advanceCents: number;
  arrearsCents: number;
}

export const ZERO_BALANCE: Balance = { advanceCents: 0, arrearsCents: 0 };

export interface ServeRules {
  /** May a prepaid balance be drawn down? */
  allowAdvance: boolean;
  /** May a member with too little money still be served, and owe for it? */
  allowArrears: boolean;
}

export type ServeOutcome =
  | { ok: true; appliedAdvanceCents: number; arrearsCents: number; next: Balance }
  | { ok: false; reason: 'NO_FUNDS'; shortCents: number };

function assertCents(n: number, what: string) {
  if (!Number.isInteger(n) || n < 0) throw new Error(`${what} must be whole pesewas, zero or more`);
}

/**
 * Charge one served meal: advance first, the shortfall becomes money owed.
 * Refused only when the programme does not serve on credit and the advance
 * does not cover the meal.
 */
export function applyServe(balance: Balance, priceCents: number, rules: ServeRules): ServeOutcome {
  assertCents(priceCents, 'The price');
  assertCents(balance.advanceCents, 'The advance');
  assertCents(balance.arrearsCents, 'The amount owed');
  const usable = rules.allowAdvance ? balance.advanceCents : 0;
  const applied = Math.min(usable, priceCents);
  const short = priceCents - applied;
  if (short > 0 && !rules.allowArrears) return { ok: false, reason: 'NO_FUNDS', shortCents: short };
  return {
    ok: true,
    appliedAdvanceCents: applied,
    arrearsCents: short,
    next: {
      advanceCents: balance.advanceCents - applied,
      arrearsCents: balance.arrearsCents + short,
    },
  };
}

/**
 * Undo one served meal. The part that came out of the advance goes back to the
 * advance. The part that became money owed is taken off what is owed — and if
 * the guardian has ALREADY PAID that off, the excess is restored as advance,
 * never as a negative amount owed (MP-031, UAT-14).
 */
export function applyServeReversal(
  balance: Balance,
  serving: { appliedAdvanceCents: number; arrearsCents: number },
): { next: Balance; restoredAdvanceCents: number; clearedArrearsCents: number } {
  assertCents(serving.appliedAdvanceCents, 'The advance used');
  assertCents(serving.arrearsCents, 'The amount owed for the meal');
  const cleared = Math.min(balance.arrearsCents, serving.arrearsCents);
  const alreadyPaid = serving.arrearsCents - cleared;
  const restored = serving.appliedAdvanceCents + alreadyPaid;
  return {
    next: {
      advanceCents: balance.advanceCents + restored,
      arrearsCents: balance.arrearsCents - cleared,
    },
    restoredAdvanceCents: restored,
    clearedArrearsCents: cleared,
  };
}

/**
 * Money received for a child: settle what is owed first when asked to, the
 * rest becomes advance (MP-026). Used by opening balances now and by verified
 * payments in step 4.
 */
export function applyReceipt(
  balance: Balance,
  amountCents: number,
  opts: { settleArrearsFirst: boolean },
): { next: Balance; toArrearsCents: number; toAdvanceCents: number } {
  assertCents(amountCents, 'The amount');
  const toArrears = opts.settleArrearsFirst ? Math.min(balance.arrearsCents, amountCents) : 0;
  const toAdvance = amountCents - toArrears;
  return {
    next: {
      advanceCents: balance.advanceCents + toAdvance,
      arrearsCents: balance.arrearsCents - toArrears,
    },
    toArrearsCents: toArrears,
    toAdvanceCents: toAdvance,
  };
}

/** How a member stands before today's meal, for the serving screen. */
export type FundingState = 'COVERED' | 'PART_COVERED' | 'NO_FUNDS';

export function fundingState(balance: Balance, priceCents: number, rules: ServeRules): FundingState {
  const usable = rules.allowAdvance ? balance.advanceCents : 0;
  if (usable >= priceCents) return 'COVERED';
  return usable > 0 ? 'PART_COVERED' : 'NO_FUNDS';
}

/**
 * A verified payment later bounced or was reversed by the bank. Put back what
 * it settled, and take back the advance it gave. If the child has already
 * EATEN that advance, the missing part becomes money owed: the meals were
 * served, and the money that paid for them is gone.
 */
export function applyReceiptReversal(
  balance: Balance,
  allocation: { toAdvanceCents: number; toArrearsCents: number },
): { next: Balance; advanceTakenCents: number; newArrearsCents: number } {
  assertCents(allocation.toAdvanceCents, 'The advance given');
  assertCents(allocation.toArrearsCents, 'The amount settled');
  const taken = Math.min(balance.advanceCents, allocation.toAdvanceCents);
  const alreadyEaten = allocation.toAdvanceCents - taken;
  const added = allocation.toArrearsCents + alreadyEaten;
  return {
    next: {
      advanceCents: balance.advanceCents - taken,
      arrearsCents: balance.arrearsCents + added,
    },
    advanceTakenCents: taken,
    newArrearsCents: added,
  };
}

/**
 * Can [amountCents] leave this child's advance (for a sibling transfer, or to
 * be held for a refund)? Only money actually paid ahead can move: never money
 * owed, and never more than is there.
 */
export function takeFromAdvance(
  balance: Balance,
  amountCents: number,
): { ok: boolean; next: Balance; availableCents: number } {
  assertCents(amountCents, 'The amount');
  // One flat shape (not a tagged union): this project compiles without strict
  // null checks, where a boolean tag does not narrow.
  if (amountCents === 0 || amountCents > balance.advanceCents) {
    return { ok: false, next: balance, availableCents: balance.advanceCents };
  }
  return {
    ok: true,
    next: { advanceCents: balance.advanceCents - amountCents, arrearsCents: balance.arrearsCents },
    availableCents: balance.advanceCents,
  };
}
