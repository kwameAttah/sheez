#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test: the dashboard stat-card DRILL-DOWNS agree
 * with the cards that open them.
 *
 * Every stat card on the dashboard is tappable and opens the detail behind its
 * figure. The whole feature rests on one invariant: **the detail must add up to
 * the number that was tapped.** A sheet that says ₵6,450 under a card that says
 * ₵6,700 is worse than no sheet at all — it makes the owner distrust both. The
 * only way to guarantee it is for the drill-down to run the SAME query as the
 * card (same branch scope, same `isVoided == false`, same local-midnight /
 * Sunday boundaries), which is what this test pins:
 *
 *   - getTodayBreakdown().total/count === getStats().todaySales/todayTransactions
 *   - every breakdown (payment method, order type) re-sums to that same total
 *   - a voided sale is absent from the card AND from the sheet
 *   - getWeekBreakdown().total === getStats().weekSales, and the day rows
 *     re-sum to it; the run is zero-filled Sunday → today
 *   - "same point last week" means exactly that: last week's sales AFTER the
 *     elapsed point are not counted (that is what makes the comparison fair)
 *   - receipt scoping ('all' / 'own' / 'none') changes WHICH receipts come
 *     back and never the store-wide aggregates above them
 *   - the low-stock count and the low-stock list read the same source
 *
 * Timing-agnostic by construction: fixtures are placed relative to the current
 * clock and every expectation is computed by an independent oracle, so the test
 * behaves the same run on a Sunday morning as on a Saturday night.
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never
 * touch production Firestore. Run it through the emulator, which sets that var:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-dashboard-drilldowns.ts'
 */

import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { dashboardService } from '../src/services/dashboard.service.js';
import { reportsService } from '../src/services/reports.service.js';

const TENANT = 'test-dashboard-drilldowns';
const AMA = 'cashier-ama';
const KOJO = 'cashier-kojo';

let pass = 0;
let fail = 0;

function check(name: string, cond: boolean, detail = '') {
  if (cond) {
    pass++;
    console.log(`  ✅ ${name}`);
  } else {
    fail++;
    console.log(`  ❌ ${name} ${detail}`);
  }
}

function eq(name: string, actual: unknown, expected: unknown) {
  check(name, actual === expected, `— expected ${expected}, got ${actual}`);
}

/** Compare money in cents so 0.1 + 0.2 never fails a true assertion. */
function eqMoney(name: string, actualCedis: number, expectedCents: number) {
  eq(name, Math.round(actualCedis * 100), expectedCents);
}

const root = () => getTenantRoot();

// ── Clock anchors — the same boundaries dashboard.service computes ───────────
const now = new Date();
const dayStart = new Date(now);
dayStart.setHours(0, 0, 0, 0);
const weekStart = new Date(dayStart);
weekStart.setDate(weekStart.getDate() - weekStart.getDay()); // Sunday
const elapsed = now.getTime() - weekStart.getTime();
const prevStart = new Date(weekStart.getTime() - 7 * 86400_000);
const prevEnd = new Date(prevStart.getTime() + elapsed); // "same point last week"

const minsAgo = (m: number) => new Date(now.getTime() - m * 60_000);

// Earlier this week but before today. Only exists when today isn't Sunday —
// on a Sunday the week began at today's midnight and there is no "earlier".
const earlierThisWeek =
  dayStart.getTime() > weekStart.getTime()
    ? new Date((weekStart.getTime() + dayStart.getTime()) / 2)
    : null;

// Last week, inside the compared slice, and last week AFTER it. The second one
// is the trap: a naive "previous week" query would sweep it in and make every
// Monday look like a collapse.
const lastWeekInSlice = new Date(prevStart.getTime() + elapsed / 2);
const lastWeekAfterSlice = new Date(
  prevEnd.getTime() + (weekStart.getTime() - prevEnd.getTime()) / 2
);

// ── Fixture amounts (cents) ─────────────────────────────────────────────────
const A_CENTS = 4000; // today, cash, dine-in, Ama
const B_CENTS = 1550; // today, momo, take-away, Kojo
const C_CENTS = 900; // today, cash, take-away, Ama
const VOID_CENTS = 9900; // today, VOIDED — must never be counted
const EARLIER_CENTS = 2500; // earlier this week (skipped on a Sunday)
const IN_SLICE_CENTS = 5000; // last week, before the same point
const AFTER_SLICE_CENTS = 100_000; // last week, after it — loud if it leaks

const TODAY_CENTS = A_CENTS + B_CENTS + C_CENTS;
const TODAY_COUNT = 3;
const WEEK_CENTS = TODAY_CENTS + (earlierThisWeek ? EARLIER_CENTS : 0);
const WEEK_COUNT = TODAY_COUNT + (earlierThisWeek ? 1 : 0);

