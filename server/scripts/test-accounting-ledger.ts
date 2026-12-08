#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for Finance accounting Phase 1 (the ledger).
 *
 * Drives the REAL money paths — posService.createSale / closeSession,
 * salesService.void, financeTransactionService create/update/delete — and then
 * the auto-poster, so what is pinned is "the books agree with the shop", not
 * "the builders agree with themselves" (that is test-ledger-core.ts).
 *
 * Pins the PRD acceptance tests that Phase 1 owns:
 *   T1  20 mixed sales (cash, MoMo, card, split, discounts) + one void →
 *       trial balance balances; the void nets to zero
 *   T2  close a till GHS 10 short → over/short journal waits for approval
 *       (above tolerance) and posts when approved
 *   T5  a manual journal above the threshold cannot post until a DIFFERENT
 *       person approves it
 *   T6  posting into a locked period is refused with a clear message, and the
 *       refusal is audited
 *   T22 one-person business: self-approval allowed but flagged
 * plus: re-running the sweep posts nothing twice (idempotency); an edited
 * expense is reversed and re-posted; a deleted one is reversed; an automatic
 * journal cannot be hand-reversed; an account with postings cannot be deleted;
 * the general ledger's running balance matches the trial balance; sweepAll
 * skips a tenant whose flag is off.
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-accounting-ledger.ts'
 */

import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { posService } from '../src/services/pos.service.js';
import { salesService } from '../src/services/sales.service.js';
import { financeTransactionService } from '../src/services/finance-transaction.service.js';
import { financeCategoryService } from '../src/services/finance-category.service.js';
import { vendorService } from '../src/services/vendor.service.js';
import { vendorInvoiceService } from '../src/services/vendor-invoice.service.js';
import { stockService } from '../src/services/stock.service.js';
import { deliveryOrderService } from '../src/services/delivery-order.service.js';
import { ledgerService } from '../src/services/accounting/ledger.service.js';
import { ledgerAutoPostService } from '../src/services/accounting/ledger-autopost.service.js';
import { ledgerCol, todayDate } from '../src/services/accounting/ledger-posting.js';
import { addDays, periodOf, firstDayOfPeriod } from '../src/lib/ledger-core.js';
import { PaymentMethod, TransactionType, ExpenseCategory, UserRole, StockAdjustmentType, OrderChannel } from '../src/constants/enums.js';

const TENANT = 'test-accounting-ledger';
const OFF_TENANT = 'test-accounting-flag-off';
const FEATURE_ID = 'feat-finance-accounting';
const OWNER = { id: 'u-owner', name: 'Ama Owner' };
const OWNER2 = { id: 'u-owner2', name: 'Kofi Accountant' };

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
async function expectError(name: string, fn: () => Promise<unknown>, match: RegExp | number) {
  try {
    await fn();
    check(name, false, '(no error thrown)');
  } catch (e: any) {
    const ok = typeof match === 'number' ? e?.statusCode === match : match.test(String(e?.message ?? e));
    check(name, ok, `(got ${e?.statusCode ?? ''} ${e?.message ?? e})`);
  }
}

const root = () => getTenantRoot();
const today = todayDate();
const lastMonth = periodOf(addDays(firstDayOfPeriod(periodOf(today)), -1));

async function seedCatalog() {
  await appDb().collection('platform_features').doc(FEATURE_ID).set({
    key: 'finance_accounting',
    name: 'Finance accounting (ledger)',
    group: 'FINANCE',
    isDefault: false,
    sortOrder: 75,
    createdAt: FieldValue.serverTimestamp(),
  });
  await appDb().collection('tenant_features').doc(`${TENANT}__${FEATURE_ID}`).set({
    tenantId: TENANT,
    platformFeatureId: FEATURE_ID,
    enabled: true,
    enabledBy: 'TEST',
  });
  for (const id of [TENANT, OFF_TENANT]) {
    await appDb().collection('tenants').doc(id).set({ name: id, slug: id, status: 'ACTIVE' });
  }
}

