import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';
import { mealCompanyService } from './meal-company.service.js';
import { mealServingService, todayInAccra } from './meal-serving.service.js';

/**
 * Meal programmes, step 7: the programme dashboard (PRD section 10; finance
 * review MIS-001 to MIS-008).
 *
 * Read-only, and worked out from the programme records each time it is asked
 * for: no rollup to drift, nothing written. Orders, meals served, amount
 * billed, money received and revenue earned are DIFFERENT numbers and are never
 * added together or shown under one label:
 *
 *   received  money in, by the day it was paid (verified receipts, company payments)
 *   earned    meals actually handed over, at the price of their day
 *   billed    what statements say a company owes (company programmes only)
 *   held      money paid ahead and not yet eaten: owed back, not income
 *   owed      meals eaten and not yet paid for
 *
 * Every read is single-field. It reads whole programme collections, which is
 * right for hundreds of members; revisit before tens of thousands.
 */

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const root = () => getTenantRoot();
const sum = (xs: number[]) => xs.reduce((n, x) => n + x, 0);

export const mealDashboardService = {
  async get(input: { date?: string; from?: string; to?: string } = {}) {
    const today = todayInAccra();
    const date = input.date ?? today;
    const to = input.to ?? date;
    const from = input.from ?? `${to.slice(0, 8)}01`;
    if (![date, from, to].every((d) => DATE.test(d)) || to < from) throw new AppError(400, 'Choose a valid period');
    if ((Date.parse(to) - Date.parse(from)) / 86_400_000 > 370) throw new AppError(400, 'Choose a period of a year or less');
    const inPeriod = (d: string | undefined) => !!d && d >= from && d <= to;

    const [progSnap, receiptSnap, claimSnap, refundSnap, transferSnap, disputeSnap] = await Promise.all([
      root().collection('mp_programmes').get(),
      root().collection('mp_receipts').get(),
      root().collection('mp_claims').get(),
      root().collection('mp_refunds').get(),
      root().collection('mp_transfers').get(),
      root().collection('mp_company_disputes').get(),
    ]);
    const live = progSnap.docs.filter((d) => (d.data() as any).status !== 'DRAFT');

    const programmes = [];
    for (const doc of live) {
      const p = doc.data() as any;
      const company = p.payer === 'INSTITUTION';
      const [servingSnap, balanceSnap] = await Promise.all([
        root().collection('mp_servings').where('programmeId', '==', doc.id).get(),
        root().collection('mp_balances').where('programmeId', '==', doc.id).get(),
      ]);
      const served = servingSnap.docs.map((d) => d.data() as any).filter((s) => s.status === 'ACTIVE' && inPeriod(s.date));

      // The day: the four states the finance review keeps apart (MP-016).
      const slots = [];
      if (p.status === 'ACTIVE') {
        for (const s of p.slots ?? []) {
          try {
            const r = await mealServingService.register(doc.id, date, s.id);
            slots.push({ slotId: s.id, name: s.name as string, ...r.totals });
          } catch {
            // No price on that day: the slot is simply not served.
          }
        }
      }

      let companyPart = null;
      if (company) {
        const acc = await mealCompanyService.account(doc.id, { today });
        const orderSnap = await root().collection('mp_orders').where('programmeId', '==', doc.id).get();
        companyPart = {
          orderedMeals: orderSnap.docs.map((d) => d.data() as any).filter((o) => o.status === 'ORDERED' && inPeriod(o.date)).length,
          billedCents: sum(acc.statements.filter((s) => s.status === 'ISSUED' && inPeriod(s.issuedDate)).map((s) => s.totalCents)),
          receivedCents: sum(acc.payments.filter((x) => x.status !== 'REVERSED' && inPeriod(x.receivedDate)).map((x) => x.amountCents)),
          outstandingCents: acc.outstandingCents,
          onAccountCents: acc.onAccountCents,
          aged: acc.aged,
        };
      }

      programmes.push({
        id: doc.id,
        name: p.name as string,
        institutionName: (p.institutionName as string) ?? '',
        status: p.status as string,
        billedTo: company ? ('COMPANY' as const) : ('GUARDIANS' as const),
        today: { date, slots },
        period: {
          mealsServed: served.length,
          earnedCents: sum(served.map((s) => Number(s.priceCents ?? 0))),
          servedOnCreditCents: sum(served.map((s) => Number(s.arrearsCents ?? 0))),
        },
        // As things stand now, not for the period: a balance is a position.
        heldCents: company ? 0 : sum(balanceSnap.docs.map((d) => Number((d.data() as any).advanceCents ?? 0))),
        owedCents: company ? 0 : sum(balanceSnap.docs.map((d) => Number((d.data() as any).arrearsCents ?? 0))),
        refundsHeldCents: company ? 0 : sum(balanceSnap.docs.map((d) => Number((d.data() as any).refundHeldCents ?? 0))),
        company: companyPart,
      });
    }

    const receipts = receiptSnap.docs.map((d) => d.data() as any);
    const posted = receipts.filter((r) => r.status === 'POSTED' && inPeriod(r.paidOn));
    const claims = claimSnap.docs.map((d) => d.data() as any);
    const refunds = refundSnap.docs.map((d) => d.data() as any);
    const guardian = programmes.filter((x) => x.billedTo === 'GUARDIANS');
    const companies = programmes.filter((x) => x.company);

    return {
      date,
      from,
      to,
      programmes,
      guardians: {
        receivedCents: sum(posted.map((r) => Number(r.amountCents ?? 0))),
        receipts: posted.length,
        earnedCents: sum(guardian.map((x) => x.period.earnedCents)),
        heldCents: sum(guardian.map((x) => x.heldCents)),
        owedCents: sum(guardian.map((x) => x.owedCents)),
        refundsHeldCents: sum(guardian.map((x) => x.refundsHeldCents)),
      },
      companies: {
        orderedMeals: sum(companies.map((x) => x.company!.orderedMeals)),
        collectedMeals: sum(companies.map((x) => x.period.mealsServed)),
        earnedCents: sum(companies.map((x) => x.period.earnedCents)),
        billedCents: sum(companies.map((x) => x.company!.billedCents)),
        receivedCents: sum(companies.map((x) => x.company!.receivedCents)),
        outstandingCents: sum(companies.map((x) => x.company!.outstandingCents)),
      },
      // What is waiting on a person.
      controls: {
        slipsWaiting: claims.filter((c) => c.status === 'RECEIVED' || c.status === 'NEEDS_REVIEW').length,
        slipsNeedingReview: claims.filter((c) => c.status === 'NEEDS_REVIEW').length,
        refundsAwaitingApproval: refunds.filter((r) => r.status === 'REQUESTED').length,
        refundsAwaitingPayment: refunds.filter((r) => r.status === 'APPROVED').length,
        transfersAwaitingApproval: transferSnap.docs.filter((d) => (d.data() as any).status === 'REQUESTED').length,
        disputesOpen: disputeSnap.docs.filter((d) => (d.data() as any).status === 'OPEN').length,
      },
    };
  },
};