let seq = 0;
async function seedSale(o: {
  at: Date;
  cents: number;
  method?: string;
  type?: string;
  voided?: boolean;
  userId?: string;
  userName?: string;
}) {
  seq++;
  await root()
    .collection('sales')
    .doc(`sale-${seq}`)
    .set({
      receiptNumber: `RCP-${String(seq).padStart(4, '0')}`,
      subtotalCents: o.cents,
      discountCents: 0,
      taxCents: 0,
      totalCents: o.cents,
      paymentMethod: o.method ?? 'CASH',
      orderType: o.type ?? 'DINE_IN',
      paymentStatus: 'COMPLETED',
      isVoided: o.voided ?? false,
      userId: o.userId ?? AMA,
      userName: o.userId === KOJO ? 'Kojo' : 'Ama',
      customerId: null,
      sessionId: null,
      createdAt: Timestamp.fromDate(o.at),
      updatedAt: Timestamp.fromDate(o.at),
    });
}

async function seedFixtures() {
  await root().collection('settings').doc('store').set({
    taxEnabled: false,
    taxRate: 0,
    currency: 'GHS',
    stockTrackingEnabled: true,
    updatedAt: FieldValue.serverTimestamp(),
  });

  // Today — three live sales and one void.
  await seedSale({ at: minsAgo(90), cents: A_CENTS, method: 'CASH', type: 'DINE_IN', userId: AMA });
  await seedSale({
    at: minsAgo(60),
    cents: B_CENTS,
    method: 'MOBILE_MONEY',
    type: 'TAKE_AWAY',
    userId: KOJO,
  });
  await seedSale({ at: minsAgo(20), cents: C_CENTS, method: 'CASH', type: 'TAKE_AWAY', userId: AMA });
  await seedSale({ at: minsAgo(45), cents: VOID_CENTS, method: 'CASH', voided: true, userId: AMA });

  if (earlierThisWeek) {
    await seedSale({ at: earlierThisWeek, cents: EARLIER_CENTS, method: 'CARD' });
  }
  await seedSale({ at: lastWeekInSlice, cents: IN_SLICE_CENTS });
  await seedSale({ at: lastWeekAfterSlice, cents: AFTER_SLICE_CENTS });

  // Two products below their minimum, plus the low-stock markers the
  // onProductWritten trigger would maintain (triggers don't run here).
  const lowStock = [
    { id: 'prod-rice', name: 'Rice', quantity: 1, minStock: 10 }, // deficit 9
    { id: 'prod-oil', name: 'Cooking oil', quantity: 4, minStock: 6 }, // deficit 2
  ];
  for (const p of lowStock) {
    await root()
      .collection('products')
      .doc(p.id)
      .set({
        name: p.name,
        sku: p.id.toUpperCase(),
        isActive: true,
        quantity: p.quantity,
        minStock: p.minStock,
        trackStock: true,
        sellingPriceCents: 1000,
        costPriceCents: 500,
        categoryId: null,
        categoryName: null,
        categoryColor: null,
        createdAt: FieldValue.serverTimestamp(),
      });
    await root()
      .collection('aggregates')
      .doc('low_stock_items')
      .collection('items')
      .doc(p.id)
      .set({
        productId: p.id,
        name: p.name,
        sku: p.id.toUpperCase(),
        quantity: p.quantity,
        minStock: p.minStock,
        deficit: p.minStock - p.quantity,
        categoryId: null,
        categoryName: null,
        updatedAt: FieldValue.serverTimestamp(),
      });
  }
}