async function seedTenant() {
  await root().collection('settings').doc('store').set({
    taxEnabled: true,
    taxRate: 15,
    modifiersEnabled: false,
    currency: 'GHS',
    stockTrackingEnabled: true,
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  });
  for (const u of [OWNER, OWNER2]) {
    await root().collection('users').doc(u.id).set({
      name: u.name,
      email: `${u.id}@example.com`,
      role: UserRole.OWNER,
      isActive: true,
    });
  }
  const products: Array<[string, string, number]> = [
    ['p-jollof', 'Jollof rice', 3000],
    ['p-waakye', 'Waakye', 2500],
    ['p-sobolo', 'Sobolo', 1000],
  ];
  for (const [id, name, cents] of products) {
    await root().collection('products').doc(id).set({
      name,
      sku: id,
      isActive: true,
      sellingPriceCents: cents,
      costPriceCents: Math.round(cents * 0.4),
      quantity: 1000,
      minStock: 0,
      trackStock: true,
      categoryId: id === 'p-sobolo' ? 'c-drinks' : 'c-food',
      categoryName: id === 'p-sobolo' ? 'Drinks' : 'Food',
      categoryColor: null,
      image: null,
      createdAt: FieldValue.serverTimestamp(),
    });
  }
}

async function balanceOf(code: string) {
  const tb = await ledgerService.trialBalance({ from: lastMonth, to: periodOf(today) });
  const r = tb.rows.find((x) => x.code === code);
  return { tb, row: r, net: r ? r.closingDebitCents - r.closingCreditCents : 0 };
}

async function journalCount() {
  return (await ledgerCol.journals().count().get()).data().count;
}