const sumCents = (slices: Array<{ total: number }>) =>
  slices.reduce((n, s) => n + Math.round(s.total * 100), 0);

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`Using Firestore emulator at ${process.env.FIRESTORE_EMULATOR_HOST}`);
  console.log(
    `Clock: ${now.toISOString()} (day ${now.getDay()} of the week; ` +
      `${earlierThisWeek ? 'has' : 'no'} earlier-this-week fixture)`
  );

  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, async () => {
    await seedFixtures();

    const stats = await dashboardService.getStats();

    console.log("\n== Today's sales / Transactions: the sheet equals the card ==");
    {
      const d = await dashboardService.getTodayBreakdown({ receipts: 'all' });

      eqMoney('the card says the seeded day total', stats.todaySales, TODAY_CENTS);
      eqMoney('the sheet says the same total', d.total, TODAY_CENTS);
      eq('the card and the sheet agree on the count', stats.todayTransactions, d.count);
      eq('the voided sale is in neither', d.count, TODAY_COUNT);
      eqMoney('the average is the total over the count', d.average, Math.round(TODAY_CENTS / TODAY_COUNT));

      eq('payment slices re-sum to the total', sumCents(d.byPaymentMethod), TODAY_CENTS);
      eq(
        'payment slice counts re-sum to the count',
        d.byPaymentMethod.reduce((n, s) => n + s.count, 0),
        TODAY_COUNT
      );
      eq('order-type slices re-sum to the total', sumCents(d.byOrderType), TODAY_CENTS);

      const cash = d.byPaymentMethod.find((s) => s.key === 'CASH');
      const momo = d.byPaymentMethod.find((s) => s.key === 'MOBILE_MONEY');
      eqMoney('cash is the two cash sales', cash?.total ?? -1, A_CENTS + C_CENTS);
      eq('cash counts two sales', cash?.count, 2);
      eqMoney('mobile money is the one momo sale', momo?.total ?? -1, B_CENTS);
      check('slices are biggest first', d.byPaymentMethod[0]?.key === 'CASH');

      const takeAway = d.byOrderType.find((s) => s.key === 'TAKE_AWAY');
      eqMoney('take-away is its two sales', takeAway?.total ?? -1, B_CENTS + C_CENTS);
    }

    console.log('\n== Receipt scoping: whose sales are listed, never which totals ==');
    {
      const all = await dashboardService.getTodayBreakdown({ receipts: 'all' });
      eq('a manager sees every receipt of the day', all.receipts.length, TODAY_COUNT);
      eq('receiptCount matches what is in scope', all.receiptCount, TODAY_COUNT);
      check(
        'receipts are newest first',
        all.receipts[0].createdAt.getTime() >= all.receipts[1].createdAt.getTime() &&
          all.receipts[1].createdAt.getTime() >= all.receipts[2].createdAt.getTime()
      );
      check('a receipt carries what the row shows', all.receipts[0].receiptNumber.startsWith('RCP-'));
      check('no voided sale is listed', !all.receipts.some((r) => Math.round(r.total * 100) === VOID_CENTS));

      const own = await dashboardService.getTodayBreakdown({ receipts: 'own', userId: AMA });
      eq("a cashier sees only their own receipts", own.receipts.length, 2);
      check('…and they really are theirs', own.receipts.every((r) => r.cashier === 'Ama'));
      eqMoney('…while the store-wide total is unchanged', own.total, TODAY_CENTS);
      eq('…and so is the store-wide count', own.count, TODAY_COUNT);

      const none = await dashboardService.getTodayBreakdown({ receipts: 'none' });
      eq('without sales.view no receipts come back at all', none.receipts.length, 0);
      eq('…and receiptCount admits to nothing either', none.receiptCount, 0);
      eqMoney('…but the figure behind the card still resolves', none.total, TODAY_CENTS);
      eq('…and its breakdown too', sumCents(none.byPaymentMethod), TODAY_CENTS);

      const paged = await dashboardService.getTodayBreakdown({ receipts: 'all', limit: 1 });
      eq('a limit pages the list', paged.receipts.length, 1);
      eq('…and receiptCount still reports the whole day, for the "+N more" line', paged.receiptCount, TODAY_COUNT);
    }

    console.log('\n== This week: day rows re-sum to the card, Sunday → today ==');
    {
      const w = await dashboardService.getWeekBreakdown();

      eqMoney('the card says the seeded week total', stats.weekSales, WEEK_CENTS);
      eqMoney('the sheet says the same total', w.total, WEEK_CENTS);
      eq('…and the same count', w.count, WEEK_COUNT);
      eq('the day rows re-sum to the week', sumCents(w.days), WEEK_CENTS);
      eq(
        'the day counts re-sum too',
        w.days.reduce((n, d) => n + d.count, 0),
        WEEK_COUNT
      );

      eq('the run covers Sunday → today inclusive', w.days.length, now.getDay() + 1);
      const today = w.days[w.days.length - 1];
      eqMoney("the last row is today's takings", today.total, TODAY_CENTS);
      eq('…with today’s transaction count', today.count, TODAY_COUNT);
      check(
        'quiet days are zero-filled, not dropped',
        w.days.every((d) => typeof d.total === 'number')
      );
      eq('payment slices re-sum to the week', sumCents(w.byPaymentMethod), WEEK_CENTS);

      eqMoney('"last week" is the same elapsed slice only', w.previousTotal, IN_SLICE_CENTS);
      eq('…so only that one sale is counted', w.previousCount, 1);
      check(
        'the big sale from later in last week never leaks in',
        Math.round(w.previousTotal * 100) !== IN_SLICE_CENTS + AFTER_SLICE_CENTS
      );
    }

    console.log('\n== Low stock: the count and the list read the same source ==');
    {
      const items = await reportsService.lowStock();
      eq('the card counts the low-stock products', stats.lowStockCount, 2);
      eq('the sheet lists exactly those', items.length, stats.lowStockCount);
      eq('worst shortfall first', items[0].name, 'Rice');
      eq('…and its deficit is real', items[0].deficit, 9);
      check('a row carries what it needs to be actionable', items[0].quantity === 1 && items[0].minStock === 10);
    }
  });

  // Best-effort cleanup.
  for (const col of ['sales', 'products', 'settings']) {
    const docs = await appDb().collection(`tenants/${TENANT}/${col}`).get();
    await Promise.all(docs.docs.map((d) => d.ref.delete().catch(() => {})));
  }
  const markers = await appDb()
    .collection(`tenants/${TENANT}/aggregates/low_stock_items/items`)
    .get();
  await Promise.all(markers.docs.map((d) => d.ref.delete().catch(() => {})));

  console.log(`\n${fail === 0 ? '✅' : '❌'} ${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