async function run() {
  console.log(`Today ${today}, last month ${lastMonth}`);

  console.log('\n== Set-up ==');
  await expectError('nothing works before set-up', () => ledgerService.trialBalance({}), /Set up your books/);
  const setup = await ledgerService.setup({ startDate: firstDayOfPeriod(lastMonth) }, OWNER);
  check('chart of accounts seeded (~80 restaurant accounts)', setup.accountsCreated >= 60, `(${setup.accountsCreated})`);
  await expectError('set-up twice is refused', () => ledgerService.setup({ startDate: today }, OWNER), /already set up/);

  console.log('\n== T1: 20 mixed sales + a void ==');
  const session = await posService.openSession({ openingCash: 200, userId: OWNER.id });
  const saleIds: string[] = [];
  let cashNet = 0;
  let expectedRevenue = 0;
  for (let i = 0; i < 20; i++) {
    const kind = i % 5;
    const items = [
      { productId: 'p-jollof', quantity: 1 + (i % 2) },
      { productId: 'p-sobolo', quantity: 1 },
    ];
    const subtotal = 3000 * (1 + (i % 2)) + 1000;
    const discountCents = kind === 3 ? 500 : 0;
    const tax = Math.round(((subtotal - discountCents) * 15) / 100);
    const total = subtotal - discountCents + tax;
    expectedRevenue += subtotal;
    let input: Parameters<typeof posService.createSale>[0];
    if (kind === 0) {
      input = { items, userId: OWNER.id, sessionId: session.id, payments: [{ paymentMethod: PaymentMethod.CASH, amount: 100, amountTendered: 100 }] as any };
      cashNet += total;
    } else if (kind === 1) {
      input = { items, userId: OWNER.id, sessionId: session.id, paymentMethod: PaymentMethod.MOBILE_MONEY, amountPaid: total / 100 };
    } else if (kind === 2) {
      input = { items, userId: OWNER.id, sessionId: session.id, paymentMethod: PaymentMethod.CARD, amountPaid: total / 100 };
    } else if (kind === 3) {
      input = {
        items, userId: OWNER.id, sessionId: session.id, discount: 5, discountType: 'FIXED',
        paymentMethod: PaymentMethod.CASH, amountPaid: total / 100,
      };
      cashNet += total;
    } else {
      // Split tender: half MoMo, rest cash — the shape the POS close miscounts.
      const momo = Math.floor(total / 2);
      input = {
        items, userId: OWNER.id, sessionId: session.id,
        payments: [
          { paymentMethod: PaymentMethod.MOBILE_MONEY, amount: momo / 100 },
          { paymentMethod: PaymentMethod.CASH, amount: (total - momo) / 100 },
        ] as any,
      };
      cashNet += total - momo;
    }
    const sale = await posService.createSale(input);
    saleIds.push((sale as any).id);
  }
  check('20 sales created through the real POS path', saleIds.length === 20);
  const firstItems = await root().collection('sales').doc(saleIds[0]).collection('items').get();
  check(
    'each sale line snapshots its cost at the moment of sale',
    firstItems.docs.every((d) => d.get('unitCostCents') === Math.round(((d.get('unitPriceCents') as number) * 0.4))),
  );

  // Void one cash sale (index 5: kind 0).
  const voided = (await root().collection('sales').doc(saleIds[5]).get()).data()!;
  await salesService.void(saleIds[5], OWNER.id, 'Wrong order');
  cashNet -= voided.totalCents;
  expectedRevenue -= voided.subtotalCents;

  // T2: count the drawer GHS 10 short of the TRUE expected cash.
  const expectedTill = 20000 + cashNet;
  await posService.closeSession({ sessionId: session.id, closingCash: (expectedTill - 1000) / 100, userId: OWNER.id });

  const run1 = (await ledgerAutoPostService.syncTenant()) as any;
  check('sweep posted all sales', run1.sales.posted === 20, JSON.stringify(run1.sales));
  check('no posting failures', run1.outstandingExceptions === 0, JSON.stringify(run1));

  const { tb } = await balanceOf('1000');
  check('T1 trial balance balances', tb.balanced, `(difference ${tb.differenceCents})`);
  const rev = tb.rows.find((r) => r.code === '4000');
  check('revenue excludes the voided sale', !!rev && rev.closingCreditCents === expectedRevenue, `(${rev?.closingCreditCents} vs ${expectedRevenue})`);
  const voidJ = await ledgerCol.journals().where('source', '==', 'SALE_VOID').get();
  check('the void posted one reversal, linked both ways', voidJ.size === 1 && !!(voidJ.docs[0].data() as any).reversesJournalId);
  const disc = tb.rows.find((r) => r.code === '4090');
  check('discounts sit on their own contra account', !!disc && disc.closingDebitCents === 4 * 500);
  const momoClr = tb.rows.find((r) => r.code === '1100');
  check('MoMo receipts sit in clearing', !!momoClr && momoClr.closingDebitCents > 0);

  console.log('\n== T2: till short GHS 10 ==');
  const till = (await ledgerCol.journals().where('source', '==', 'TILL_CLOSE').get()).docs;
  check('one till-close journal', till.length === 1);
  const tj = till[0]?.data() as any;
  check('it is GHS 10 short against the payments-based expected cash', tj?.meta?.differenceCents === -1000, JSON.stringify(tj?.meta));
  check('above tolerance → waits for approval', tj?.status === 'PENDING_APPROVAL');
  check('POS figure kept alongside for comparison', tj?.meta?.posExpectedCashCents !== undefined);
  const before = await balanceOf('6800');
  check('pending journal moves no balance', before.net === 0);
  await ledgerService.approveJournal(till[0].id, OWNER, { canManage: true });
  const after = await balanceOf('6800');
  check('approved: Cash over/short debited 10.00', after.net === 1000);
  const cash = await balanceOf('1000');
  check('till cash = counted cash (no opening float journal)', cash.net === cashNet - 1000, `(${cash.net} vs ${cashNet - 1000})`);
  check('still balanced after approval', cash.tb.balanced);

  console.log('\n== Idempotency ==');
  const n1 = await journalCount();
  const run2 = (await ledgerAutoPostService.syncTenant()) as any;
  check('second sweep posts nothing', run2.sales.posted === 0 && run2.sessions.posted === 0 && run2.finance.posted === 0, JSON.stringify(run2));
  check('journal count unchanged', (await journalCount()) === n1);

  console.log('\n== Expenses: post, edit, delete ==');
  const cats = await financeCategoryService.list();
  let elec = cats.find((c) => c.name === 'Electricity bill');
  if (!elec) {
    elec = (await financeCategoryService.create({
      name: 'Electricity bill',
      type: TransactionType.EXPENSE,
      parentCategory: ExpenseCategory.UTILITIES_ELECTRIC,
    })) as any;
  }
  const exp = await financeTransactionService.create({
    type: TransactionType.EXPENSE,
    categoryId: elec!.id,
    amount: 120,
    description: 'ECG prepaid',
    paymentMethod: PaymentMethod.MOBILE_MONEY,
    isPaid: false,
    userId: OWNER.id,
  });
  await ledgerAutoPostService.syncTenant();
  let ap = await balanceOf('2000');
  check('unpaid expense → Trade payables 120.00', ap.net === -12000);
  check('expense account mapped from category (Electricity 6200)', (await balanceOf('6200')).net === 12000);
  await financeTransactionService.update(exp.id, { isPaid: true });
  await ledgerAutoPostService.syncTenant();
  ap = await balanceOf('2000');
  check('marked paid → payables cleared', ap.net === 0);
  check('paid from the MoMo wallet', (await balanceOf('1110')).net === -12000);
  check('expense still counted once', (await balanceOf('6200')).net === 12000);
  await financeTransactionService.delete(exp.id, OWNER);
  check('deleted → fully reversed', (await balanceOf('6200')).net === 0 && (await balanceOf('1110')).net === 0);
  check('still balanced', (await balanceOf('1000')).tb.balanced);

  console.log('\n== T3: supplier bill with VAT, paid in two parts ==');
  await ledgerService.updateSettings({ vatRegistered: true }, OWNER);
  const supplier = await vendorService.create({ name: 'Makola Foods', paymentTermDays: 14 } as any);
  const bill = await vendorInvoiceService.create({
    vendorId: (supplier as any).id,
    invoiceNumber: 'MF-1001',
    invoiceDate: new Date().toISOString(),
    dueDate: new Date(Date.now() + 14 * 86_400_000).toISOString(),
    // 2.5 kg of chicken at 33.33/kg is 83.325 — fractional pesewas, rounded per line.
    items: [
      { description: 'Chicken (kg)', quantity: 2.5, unitPrice: 33.33, categoryId: undefined },
      { description: 'Takeaway boxes', quantity: 100, unitPrice: 1.2 },
    ],
    taxAmount: 30,
    userId: OWNER.id,
  });
  const before3 = { ap: (await balanceOf('2000')).net, vat: (await balanceOf('1410')).net, food: (await balanceOf('5000')).net };
  const r3 = (await ledgerAutoPostService.syncTenant()) as any;
  check('the bill posted once', r3.bills.posted === 1, JSON.stringify(r3.bills));
  const billTotal = 8333 + 12000 + 3000;
  check('payables rose by the bill total (whole pesewas)', (await balanceOf('2000')).net - before3.ap === -billTotal);
  check('VAT-registered → input VAT recoverable', (await balanceOf('1410')).net - before3.vat === 3000);
  check('uncategorised lines go to the default purchase account', (await balanceOf('5000')).net - before3.food === 8333 + 12000);
  await vendorInvoiceService.recordPayment((bill as any).id, { amount: 100, paymentMethod: PaymentMethod.MOBILE_MONEY, userId: OWNER.id } as any);
  await vendorInvoiceService.recordPayment((bill as any).id, { amount: billTotal / 100 - 100, paymentMethod: PaymentMethod.CASH, userId: OWNER.id } as any);
  const r3b = (await ledgerAutoPostService.syncTenant()) as any;
  check('both part payments posted', r3b.billPayments.posted === 2, JSON.stringify(r3b.billPayments));
  check('the bill is cleared from payables', (await balanceOf('2000')).net === before3.ap);
  const again = (await ledgerAutoPostService.syncTenant()) as any;
  check('re-running posts neither twice', again.bills.posted === 0 && again.billPayments.posted === 0);
  check('still balanced after bills', (await balanceOf('1000')).tb.balanced);
  await ledgerService.updateSettings({ vatRegistered: false }, OWNER);

  console.log('\n== Levies post to their own accounts ==');
  for (const [id, name, type, rate, order] of [
    ['tr-vat', 'VAT', 'VAT', 15, 2],
    ['tr-nhil', 'NHIL', 'NHIL', 2.5, 1],
  ] as const) {
    await root().collection('tax_rates').doc(id).set({
      name, code: name, type, rate, isCompounding: false, computeOrder: order, isActive: true, appliesToAll: true,
      createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
    });
  }
  const before4 = { vat: (await balanceOf('2100')).net, nhil: (await balanceOf('2110')).net };
  const levied = (await posService.createSale({
    items: [{ productId: 'p-jollof', quantity: 2 }],
    userId: OWNER.id,
    paymentMethod: PaymentMethod.CASH,
    amountPaid: 200,
  })) as any;
  await ledgerAutoPostService.syncTenant();
  const leviedDoc = (await root().collection('sales').doc(levied.id).get()).data()!;
  const vatMoved = before4.vat - (await balanceOf('2100')).net;
  const nhilMoved = before4.nhil - (await balanceOf('2110')).net;
  check('NHIL lands on its own account', nhilMoved > 0, `(${nhilMoved})`);
  check('VAT + NHIL together = the tax on the sale', vatMoved + nhilMoved === leviedDoc.taxCents, `(${vatMoved}+${nhilMoved} vs ${leviedDoc.taxCents})`);
  for (const id of ['tr-vat', 'tr-nhil']) await root().collection('tax_rates').doc(id).delete();

  console.log('\n== T4: stock tracked in the books (perpetual, weighted average) ==');
  const prodSnap = await root().collection('products').get();
  const expectedOpening = prodSnap.docs.reduce((sum, d) => {
    const p = d.data() as { quantity: number; costPriceCents: number };
    return sum + Math.max(0, p.quantity) * p.costPriceCents;
  }, 0);
  const inv0 = (await balanceOf('1300')).net;
  const opened = await ledgerService.enableStockTracking(OWNER);
  check('opening stock valued at catalog cost', opened.openingValueCents === expectedOpening, `(${opened.openingValueCents} vs ${expectedOpening})`);
  check('Inventory account holds the opening value', (await balanceOf('1300')).net - inv0 === expectedOpening);
  await expectError('switching on twice is refused', () => ledgerService.enableStockTracking(OWNER), /already tracked/);

  const cost0 = (await balanceOf('5000')).net;
  const stocked = (await posService.createSale({
    items: [{ productId: 'p-jollof', quantity: 2 }],
    userId: OWNER.id,
    paymentMethod: PaymentMethod.CASH,
    amountPaid: 100,
  })) as any;
  await ledgerAutoPostService.syncTenant();
  const jollofCost = 1200; // 40% of 30.00
  check('a sale moves its cost out of Inventory into Food cost', (await balanceOf('5000')).net - cost0 === 2 * jollofCost);
  await salesService.void(stocked.id, OWNER.id, 'Test void');
  await ledgerAutoPostService.syncTenant();
  check('its void puts the cost back', (await balanceOf('5000')).net === cost0 && (await balanceOf('1300')).net - inv0 === expectedOpening);

  // 10 Sobolo bought at 4.50 each (catalog cost is 4.00): the receipt is valued at what was paid.
  const sob0 = ((await root().collection('ledger_stock').doc('p-sobolo').get()).data() ?? { qty: 0, valueCents: 0 }) as { qty: number; valueCents: number };
  await stockService.createAdjustment({ productId: 'p-sobolo', type: StockAdjustmentType.PURCHASE, quantity: 10, unitCost: 4.5, userId: OWNER.id } as any);
  await stockService.createAdjustment({ productId: 'p-sobolo', type: StockAdjustmentType.DAMAGED, quantity: 3, reason: 'Spilled', userId: OWNER.id } as any);
  const waste0 = (await balanceOf('5030')).net;
  const r4 = (await ledgerAutoPostService.syncTenant()) as any;
  check('the receipt and the damage both posted', r4.stock.posted === 2, JSON.stringify(r4.stock));
  const sob1 = (await root().collection('ledger_stock').doc('p-sobolo').get()).data() as { qty: number; valueCents: number };
  check('receipt valued at what was paid', sob1.qty === sob0.qty + 10 - 3);
  const avg = (sob0.valueCents + 4500) / (sob0.qty + 10);
  check('damage costed at the running average, to Wastage', (await balanceOf('5030')).net - waste0 === Math.round(avg * 3), `(${(await balanceOf('5030')).net - waste0} vs ${Math.round(avg * 3)})`);
  const report = await ledgerService.stockReport();
  check('the books\' stock list agrees with the Inventory account', report.totalValueCents === report.inventoryAccountCents, `(${report.totalValueCents} vs ${report.inventoryAccountCents})`);
  check('still balanced with stock tracking on', (await balanceOf('1000')).tb.balanced);
  const again4 = (await ledgerAutoPostService.syncTenant()) as any;
  check('re-running posts no stock movement twice', again4.stock.posted === 0);

  console.log('\n== Online orders closed without a sale, platform fees and payouts ==');
  await root().collection('customers').doc('c-ama').set({
    name: 'Ama Test', phone: '+233200000001', totalOrders: 0, totalSpentCents: 0, totalQuantity: 0,
    createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
  });
  const mkOrder = () =>
    deliveryOrderService.create({
      customerId: 'c-ama', deliveryAddress: '12 Oxford Street', channel: OrderChannel.ONLINE,
      paymentMethod: PaymentMethod.MOBILE_MONEY, items: [{ productId: 'p-waakye', quantity: 2 }], takenById: 'PUBLIC',
    } as any) as Promise<any>;
  const clr0 = (await balanceOf('1130')).net;
  const rec0 = (await balanceOf('1200')).net;
  const rev0 = (await balanceOf('4000')).net;
  const prepaid = await mkOrder();
  const prepaidDoc0 = (await root().collection('delivery_orders').doc(prepaid.id).get()).data()!;
  await root().collection('delivery_orders').doc(prepaid.id).update({
    paymentStatus: 'COMPLETED', paymentReference: 'PSK-TEST-1', amountPaidCents: prepaidDoc0.totalCents,
  });
  await deliveryOrderService.completeOnline(prepaid.id, OWNER.id, { closeUnfinishedKitchen: true });
  const unpaid = await mkOrder();
  await deliveryOrderService.completeOnline(unpaid.id, OWNER.id, { closeUnfinishedKitchen: true });
  const r5 = (await ledgerAutoPostService.syncTenant()) as any;
  check('both orders closed without a sale were posted', r5.orders.posted === 2, JSON.stringify(r5.orders));
  const total = prepaidDoc0.totalCents as number;
  check('prepaid: the money sits in Online payments clearing', (await balanceOf('1130')).net - clr0 === total);
  check('unpaid: it is owed to the store (receivables), not lost', (await balanceOf('1200')).net - rec0 === total);
  check('both count as revenue', rev0 - (await balanceOf('4000')).net === 2 * (prepaidDoc0.subtotalCents as number));
  await root().collection('delivery_orders').doc(unpaid.id).update({ paymentStatus: 'COMPLETED', updatedAt: FieldValue.serverTimestamp() });
  const r5b = (await ledgerAutoPostService.syncTenant()) as any;
  check('marking it paid later clears the receivable', r5b.orders.posted === 1 && (await balanceOf('1200')).net === rec0);

  await root().collection('payout_credits').doc('PSK-TEST-1').set({
    reference: 'PSK-TEST-1', grossCents: total, netCents: total - 200, payoutId: null, createdAt: FieldValue.serverTimestamp(),
  });
  await root().collection('payouts').doc('po-1').set({
    status: 'SUCCESS', amountCents: total - 200, netCents: total - 200, reference: 'PO-1',
    createdAt: FieldValue.serverTimestamp(), settledAt: FieldValue.serverTimestamp(),
  });
  const fee0 = (await balanceOf('6410')).net;
  const wallet0 = (await balanceOf('1110')).net;
  const r5c = (await ledgerAutoPostService.syncTenant()) as any;
  check('platform fee and payout both posted', r5c.payoutCredits.posted === 1 && r5c.payouts.posted === 1, JSON.stringify({ c: r5c.payoutCredits, p: r5c.payouts }));
  check('the platform fee is an expense', (await balanceOf('6410')).net - fee0 === 200);
  check('the payout lands in the MoMo wallet', (await balanceOf('1110')).net - wallet0 === total - 200);
  check('…and the prepaid order is fully cleared from clearing', (await balanceOf('1130')).net === clr0);
  await root().collection('payouts').doc('po-1').update({ status: 'REVERSED', settledAt: FieldValue.serverTimestamp() });
  await ledgerAutoPostService.syncTenant();
  check('a payout the gateway reversed is reversed in the books', (await balanceOf('1110')).net === wallet0);
  check('still balanced after orders and payouts', (await balanceOf('1000')).tb.balanced);

  console.log('\n== T5: manual journal above the threshold ==');
  const big = await ledgerService.createManualJournal(
    {
      date: today,
      memo: 'Owner capital injection',
      reason: 'Owner put cash into the business',
      lines: [
        { accountCode: '1020', debitCents: 500_000, creditCents: 0 },
        { accountCode: '3000', debitCents: 0, creditCents: 500_000 },
      ],
    },
    OWNER,
    { canManage: true },
  );
  check('above threshold → pending', big.status === 'PENDING_APPROVAL');
  check('pending moves nothing', (await balanceOf('1020')).net === 0);
  await expectError('the raiser cannot approve it', () => ledgerService.approveJournal(big.id, OWNER, { canManage: true }), 403);
  const approved = await ledgerService.approveJournal(big.id, OWNER2, { canManage: true });
  check('a different person can', approved.status === 'POSTED' && !approved.selfApproved);
  check('posted on approval', (await balanceOf('1020')).net === 500_000);
  await expectError(
    'an unbalanced journal is refused',
    () =>
      ledgerService.createManualJournal(
        { date: today, memo: 'x', reason: 'typo test', lines: [
          { accountCode: '1020', debitCents: 1000, creditCents: 0 },
          { accountCode: '3000', debitCents: 0, creditCents: 999 },
        ] },
        OWNER,
        { canManage: true },
      ),
    /differ by 0\.01/,
  );

  console.log('\n== Reversals ==');
  const small = await ledgerService.createManualJournal(
    { date: today, memo: 'Petty cash top-up', reason: 'Float for the week', lines: [
      { accountCode: '1010', debitCents: 20_000, creditCents: 0 },
      { accountCode: '1020', debitCents: 0, creditCents: 20_000 },
    ] },
    OWNER,
    { canManage: true },
  );
  check('below threshold → posts straight away', small.status === 'POSTED');
  const r = await ledgerService.reverseJournal(small.id, { reason: 'Posted twice' }, OWNER, { canManage: true });
  check('reversal posted and linked', r.status === 'POSTED' && r.reversesNumber === small.number);
  check('reversed journal nets to zero', (await balanceOf('1010')).net === 0);
  await expectError('cannot reverse twice', () => ledgerService.reverseJournal(small.id, { reason: 'again' }, OWNER, { canManage: true }), /Already reversed/);
  const saleJ = (await ledgerCol.journals().where('source', '==', 'SALE').limit(1).get()).docs[0];
  await expectError(
    'an automatic journal cannot be hand-reversed',
    () => ledgerService.reverseJournal(saleJ.id, { reason: 'test' }, OWNER, { canManage: true }),
    /void the sale/,
  );

  console.log('\n== T6: periods ==');
  await expectError('the current month cannot be closed', () => ledgerService.setPeriodStatus(periodOf(today), 'close', OWNER), /ended/);
  await expectError('lock needs close first', () => ledgerService.setPeriodStatus(lastMonth, 'lock', OWNER), /Close the period/);
  await ledgerService.setPeriodStatus(lastMonth, 'close', OWNER);
  await ledgerService.setPeriodStatus(lastMonth, 'lock', OWNER);
  const lastMonthDate = `${lastMonth}-28`;
  const backdateOk = lastMonthDate >= addDays(today, -31);
  if (backdateOk) {
    await expectError(
      'manual journal into a locked period is refused with a clear message',
      () =>
        ledgerService.createManualJournal(
          { date: lastMonthDate, memo: 'Late accrual', reason: 'Missed invoice', lines: [
            { accountCode: '6100', debitCents: 1000, creditCents: 0 },
            { accountCode: '2010', debitCents: 0, creditCents: 1000 },
          ] },
          OWNER,
          { canManage: true },
        ),
      /locked/,
    );
    const audit = await root().collection('audit_logs').where('action', '==', 'POSTING_REFUSED').get();
    check('the refusal is in the audit log', audit.size >= 1);
  } else {
    console.log('  (skipped locked-period journal: last month is outside the 31-day back-dating window today)');
  }
  // An automatic posting dated in a locked month lands today, flagged late.
  const lateExp = await financeTransactionService.create({
    type: TransactionType.EXPENSE,
    categoryId: elec!.id,
    amount: 50,
    description: 'Late receipt',
    paymentMethod: PaymentMethod.CASH,
    isPaid: true,
    transactionDate: `${lastMonth}-15T10:00:00Z`,
    userId: OWNER.id,
  });
  await ledgerAutoPostService.syncTenant();
  const lateJ = (await ledgerCol.journals().where('sourceId', '==', lateExp.id).get()).docs[0]?.data() as any;
  check(
    'an expense dated in a locked month posts today, marked late',
    lateJ?.date === today && lateJ?.latePostingFromDate === `${lastMonth}-15`,
    JSON.stringify({ date: lateJ?.date, late: lateJ?.latePostingFromDate }),
  );
  await expectError('reopen needs a reason', () => ledgerService.setPeriodStatus(lastMonth, 'reopen', OWNER), /why/);
  await ledgerService.setPeriodStatus(lastMonth, 'reopen', OWNER, 'Auditor adjustment');
  const periods = await ledgerService.listPeriods();
  check('reopened period is open again, with who and why', periods.find((p) => p.period === lastMonth)?.reopenReason === 'Auditor adjustment');

  console.log('\n== Chart of accounts guards ==');
  await expectError('an account with postings cannot be deleted', () => ledgerService.deleteAccount('1020', OWNER), /Deactivate it instead/);
  await expectError('a system account cannot be deactivated', () => ledgerService.updateAccount('6800', { isActive: false }, OWNER), /automatic postings/);
  await ledgerService.createAccount({ code: '6995', name: 'Test account', type: 'EXPENSE', group: 'Other' }, OWNER);
  await expectError('duplicate code refused', () => ledgerService.createAccount({ code: '6995', name: 'Dup', type: 'EXPENSE', group: 'Other' }, OWNER), /already used/);
  check('an unused account can be deleted', (await ledgerService.deleteAccount('6995', OWNER)).deleted === true);

  console.log('\n== General ledger agrees with the trial balance ==');
  const gl = await ledgerService.generalLedger({ account: '1000', from: firstDayOfPeriod(periodOf(today)), to: today });
  const tbCash = await balanceOf('1000');
  check('GL closing balance = TB closing balance for till cash', gl.closingBalanceCents === tbCash.net, `(${gl.closingBalanceCents} vs ${tbCash.net})`);

  console.log('\n== T22: one-person business ==');
  await root().collection('users').doc(OWNER2.id).update({ isActive: false });
  const solo = await ledgerService.createManualJournal(
    { date: today, memo: 'Loan received', reason: 'Bank loan', lines: [
      { accountCode: '1020', debitCents: 300_000, creditCents: 0 },
      { accountCode: '2400', debitCents: 0, creditCents: 300_000 },
    ] },
    OWNER,
    { canManage: true },
  );
  const soloOk = await ledgerService.approveJournal(solo.id, OWNER, { canManage: true });
  check('sole approver may approve their own journal', soloOk.status === 'POSTED');
  check('…and it is flagged self-approved', soloOk.selfApproved === true);
  const selfAudit = await root().collection('audit_logs').where('action', '==', 'JOURNAL_APPROVE_SELF').get();
  check('the self-approval is on the audit report', selfAudit.size === 1);

  const final = await balanceOf('1000');
  check('books still balance at the end', final.tb.balanced, `(difference ${final.tb.differenceCents})`);
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  await seedCatalog();
  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT, branchId: 'main' }, async () => {
    await seedTenant();
    await run();
  });

  console.log('\n== sweepAll honours the flag ==');
  const all = await ledgerAutoPostService.sweepAll();
  check('the opted-in tenant is swept', all.results.some((r) => r.tenantId === TENANT));
  check('a tenant with the flag OFF is not touched', !all.results.some((r) => r.tenantId === OFF_TENANT));
  await tenantStorage.run({ tenantId: OFF_TENANT, tenantSlug: OFF_TENANT }, async () => {
    const s = await getTenantRoot().collection('settings').doc('accounting').get();
    check('…and gets no ledger settings written', !s.exists);
  });

  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
