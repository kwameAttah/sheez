/**
 * Automatic postings (Finance PRD F6–F9 and expenses): turns what already
 * happens in the shop into journals.
 *
 *   sale created          → SALE journal       (revenue, discounts, tax, receipts)
 *   sale voided           → SALE_VOID journal  (the exact reverse of the sale)
 *   till session closed   → TILL_CLOSE journal (cash over/short; approval above tolerance)
 *   expense/income saved  → EXPENSE / INCOME journal (re-posted as reverse + new on edit)
 *   expense/income deleted→ reversal
 *
 * WHY A SWEEP AND NOT A HOOK IN THE POS: the POS money path (createSale, the
 * online settle, the offline sync replay, void) is untouched. Nothing the
 * ledger does can slow a sale down or make one fail, and a tenant with the
 * `finance_accounting` flag OFF runs byte-identical code. The sweep reads each
 * source collection by `updatedAt`/`closedAt` (single-field range — no index
 * deploy) from a stored cursor, every 15 minutes (`ledgerSweep` function) and
 * on demand ("Bring up to date").
 *
 * IDEMPOTENT BY CONSTRUCTION: `ledger_sources/{type}_{id}` records what a
 * source has already posted and is read inside the posting transaction, so a
 * retry, an overlapping run or a second instance can never double-post (L5).
 *
 * A source that fails to post (an inactive account, a closed current period)
 * is written to `ledger_exceptions` and retried on every run; the Overview
 * shows them, and a period cannot be closed while any are outstanding.
 */

import { FieldValue, Timestamp, type DocumentSnapshot, type Transaction } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { getTenantRoot, tenantStorage } from '../../lib/tenant-context.js';
import { featureFlagService } from '../feature-flag.service.js';
import { isPlatformTenantData } from '../../lib/platform-tenant.js';
import {
  EXPENSE_CATEGORY_ACCOUNTS,
  accountForCategoryName,
} from '../../constants/chart-of-accounts.js';
import {
  buildBillLines,
  buildBillPaymentLines,
  buildFinanceTxnLines,
  buildSaleLines,
  buildTillDifferenceLines,
  businessDateOf,
  expectedTillCash,
  fingerprintOf,
  reverseLines,
  issueStock,
  receiveStock,
  pairLines,
  TAX_TYPE_ACCOUNTS,
  type SaleJournalInput,
  type StockState,
  type JournalLineInput,
  type SalePaymentInput,
} from '../../lib/ledger-core.js';
import { ledgerCol, runPosting, SYSTEM_ACTOR, todayDate, type Actor, type JournalDoc } from './ledger-posting.js';
import { ACCOUNTING_FEATURE_KEY, getSettings, type AccountingSettings } from './ledger.service.js';

const OVERLAP_MS = 2 * 60 * 1000;
/** Inventory: food — where stock is valued when tracked in the books. */
const INVENTORY_ACCOUNT = '1300';
/** Wastage and spoilage — damaged stock and count shortfalls. */
const WASTAGE_ACCOUNT = '5030';
const PAGE = 200;

type Outcome = 'posted' | 'skipped' | 'failed';
interface Counts {
  posted: number;
  skipped: number;
  failed: number;
}
const zero = (): Counts => ({ posted: 0, skipped: 0, failed: 0 });

function tsDate(v: unknown): Date | null {
  return v instanceof Timestamp ? v.toDate() : null;
}

/** Per-run caches so a sweep reads each catalogue doc at most once. */
class RunContext {
  productCategory = new Map<string, string | null>();
  financeCategories: Map<string, { name: string; type: 'INCOME' | 'EXPENSE'; parentCategory: string | null }> | null = null;
  exceptionKeys = new Set<string>();
  taxRateType = new Map<string, string | null>();
  constructor(readonly settings: AccountingSettings) {}

  async taxTypeOf(taxRateId: string): Promise<string | null> {
    if (this.taxRateType.has(taxRateId)) return this.taxRateType.get(taxRateId)!;
    const snap = await getTenantRoot().collection('tax_rates').doc(taxRateId).get();
    const type = snap.exists ? ((snap.data() as { type?: string }).type ?? null) : null;
    this.taxRateType.set(taxRateId, type);
    return type;
  }

  sys(key: keyof AccountingSettings['systemAccounts']): string {
    return this.settings.systemAccounts[key];
  }

  receiptFor = (method: string): string =>
    this.settings.receiptAccounts[method] ?? this.settings.receiptAccounts.OTHER ?? this.sys('ONLINE_CLEARING');

  paymentFor(method: string): string {
    return this.settings.paymentAccounts[method] ?? this.settings.paymentAccounts.OTHER ?? this.sys('BANK');
  }

  productInfo = new Map<string, { categoryId: string | null; trackStock: boolean; costPriceCents: number; name: string } | null>();
  storeTracksStock: boolean | null = null;

  async product(productId: string) {
    if (this.productInfo.has(productId)) return this.productInfo.get(productId)!;
    const snap = await getTenantRoot().collection('products').doc(productId).get();
    const p = snap.exists
      ? (snap.data() as { categoryId?: string | null; trackStock?: boolean; costPriceCents?: number; name?: string })
      : null;
    const info = p
      ? { categoryId: p.categoryId ?? null, trackStock: p.trackStock !== false, costPriceCents: p.costPriceCents ?? 0, name: p.name ?? productId }
      : null;
    this.productInfo.set(productId, info);
    return info;
  }

  async productCategoryOf(productId: string): Promise<string | null> {
    return (await this.product(productId))?.categoryId ?? null;
  }

  /** The store-wide stock-tracking switch (absent = on), read once per run. */
  async tenantTracksStock(): Promise<boolean> {
    if (this.storeTracksStock === null) {
      const snap = await getTenantRoot().collection('settings').doc('store').get();
      this.storeTracksStock = (snap.data() as { stockTrackingEnabled?: boolean } | undefined)?.stockTrackingEnabled !== false;
    }
    return this.storeTracksStock;
  }

  /** Is this product's stock valued in the books right now? */
  async stockValued(productId: string): Promise<boolean> {
    if (this.settings.inventoryMode !== 'PERPETUAL') return false;
    const p = await this.product(productId);
    return !!p && p.trackStock && (await this.tenantTracksStock());
  }

  /** Cost of sales account: Beverage cost for items whose revenue is mapped to Beverage sales. */
  costAccountFor(categoryId: string | null): string {
    return categoryId && this.settings.revenueAccounts[categoryId] === '4010' ? '5010' : '5000';
  }

  async financeCategory(id: string) {
    if (!this.financeCategories) {
      const snap = await getTenantRoot().collection('finance_categories').get();
      this.financeCategories = new Map(
        snap.docs.map((d) => {
          const c = d.data() as { name: string; type: 'INCOME' | 'EXPENSE'; parentCategory?: string | null };
          return [d.id, { name: c.name, type: c.type, parentCategory: c.parentCategory ?? null }];
        }),
      );
    }
    return this.financeCategories.get(id) ?? null;
  }
}

async function recordException(
  ctx: RunContext,
  key: string,
  sourceType: string,
  sourceId: string,
  sourceRef: string | null,
  err: unknown,
) {
  const message = err instanceof Error ? err.message : String(err);
  const isNew = !ctx.exceptionKeys.has(key);
  ctx.exceptionKeys.add(key);
  await ledgerCol.exceptions().doc(key).set(
    {
      sourceType,
      sourceId,
      sourceRef,
      message,
      attempts: FieldValue.increment(1),
      lastSeenAt: FieldValue.serverTimestamp(),
      ...(isNew ? { firstSeenAt: FieldValue.serverTimestamp() } : {}),
    },
    { merge: true },
  );
  console.error(`[ledger] could not post ${key}: ${message}`);
}

async function clearException(ctx: RunContext, key: string) {
  if (!ctx.exceptionKeys.has(key)) return;
  ctx.exceptionKeys.delete(key);
  await ledgerCol.exceptions().doc(key).delete();
}

// ── Sales ────────────────────────────────────────────────────────────────────

interface SaleDocLite {
  receiptNumber?: string;
  branchId?: string | null;
  subtotalCents?: number;
  discountCents?: number;
  couponDiscountCents?: number;
  taxCents?: number;
  totalCents?: number;
  paymentMethod?: string;
  amountPaidCents?: number;
  changeCents?: number;
  sessionId?: string | null;
  orderType?: string;
  isVoided?: boolean;
  voidReason?: string | null;
  voidedAt?: Timestamp | null;
  sourceDeliveryOrderId?: string | null;
  createdAt?: Timestamp;
}

async function salePayments(saleId: string, s: SaleDocLite): Promise<SalePaymentInput[]> {
  const snap = await getTenantRoot().collection('sales').doc(saleId).collection('payments').get();
  let onlineRef: string | null = null;
  if (s.sourceDeliveryOrderId) {
    const o = await getTenantRoot().collection('delivery_orders').doc(s.sourceDeliveryOrderId).get();
    onlineRef = o.exists ? ((o.data() as { paymentReference?: string | null }).paymentReference ?? null) : null;
  }
  if (snap.empty) {
    return [
      {
        method: s.paymentMethod ?? 'CASH',
        amountCents: s.amountPaidCents ?? s.totalCents ?? 0,
        changeCents: s.changeCents ?? 0,
      },
    ];
  }
  return snap.docs.map((d) => {
    const p = d.data() as {
      paymentMethod: string;
      amountCents: number;
      changeCents?: number;
      amountTenderedCents?: number | null;
      reference?: string | null;
    };
    // The prepaid half of a settled online order: the money is with the
    // gateway, not in the drawer (see settleOnlineOrder).
    const paidOnline =
      !!s.sourceDeliveryOrderId &&
      p.amountTenderedCents == null &&
      !!p.reference &&
      (p.reference === 'Paid online' || (onlineRef !== null && p.reference === onlineRef));
    return { method: p.paymentMethod, amountCents: p.amountCents ?? 0, changeCents: p.changeCents ?? 0, paidOnline };
  });
}

/**
 * The sale's tax by liability account, from the per-rate `tax_collected` rows
 * the POS writes at checkout. A sale taxed at the flat settings rate (and every
 * settled online order) has no rows, so it all stays on Output VAT and levies.
 */
async function taxSplit(ctx: RunContext, saleId: string, taxCents: number) {
  if (!(taxCents > 0)) return undefined;
  const rows = await getTenantRoot().collection('tax_collected').where('saleId', '==', saleId).get();
  if (rows.empty) return undefined;
  const by = new Map<string, number>();
  for (const d of rows.docs) {
    const r = d.data() as { taxRateId?: string; taxAmountCents?: number };
    const type = r.taxRateId ? await ctx.taxTypeOf(r.taxRateId) : null;
    const code = (type && TAX_TYPE_ACCOUNTS[type]) || ctx.sys('TAX_OUTPUT');
    by.set(code, (by.get(code) ?? 0) + (r.taxAmountCents ?? 0));
  }
  return Array.from(by, ([accountCode, amountCents]) => ({ accountCode, amountCents }));
}

interface SaleItemLite {
  productId: string;
  quantity?: number;
  totalCents?: number;
  unitCostCents?: number | null;
}

async function saleItems(saleId: string): Promise<SaleItemLite[]> {
  const items = await getTenantRoot().collection('sales').doc(saleId).collection('items').get();
  return items.docs.map((d) => d.data() as SaleItemLite);
}

async function revenueSplit(ctx: RunContext, items: SaleItemLite[], subtotal: number) {
  const map = ctx.settings.revenueAccounts;
  if (!Object.keys(map).length) return undefined;
  const by = new Map<string, number>();
  for (const it of items) {
    const cat = await ctx.productCategoryOf(it.productId);
    const code = (cat && map[cat]) || ctx.sys('REVENUE_FOOD');
    by.set(code, (by.get(code) ?? 0) + (it.totalCents ?? 0));
  }
  const split = Array.from(by, ([accountCode, amountCents]) => ({ accountCode, amountCents }));
  return split.reduce((s, r) => s + r.amountCents, 0) > 0 || subtotal === 0 ? split : undefined;
}

/**
 * Cost of sales for a sale (perpetual inventory only): one entry per sold line
 * of a stock-valued product, issued at the product's running average cost —
 * or, when the books hold none of it, at the cost snapshotted on the sale line
 * (then the catalog cost). Returned so the void can put back exactly this.
 */
interface CostLine {
  productId: string;
  qty: number;
  costAccount: string;
  fallbackUnitCents: number;
}

async function saleCostLines(ctx: RunContext, created: Date, items: SaleItemLite[]): Promise<CostLine[]> {
  const start = ctx.settings.inventoryStartAt;
  if (ctx.settings.inventoryMode !== 'PERPETUAL' || !start || created < start) return [];
  const out: CostLine[] = [];
  for (const it of items) {
    const qty = it.quantity ?? 0;
    if (!it.productId || qty <= 0 || !(await ctx.stockValued(it.productId))) continue;
    const p = await ctx.product(it.productId);
    out.push({
      productId: it.productId,
      qty,
      costAccount: ctx.costAccountFor(p?.categoryId ?? null),
      fallbackUnitCents: typeof it.unitCostCents === 'number' ? it.unitCostCents : p?.costPriceCents ?? 0,
    });
  }
  return out;
}

/** Read the books' stock state for a set of products inside a transaction. */
async function readStock(t: Transaction, productIds: string[]) {
  const ids = Array.from(new Set(productIds));
  const snaps = ids.length ? await t.getAll(...ids.map((id) => ledgerCol.stock().doc(id))) : [];
  const state = new Map<string, StockState>();
  snaps.forEach((snap, i) => {
    const d = snap.exists ? (snap.data() as { qty?: number; valueCents?: number }) : {};
    state.set(ids[i], { qty: d.qty ?? 0, valueCents: d.valueCents ?? 0 });
  });
  return state;
}

export async function postSale(ctx: RunContext, doc: DocumentSnapshot): Promise<Outcome> {
  const s = doc.data() as SaleDocLite;
  const created = tsDate(s.createdAt);
  if (!created) return 'skipped';
  const saleDate = businessDateOf(created);
  if (saleDate < ctx.settings.startDate!) return 'skipped';
  const key = `sale_${doc.id}`;
  const stateRef = ledgerCol.sources().doc(key);
  const pre = (await stateRef.get()).data() ?? {};
  const wantSale = !pre.saleDone;
  const wantVoid = s.isVoided === true && !pre.voidDone;
  if (!wantSale && !wantVoid) {
    await clearException(ctx, key);
    return 'skipped';
  }

  let saleInput: SaleJournalInput | null = null;
  let costLines: CostLine[] = [];
  if (wantSale) {
    const items = await saleItems(doc.id);
    costLines = await saleCostLines(ctx, created, items);
    saleInput = {
      subtotalCents: s.subtotalCents ?? 0,
      discountCents: s.discountCents ?? 0,
      couponDiscountCents: s.couponDiscountCents ?? 0,
      taxCents: s.taxCents ?? 0,
      totalCents: s.totalCents ?? 0,
      payments: await salePayments(doc.id, s),
      revenueSplit: await revenueSplit(ctx, items, s.subtotalCents ?? 0),
      taxSplit: await taxSplit(ctx, doc.id, s.taxCents ?? 0),
      isOnlineOrder: !!s.sourceDeliveryOrderId,
      branchId: s.branchId ?? null,
      inventoryAccount: INVENTORY_ACCOUNT,
      accounts: {
        revenue: ctx.sys('REVENUE_FOOD'),
        discounts: ctx.sys('DISCOUNTS'),
        taxOutput: ctx.sys('TAX_OUTPUT'),
        deliveryIncome: ctx.sys('DELIVERY_INCOME'),
        rounding: ctx.sys('ROUNDING'),
        onlineClearing: ctx.sys('ONLINE_CLEARING'),
        receiptFor: ctx.receiptFor,
      },
    };
  }
  const receipt = s.receiptNumber ?? doc.id;
  const voidDate = s.isVoided ? businessDateOf(tsDate(s.voidedAt) ?? new Date()) : todayDate();

  try {
    const res = await runPosting(async (t, batch) => {
      const st = (await t.get(stateRef)).data() ?? {};
      const doSale = !st.saleDone;
      const doVoid = s.isVoided === true && !st.voidDone;
      if (!doSale && !doVoid) return null;
      let saleJid: string | null = st.saleJournalId ?? null;
      let saleNumber = '';
      let saleLines: JournalLineInput[] | null = null;
      let issued: Array<{ productId: string; qty: number; valueCents: number }> = [];

      // Reads first (Firestore): the original sale journal for a later void,
      // and the stock state of every product the sale or its void touches.
      let origJournal: JournalDoc | null = null;
      if (!doSale && doVoid && saleJid) {
        const orig = await t.get(ledgerCol.journals().doc(saleJid));
        if (orig.exists) origJournal = orig.data() as JournalDoc;
      }
      const restoreFrom = (origJournal?.meta?.costOfSales as typeof issued | undefined) ?? [];
      const stock = await readStock(t, [...costLines.map((c) => c.productId), ...restoreFrom.map((c) => c.productId)]);

      if (doSale && saleInput) {
        const costOfSales: Array<{ costAccount: string; amountCents: number }> = [];
        for (const c of costLines) {
          const out = issueStock(stock.get(c.productId)!, c.qty, c.fallbackUnitCents);
          stock.set(c.productId, out.next);
          issued.push({ productId: c.productId, qty: c.qty, valueCents: out.valueCents });
          costOfSales.push({ costAccount: c.costAccount, amountCents: out.valueCents });
        }
        saleLines = buildSaleLines({ ...saleInput, costOfSales });
        saleJid = saleLines
          ? batch.add({
              date: saleDate,
              memo: `Sale ${receipt}`,
              source: 'SALE',
              sourceType: 'sale',
              sourceId: doc.id,
              sourceRef: receipt,
              lines: saleLines,
              status: 'POSTED',
              createdBy: SYSTEM_ACTOR,
              auto: true,
              meta: {
                orderType: s.orderType ?? null,
                sessionId: s.sessionId ?? null,
                ...(issued.length ? { costOfSales: issued } : {}),
              },
            })
          : null;
        if (!saleLines) issued = [];
      }

      let voidLines: JournalLineInput[] | null = null;
      let restore: typeof issued = [];
      if (doVoid) {
        if (doSale) {
          voidLines = saleLines ? reverseLines(saleLines) : null;
          restore = issued;
        } else if (origJournal) {
          voidLines = reverseLines(origJournal.lines);
          saleNumber = origJournal.number;
          restore = restoreFrom;
        }
      }
      let voidJid: string | null = null;
      if (doVoid && voidLines && saleJid) {
        voidJid = batch.add({
          date: voidDate,
          memo: `Void of sale ${receipt}${s.voidReason ? `: ${s.voidReason}` : ''}`,
          reason: s.voidReason ?? null,
          source: 'SALE_VOID',
          sourceType: 'sale',
          sourceId: doc.id,
          sourceRef: receipt,
          lines: voidLines,
          status: 'POSTED',
          createdBy: SYSTEM_ACTOR,
          auto: true,
          reverses: { id: saleJid, number: saleNumber },
        });
        batch.linkReversal(saleJid, voidJid);
        // The void puts back exactly what the sale took out of stock.
        for (const r of restore) {
          const cur = stock.get(r.productId) ?? { qty: 0, valueCents: 0 };
          stock.set(r.productId, { qty: cur.qty + r.qty, valueCents: cur.valueCents + r.valueCents });
        }
      }
      const touched = new Set([...issued.map((i) => i.productId), ...(voidJid ? restore.map((r) => r.productId) : [])]);
      for (const id of touched) batch.write(ledgerCol.stock().doc(id), { productId: id, ...stock.get(id)! });

      batch.setSource(key, {
        sourceType: 'sale',
        sourceId: doc.id,
        saleDone: true,
        saleJournalId: saleJid,
        ...(doVoid ? { voidDone: true, voidJournalId: voidJid } : {}),
      });
      return batch;
    });
    await clearException(ctx, key);
    return res.length ? 'posted' : 'skipped';
  } catch (err) {
    await recordException(ctx, key, 'sale', doc.id, receipt, err);
    return 'failed';
  }
}

// ── Till close ───────────────────────────────────────────────────────────────

interface SessionDocLite {
  sessionNumber?: string;
  branchId?: string | null;
  status?: string;
  openingCashCents?: number;
  closingCashCents?: number | null;
  expectedCashCents?: number | null;
  cashDifferenceCents?: number | null;
  closedAt?: Timestamp | null;
  closedById?: string | null;
  closedByName?: string | null;
}

/**
 * Expected cash is recomputed from the PAYMENTS (net of change), not taken from
 * the session doc: the POS close counts a split-tender sale by its primary
 * method only, so its figure can be wrong. Both are recorded on the journal.
 */
export async function postTillClose(ctx: RunContext, doc: DocumentSnapshot): Promise<Outcome> {
  const s = doc.data() as SessionDocLite;
  if (s.status !== 'CLOSED' || s.closingCashCents == null) return 'skipped';
  const closed = tsDate(s.closedAt);
  if (!closed) return 'skipped';
  const date = businessDateOf(closed);
  if (date < ctx.settings.startDate!) return 'skipped';
  const key = `session_${doc.id}`;
  const stateRef = ledgerCol.sources().doc(key);
  if ((await stateRef.get()).data()?.done) {
    await clearException(ctx, key);
    return 'skipped';
  }

  const salesSnap = await getTenantRoot().collection('sales').where('sessionId', '==', doc.id).get();
  const cash: Array<{ amountCents: number; changeCents: number }> = [];
  for (const d of salesSnap.docs) {
    const sale = d.data() as SaleDocLite;
    if (sale.isVoided) continue;
    for (const p of await salePayments(d.id, sale)) {
      if (p.method === 'CASH' && !p.paidOnline) cash.push({ amountCents: p.amountCents, changeCents: p.changeCents });
    }
  }
  const expected = expectedTillCash(s.openingCashCents ?? 0, cash);
  const counted = s.closingCashCents;
  const diff = counted - expected;
  const lines = buildTillDifferenceLines(diff, ctx.sys('CASH_ON_HAND'), ctx.sys('CASH_OVER_SHORT'), s.branchId ?? null);
  const needsApproval = Math.abs(diff) > ctx.settings.limits.tillToleranceCents;
  const ref = s.sessionNumber ?? doc.id;

  try {
    const res = await runPosting(async (t, batch) => {
      if ((await t.get(stateRef)).data()?.done) return null;
      const jid = lines
        ? batch.add({
            date,
            memo: `Till close ${ref}: ${diff < 0 ? 'short' : 'over'} by ${(Math.abs(diff) / 100).toFixed(2)}`,
            source: 'TILL_CLOSE',
            sourceType: 'session',
            sourceId: doc.id,
            sourceRef: ref,
            lines,
            status: needsApproval ? 'PENDING_APPROVAL' : 'POSTED',
            createdBy: SYSTEM_ACTOR,
            auto: true,
            meta: {
              openingCashCents: s.openingCashCents ?? 0,
              countedCashCents: counted,
              expectedCashCents: expected,
              differenceCents: diff,
              posExpectedCashCents: s.expectedCashCents ?? null,
              posDifferenceCents: s.cashDifferenceCents ?? null,
              closedByName: s.closedByName ?? null,
              toleranceCents: ctx.settings.limits.tillToleranceCents,
            },
          })
        : null;
      batch.setSource(key, { sourceType: 'session', sourceId: doc.id, done: true, journalId: jid, differenceCents: diff });
      return batch;
    });
    await clearException(ctx, key);
    return res.length ? 'posted' : 'skipped';
  } catch (err) {
    await recordException(ctx, key, 'session', doc.id, ref, err);
    return 'failed';
  }
}

// ── Expenses & other income ──────────────────────────────────────────────────

interface FinanceTxnLite {
  transactionNumber?: string;
  type: 'INCOME' | 'EXPENSE';
  categoryId: string;
  amountCents: number;
  description?: string;
  vendor?: string | null;
  paymentMethod?: string;
  isPaid?: boolean;
  transactionDate?: Timestamp;
}

async function desiredFinancePosting(ctx: RunContext, f: FinanceTxnLite) {
  const when = tsDate(f.transactionDate);
  if (!when) return null;
  const date = businessDateOf(when);
  if (date < ctx.settings.startDate!) return null;
  const cat = await ctx.financeCategory(f.categoryId);
  const categoryAccount =
    ctx.settings.categoryAccounts[f.categoryId] ??
    (cat?.parentCategory ? EXPENSE_CATEGORY_ACCOUNTS[cat.parentCategory] : undefined) ??
    accountForCategoryName(cat?.name ?? '', f.type);
  const method = f.paymentMethod ?? 'CASH';
  const lines = buildFinanceTxnLines({
    type: f.type,
    amountCents: f.amountCents ?? 0,
    isPaid: f.isPaid !== false,
    categoryAccount,
    moneyAccount: f.type === 'EXPENSE' ? ctx.paymentFor(method) : ctx.receiptFor(method),
    payables: ctx.sys('PAYABLES'),
    receivables: ctx.sys('RECEIVABLES'),
  });
  if (!lines) return null;
  return { date, lines };
}

export async function postFinanceTxn(ctx: RunContext, doc: DocumentSnapshot): Promise<Outcome> {
  const f = doc.data() as FinanceTxnLite;
  const key = `ftx_${doc.id}`;
  const desired = await desiredFinancePosting(ctx, f);
  const fp = desired ? fingerprintOf(desired) : 'none';
  const stateRef = ledgerCol.sources().doc(key);
  const pre = (await stateRef.get()).data() ?? {};
  if ((pre.fingerprint ?? 'none') === fp) {
    await clearException(ctx, key);
    return 'skipped';
  }
  const ref = f.transactionNumber ?? doc.id;
  const label = f.type === 'EXPENSE' ? 'Expense' : 'Income';
  try {
    const res = await runPosting(async (t, batch) => {
      const st = (await t.get(stateRef)).data() ?? {};
      if ((st.fingerprint ?? 'none') === fp) return null;
      if (st.journalId) {
        const orig = await t.get(ledgerCol.journals().doc(st.journalId));
        if (orig.exists) {
          const j = orig.data() as JournalDoc;
          const revId = batch.add({
            date: j.date,
            memo: `Correction: reverses ${j.number} (${label.toLowerCase()} ${ref} was edited)`,
            source: 'REVERSAL',
            sourceType: 'finance_transaction',
            sourceId: doc.id,
            sourceRef: ref,
            lines: reverseLines(j.lines),
            status: 'POSTED',
            createdBy: SYSTEM_ACTOR,
            auto: true,
            reverses: { id: orig.id, number: j.number },
          });
          batch.linkReversal(orig.id, revId);
        }
      }
      const jid = desired
        ? batch.add({
            date: desired.date,
            memo: `${label} ${ref}: ${f.description ?? ''}`.trim(),
            source: f.type === 'EXPENSE' ? 'EXPENSE' : 'INCOME',
            sourceType: 'finance_transaction',
            sourceId: doc.id,
            sourceRef: ref,
            lines: desired.lines,
            status: 'POSTED',
            createdBy: SYSTEM_ACTOR,
            auto: true,
            meta: { vendor: f.vendor ?? null, categoryId: f.categoryId, isPaid: f.isPaid !== false },
          })
        : null;
      batch.setSource(key, {
        sourceType: 'finance_transaction',
        sourceId: doc.id,
        fingerprint: fp,
        journalId: jid,
        version: FieldValue.increment(1),
      });
      return batch;
    });
    await clearException(ctx, key);
    return res.length ? 'posted' : 'skipped';
  } catch (err) {
    await recordException(ctx, key, 'finance_transaction', doc.id, ref, err);
    return 'failed';
  }
}

// ── Supplier bills & payments (Phase 2) ──────────────────────────────────────

interface BillDocLite {
  vendorName?: string;
  invoiceNumber?: string;
  invoiceDate?: Timestamp;
  subtotalCents?: number;
  taxAmountCents?: number;
  totalAmountCents?: number;
  categoryId?: string | null;
  items?: Array<{ description?: string; amountCents?: number; categoryId?: string | null }>;
}

/** Account a bill line is charged to: its category, the bill's, then the default. */
async function billLineAccount(ctx: RunContext, categoryId: string | null | undefined, billCategoryId: string | null | undefined) {
  for (const id of [categoryId, billCategoryId]) {
    if (!id) continue;
    if (ctx.settings.categoryAccounts[id]) return ctx.settings.categoryAccounts[id];
    const cat = await ctx.financeCategory(id);
    if (cat?.parentCategory && EXPENSE_CATEGORY_ACCOUNTS[cat.parentCategory]) {
      return EXPENSE_CATEGORY_ACCOUNTS[cat.parentCategory];
    }
    if (cat) return accountForCategoryName(cat.name, 'EXPENSE');
  }
  return ctx.settings.defaultPurchaseAccount;
}

/**
 * A supplier bill (vendor_invoices) posts once, on its invoice date: Dr each
 * line's account (+ input VAT when VAT-registered), Cr Trade payables. Bills are
 * never edited after creation (only paid), so there is nothing to re-post.
 */
export async function postBill(ctx: RunContext, doc: DocumentSnapshot): Promise<Outcome> {
  const b = doc.data() as BillDocLite;
  const when = tsDate(b.invoiceDate);
  if (!when) return 'skipped';
  const date = businessDateOf(when);
  if (date < ctx.settings.startDate!) return 'skipped';
  const key = `bill_${doc.id}`;
  const stateRef = ledgerCol.sources().doc(key);
  if ((await stateRef.get()).data()?.done) {
    await clearException(ctx, key);
    return 'skipped';
  }
  const items = b.items ?? [];
  const lineInputs = await Promise.all(
    items.map(async (it) => ({
      accountCode: await billLineAccount(ctx, it.categoryId, b.categoryId),
      amountCents: it.amountCents ?? 0,
      note: it.description ?? null,
    })),
  );
  const lines = buildBillLines({
    lines: lineInputs,
    taxCents: b.taxAmountCents ?? 0,
    vatRegistered: ctx.settings.vatRegistered,
    totalCents: b.totalAmountCents ?? (b.subtotalCents ?? 0) + (b.taxAmountCents ?? 0),
    accounts: { payables: ctx.sys('PAYABLES'), vatInput: '1410', rounding: ctx.sys('ROUNDING') },
  });
  const ref = `${b.vendorName ?? 'Supplier'} ${b.invoiceNumber ?? doc.id}`;
  try {
    const res = await runPosting(async (t, batch) => {
      if ((await t.get(stateRef)).data()?.done) return null;
      const jid = lines
        ? batch.add({
            date,
            memo: `Supplier bill ${ref}`,
            source: 'BILL',
            sourceType: 'vendor_invoice',
            sourceId: doc.id,
            sourceRef: b.invoiceNumber ?? null,
            lines,
            status: 'POSTED',
            createdBy: SYSTEM_ACTOR,
            auto: true,
            meta: { vendorName: b.vendorName ?? null, vatRegistered: ctx.settings.vatRegistered },
          })
        : null;
      batch.setSource(key, { sourceType: 'vendor_invoice', sourceId: doc.id, done: true, journalId: jid });
      return batch;
    });
    await clearException(ctx, key);
    return res.length ? 'posted' : 'skipped';
  } catch (err) {
    await recordException(ctx, key, 'vendor_invoice', doc.id, ref, err);
    return 'failed';
  }
}

interface BillPaymentLite {
  invoiceId?: string;
  amountCents?: number;
  paymentMethod?: string;
  reference?: string | null;
  paymentDate?: Timestamp;
}

/** Paying a supplier bill: Dr Trade payables, Cr the account the money left from. */
export async function postBillPayment(ctx: RunContext, doc: DocumentSnapshot): Promise<Outcome> {
  const p = doc.data() as BillPaymentLite;
  const when = tsDate(p.paymentDate);
  if (!when || !p.invoiceId) return 'skipped';
  const date = businessDateOf(when);
  if (date < ctx.settings.startDate!) return 'skipped';
  const key = `billpay_${doc.id}`;
  const stateRef = ledgerCol.sources().doc(key);
  if ((await stateRef.get()).data()?.done) {
    await clearException(ctx, key);
    return 'skipped';
  }
  const bill = await getTenantRoot().collection('vendor_invoices').doc(p.invoiceId).get();
  const b = (bill.exists ? bill.data() : {}) as BillDocLite;
  // A payment against a bill dated before the books started pays a payable the
  // ledger never recorded. Post it anyway (the cash really left) — against
  // Trade payables, where the opening-balance journal should have put it.
  const lines = buildBillPaymentLines(p.amountCents ?? 0, ctx.sys('PAYABLES'), ctx.paymentFor(p.paymentMethod ?? 'CASH'));
  const ref = `${b.vendorName ?? 'Supplier'} ${b.invoiceNumber ?? p.invoiceId}`;
  try {
    const res = await runPosting(async (t, batch) => {
      if ((await t.get(stateRef)).data()?.done) return null;
      const jid = lines
        ? batch.add({
            date,
            memo: `Payment to ${ref}${p.reference ? ` (${p.reference})` : ''}`,
            source: 'BILL_PAYMENT',
            sourceType: 'vendor_invoice_payment',
            sourceId: doc.id,
            sourceRef: b.invoiceNumber ?? null,
            lines,
            status: 'POSTED',
            createdBy: SYSTEM_ACTOR,
            auto: true,
            meta: { invoiceId: p.invoiceId, paymentMethod: p.paymentMethod ?? null },
          })
        : null;
      batch.setSource(key, { sourceType: 'vendor_invoice_payment', sourceId: doc.id, done: true, journalId: jid });
      return batch;
    });
    await clearException(ctx, key);
    return res.length ? 'posted' : 'skipped';
  } catch (err) {
    await recordException(ctx, key, 'vendor_invoice_payment', doc.id, ref, err);
    return 'failed';
  }
}

// ── Stock movements (Phase 2b, perpetual inventory) ──────────────────────────

interface StockAdjustmentLite {
  type?: string;
  quantity?: number;
  reason?: string | null;
  reference?: string | null;
  productId?: string;
  productName?: string;
  unitCostCents?: number | null;
  branchId?: string | null;
  createdAt?: Timestamp;
}

/**
 * A stock adjustment the till wrote, valued into the books (perpetual only):
 *   PURCHASE / RETURN in   Dr Inventory, Cr cost of sales (the receipt moves
 *                          what was bought out of cost and onto the shelf)
 *   DAMAGED                Dr Wastage, Cr Inventory (at average cost)
 *   ADJUSTMENT (a count)   short: Dr Wastage, Cr Inventory; over: the reverse
 *   SALE not via a sale    Dr cost of sales, Cr Inventory (an online order
 *                          that applied its own stock)
 * Skipped because something else already accounts for them: SALE from a POS
 * sale (`RCP-…`, costed in the sale journal), the RETURN a void writes
 * ("Void sale: …", restored by the void journal), and branch TRANSFER_IN/OUT
 * (one Inventory account, so no value moves).
 */
export async function postStockMovement(ctx: RunContext, doc: DocumentSnapshot): Promise<Outcome> {
  const a = doc.data() as StockAdjustmentLite;
  const created = tsDate(a.createdAt);
  const start = ctx.settings.inventoryStartAt;
  if (ctx.settings.inventoryMode !== 'PERPETUAL' || !start || !created || created < start) return 'skipped';
  const type = a.type ?? '';
  const delta = a.quantity ?? 0;
  if (!a.productId || delta === 0 || type.startsWith('TRANSFER')) return 'skipped';
  if (type === 'SALE' && (a.reference ?? '').startsWith('RCP')) return 'skipped';
  if (type === 'RETURN' && (a.reason ?? '').startsWith('Void sale')) return 'skipped';
  if (!(await ctx.stockValued(a.productId))) return 'skipped';
  if (type === 'SALE') {
    // An online order's own stock move — unless the order was later settled
    // into a POS sale, whose journal already carries its cost.
    const ord = await getTenantRoot()
      .collection('delivery_orders')
      .where('orderNumber', '==', a.reference ?? '')
      .limit(1)
      .get();
    if (!ord.empty && (ord.docs[0].data() as { settledSaleId?: string | null }).settledSaleId) return 'skipped';
  }

  const key = `stock_${doc.id}`;
  const stateRef = ledgerCol.sources().doc(key);
  if ((await stateRef.get()).data()?.done) {
    await clearException(ctx, key);
    return 'skipped';
  }
  const p = await ctx.product(a.productId);
  const costAccount = ctx.costAccountFor(p?.categoryId ?? null);
  const name = p?.name ?? a.productName ?? a.productId;
  const date = businessDateOf(created);
  const qty = Math.abs(delta);
  try {
    const res = await runPosting(async (t, batch) => {
      if ((await t.get(stateRef)).data()?.done) return null;
      const stock = await readStock(t, [a.productId!]);
      const cur = stock.get(a.productId!)!;
      let lines: JournalLineInput[] | null = null;
      let next = cur;
      let memo = '';
      if (delta > 0) {
        // Stock in. A receipt values at what it cost (when recorded on the
        // adjustment), else the catalog cost; a count gain at average cost.
        const unit =
          type === 'PURCHASE' || type === 'RETURN'
            ? (typeof a.unitCostCents === 'number' ? a.unitCostCents : p?.costPriceCents ?? 0)
            : cur.qty > 0 && cur.valueCents > 0
              ? cur.valueCents / cur.qty
              : p?.costPriceCents ?? 0;
        const inn = receiveStock(cur, qty, unit);
        next = inn.next;
        const credit = type === 'ADJUSTMENT' ? WASTAGE_ACCOUNT : costAccount;
        lines = pairLines(INVENTORY_ACCOUNT, credit, inn.valueCents, a.branchId ?? null);
        memo = type === 'ADJUSTMENT' ? `Stock count: ${qty} more ${name} than recorded` : `Stock received: ${qty} × ${name}`;
      } else {
        const out = issueStock(cur, qty, p?.costPriceCents ?? 0);
        next = out.next;
        const debit = type === 'SALE' ? costAccount : WASTAGE_ACCOUNT;
        lines = pairLines(debit, INVENTORY_ACCOUNT, out.valueCents, a.branchId ?? null);
        memo =
          type === 'DAMAGED'
            ? `Wastage: ${qty} × ${name}${a.reason ? ` (${a.reason})` : ''}`
            : type === 'SALE'
              ? `Stock sold on order ${a.reference ?? ''}: ${qty} × ${name}`
              : `Stock count: ${qty} fewer ${name} than recorded`;
      }
      const jid = lines
        ? batch.add({
            date,
            memo,
            reason: a.reason ?? null,
            source: 'STOCK',
            sourceType: 'stock_adjustment',
            sourceId: doc.id,
            sourceRef: a.reference ?? null,
            lines,
            status: 'POSTED',
            createdBy: SYSTEM_ACTOR,
            auto: true,
            meta: { productId: a.productId, adjustmentType: type, qty: delta },
          })
        : null;
      batch.write(ledgerCol.stock().doc(a.productId!), { productId: a.productId!, productName: name, ...next });
      batch.setSource(key, { sourceType: 'stock_adjustment', sourceId: doc.id, done: true, journalId: jid });
      return batch;
    });
    await clearException(ctx, key);
    return res.length ? 'posted' : 'skipped';
  } catch (err) {
    await recordException(ctx, key, 'stock_adjustment', doc.id, name, err);
    return 'failed';
  }
}

// ── Online orders that end without a sale, and payouts (Phase 2c) ────────────

interface OrderDocLite {
  orderNumber?: string;
  status?: string;
  settledSaleId?: string | null;
  subtotalCents?: number;
  deliveryFeeCents?: number;
  taxCents?: number;
  totalCents?: number;
  couponDiscountCents?: number;
  paymentMethod?: string;
  paymentStatus?: string;
  paymentReference?: string | null;
  processingFeeCents?: number;
  processingFeeMode?: 'CENTRAL' | 'OWN' | null;
  branchId?: string | null;
  deliveredAt?: Timestamp | null;
  updatedAt?: Timestamp | null;
}

/**
 * An online order closed WITHOUT a POS sale — "Mark collected" on a prepaid
 * order, or a delivery marked done from Delivery Orders — is a sale the books
 * would otherwise never see. It posts like one, on its delivery date:
 *   paid online      Dr Online payments clearing
 *   paid on delivery Dr the payment method's account
 *   still unpaid     Dr Trade receivables (PRD FB19), cleared by a later
 *                    ORDER_PAYMENT entry when the order is marked paid
 *   Cr revenue, delivery fee income, tax; Dr coupon discount.
 * An order settled into a POS sale (`settledSaleId`) is that sale's business.
 */
export async function postOnlineOrder(ctx: RunContext, doc: DocumentSnapshot): Promise<Outcome> {
  const o = doc.data() as OrderDocLite;
  if (o.status !== 'DELIVERED' || o.settledSaleId) return 'skipped';
  const when = tsDate(o.deliveredAt) ?? tsDate(o.updatedAt);
  if (!when) return 'skipped';
  const date = businessDateOf(when);
  if (date < ctx.settings.startDate!) return 'skipped';
  const key = `order_${doc.id}`;
  const stateRef = ledgerCol.sources().doc(key);
  const pre = (await stateRef.get()).data() ?? {};
  const paid = o.paymentStatus === 'COMPLETED';
  if (pre.revenueDone && (pre.paidDone || !paid)) {
    await clearException(ctx, key);
    return 'skipped';
  }
  const paidOnline = paid && (!!o.paymentReference || !!o.processingFeeMode);
  const method = o.paymentMethod ?? 'CASH';
  const moneyAccount = paidOnline ? ctx.sys('ONLINE_CLEARING') : ctx.receiptFor(method);
  const receivables = ctx.sys('RECEIVABLES');
  const ref = o.orderNumber ?? doc.id;
  const total = o.totalCents ?? 0;
  try {
    const res = await runPosting(async (t, batch) => {
      const st = (await t.get(stateRef)).data() ?? {};
      let revenueJid: string | null = st.revenueJournalId ?? null;
      let paidNow = !!st.paidDone;
      if (!st.revenueDone) {
        const lines = buildSaleLines({
          subtotalCents: o.subtotalCents ?? 0,
          discountCents: 0,
          couponDiscountCents: o.couponDiscountCents ?? 0,
          taxCents: o.taxCents ?? 0,
          totalCents: total,
          payments: [{ method: paid ? method : '__RECEIVABLE', amountCents: total, changeCents: 0, paidOnline }],
          isOnlineOrder: true,
          branchId: o.branchId ?? null,
          accounts: {
            revenue: ctx.sys('REVENUE_FOOD'),
            discounts: ctx.sys('DISCOUNTS'),
            taxOutput: ctx.sys('TAX_OUTPUT'),
            deliveryIncome: ctx.sys('DELIVERY_INCOME'),
            rounding: ctx.sys('ROUNDING'),
            onlineClearing: ctx.sys('ONLINE_CLEARING'),
            receiptFor: (m) => (m === '__RECEIVABLE' ? receivables : ctx.receiptFor(m)),
          },
        });
        // A store on its OWN Paystack keys keeps the customer-side processing
        // fee: it arrived with the payment, so it is the store's income.
        const ownFee =
          paidOnline && o.processingFeeMode === 'OWN'
            ? pairLines(ctx.sys('ONLINE_CLEARING'), ctx.sys('OTHER_INCOME'), o.processingFeeCents ?? 0)
            : null;
        revenueJid = lines
          ? batch.add({
              date,
              memo: `Online order ${ref} delivered${paid ? '' : ' (not yet paid)'}`,
              source: 'ONLINE_ORDER',
              sourceType: 'delivery_order',
              sourceId: doc.id,
              sourceRef: ref,
              lines: [...lines, ...(ownFee ?? [])],
              status: 'POSTED',
              createdBy: SYSTEM_ACTOR,
              auto: true,
              meta: { paid, paidOnline, paymentMethod: method },
            })
          : null;
        paidNow = paid;
      } else if (paid && !st.paidDone) {
        const lines = pairLines(moneyAccount, receivables, total, o.branchId ?? null);
        if (lines) {
          batch.add({
            date: todayDate(),
            memo: `Payment received for online order ${ref}`,
            source: 'ORDER_PAYMENT',
            sourceType: 'delivery_order',
            sourceId: doc.id,
            sourceRef: ref,
            lines,
            status: 'POSTED',
            createdBy: SYSTEM_ACTOR,
            auto: true,
          });
        }
        paidNow = true;
      } else {
        return null;
      }
      batch.setSource(key, {
        sourceType: 'delivery_order',
        sourceId: doc.id,
        revenueDone: true,
        revenueJournalId: revenueJid,
        paidDone: paidNow,
      });
      return batch;
    });
    await clearException(ctx, key);
    return res.length ? 'posted' : 'skipped';
  } catch (err) {
    await recordException(ctx, key, 'delivery_order', doc.id, ref, err);
    return 'failed';
  }
}

/** The platform's cut of an online payment (gross − net on a payout credit): an expense. */
export async function postPayoutCredit(ctx: RunContext, doc: DocumentSnapshot): Promise<Outcome> {
  const c = doc.data() as { grossCents?: number; netCents?: number; reference?: string; createdAt?: Timestamp };
  const when = tsDate(c.createdAt);
  if (!when) return 'skipped';
  const date = businessDateOf(when);
  if (date < ctx.settings.startDate!) return 'skipped';
  const fee = (c.grossCents ?? 0) - (c.netCents ?? 0);
  const key = `pcredit_${doc.id}`;
  const stateRef = ledgerCol.sources().doc(key);
  if ((await stateRef.get()).data()?.done) return 'skipped';
  const lines = pairLines('6410', ctx.sys('ONLINE_CLEARING'), fee);
  try {
    const res = await runPosting(async (t, batch) => {
      if ((await t.get(stateRef)).data()?.done) return null;
      const jid = lines
        ? batch.add({
            date,
            memo: `Sheez platform fee on online payment ${c.reference ?? ''}`.trim(),
            source: 'PLATFORM_FEE',
            sourceType: 'payout_credit',
            sourceId: doc.id,
            sourceRef: c.reference ?? null,
            lines,
            status: 'POSTED',
            createdBy: SYSTEM_ACTOR,
            auto: true,
          })
        : null;
      batch.setSource(key, { sourceType: 'payout_credit', sourceId: doc.id, done: true, journalId: jid });
      return batch;
    });
    await clearException(ctx, key);
    return res.length ? 'posted' : 'skipped';
  } catch (err) {
    await recordException(ctx, key, 'payout_credit', doc.id, c.reference ?? null, err);
    return 'failed';
  }
}

/**
 * A payout from the central gateway that SUCCEEDED moves the money out of
 * Online payments clearing into the account it landed in. A payout later
 * REVERSED by Paystack is reversed here too. FAILED payouts never moved money.
 */
export async function postPayout(ctx: RunContext, doc: DocumentSnapshot): Promise<Outcome> {
  const p = doc.data() as { status?: string; amountCents?: number; netCents?: number; reference?: string; settledAt?: Timestamp };
  const when = tsDate(p.settledAt);
  if (!when) return 'skipped';
  const date = businessDateOf(when);
  if (date < ctx.settings.startDate!) return 'skipped';
  const key = `payout_${doc.id}`;
  const stateRef = ledgerCol.sources().doc(key);
  const pre = (await stateRef.get()).data() ?? {};
  const wantPost = p.status === 'SUCCESS' && !pre.done;
  const wantReverse = p.status === 'REVERSED' && pre.journalId && !pre.reversed;
  if (!wantPost && !wantReverse) return 'skipped';
  const amount = p.netCents ?? p.amountCents ?? 0;
  try {
    const res = await runPosting(async (t, batch) => {
      const st = (await t.get(stateRef)).data() ?? {};
      if (p.status === 'SUCCESS' && !st.done) {
        const lines = pairLines(ctx.settings.payoutAccount, ctx.sys('ONLINE_CLEARING'), amount);
        const jid = lines
          ? batch.add({
              date,
              memo: `Payout received from online sales${p.reference ? ` (${p.reference})` : ''}`,
              source: 'PAYOUT',
              sourceType: 'payout',
              sourceId: doc.id,
              sourceRef: p.reference ?? null,
              lines,
              status: 'POSTED',
              createdBy: SYSTEM_ACTOR,
              auto: true,
            })
          : null;
        batch.setSource(key, { sourceType: 'payout', sourceId: doc.id, done: true, journalId: jid });
        return batch;
      }
      if (p.status === 'REVERSED' && st.journalId && !st.reversed) {
        const orig = await t.get(ledgerCol.journals().doc(st.journalId));
        if (orig.exists) {
          const j = orig.data() as JournalDoc;
          const revId = batch.add({
            date: todayDate(),
            memo: `Payout reversed by the gateway: reverses ${j.number}`,
            source: 'REVERSAL',
            sourceType: 'payout',
            sourceId: doc.id,
            sourceRef: p.reference ?? null,
            lines: reverseLines(j.lines),
            status: 'POSTED',
            createdBy: SYSTEM_ACTOR,
            auto: true,
            reverses: { id: orig.id, number: j.number },
          });
          batch.linkReversal(orig.id, revId);
        }
        batch.setSource(key, { reversed: true });
        return batch;
      }
      return null;
    });
    await clearException(ctx, key);
    return res.length ? 'posted' : 'skipped';
  } catch (err) {
    await recordException(ctx, key, 'payout', doc.id, p.reference ?? null, err);
    return 'failed';
  }
}

// ── Sweep ────────────────────────────────────────────────────────────────────

/**
 * Other modules that post from their own records (meal programmes) join the
 * sweep here instead of being imported, so this file does not depend on them
 * and a store without the module pays nothing. Each returns its own summary.
 */
type SweepExtension = (deadline: number) => Promise<{ truncated: boolean } & Record<string, unknown>>;
const sweepExtensions = new Map<string, SweepExtension>();
export function registerLedgerSweepExtension(name: string, fn: SweepExtension) {
  sweepExtensions.set(name, fn);
}

async function scan(
  collection: string,
  field: string,
  cursor: Date | null,
  deadline: number,
  handle: (doc: DocumentSnapshot) => Promise<Outcome>,
): Promise<{ counts: Counts; cursor: Date | null; truncated: boolean }> {
  const counts = zero();
  const since = new Date((cursor ?? new Date(0)).getTime() - OVERLAP_MS);
  let maxSeen = cursor;
  let last: DocumentSnapshot | null = null;
  let truncated = false;
  for (;;) {
    let q = getTenantRoot()
      .collection(collection)
      .where(field, '>=', Timestamp.fromDate(since))
      .orderBy(field, 'asc')
      .limit(PAGE);
    if (last) q = q.startAfter(last);
    const snap = await q.get();
    for (const d of snap.docs) {
      counts[await handle(d)]++;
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

async function retryExceptions(ctx: RunContext, deadline: number): Promise<Counts> {
  const counts = zero();
  const snap = await ledgerCol.exceptions().limit(100).get();
  snap.docs.forEach((d) => ctx.exceptionKeys.add(d.id));
  for (const e of snap.docs) {
    if (Date.now() > deadline) break;
    const { sourceType, sourceId } = e.data() as { sourceType: string; sourceId: string };
    const route: Record<string, [string, (c: RunContext, d: DocumentSnapshot) => Promise<Outcome>]> = {
      sale: ['sales', postSale],
      session: ['sessions', postTillClose],
      finance_transaction: ['finance_transactions', postFinanceTxn],
      vendor_invoice: ['vendor_invoices', postBill],
      vendor_invoice_payment: ['vendor_invoice_payments', postBillPayment],
      stock_adjustment: ['stock_adjustments', postStockMovement],
      delivery_order: ['delivery_orders', postOnlineOrder],
      payout_credit: ['payout_credits', postPayoutCredit],
      payout: ['payouts', postPayout],
    };
    if (!route[sourceType]) continue;
    const [coll, handler] = route[sourceType];
    const src = await getTenantRoot().collection(coll).doc(sourceId).get();
    if (!src.exists) {
      // The source is gone (deleted record): nothing left to post.
      await clearException(ctx, e.id);
      continue;
    }
    counts[await handler(ctx, src)]++;
  }
  return counts;
}

export const ledgerAutoPostService = {
  /**
   * Bring this tenant's ledger up to date. Safe to run concurrently with itself
   * (idempotent per source); stops at `budgetMs` and resumes from its cursor.
   */
  async syncTenant(opts: { budgetMs?: number } = {}) {
    const started = Date.now();
    const deadline = started + (opts.budgetMs ?? 40_000);
    const settings = await getSettings();
    if (!settings.initialized) return { status: 'not_set_up' as const };
    const ctx = new RunContext(settings);

    const retried = await retryExceptions(ctx, deadline);
    const sales = await scan('sales', 'updatedAt', settings.sweep.salesCursor, deadline, (d) => postSale(ctx, d));
    const sessions = await scan('sessions', 'closedAt', settings.sweep.sessionsCursor, deadline, (d) => postTillClose(ctx, d));
    const finance = await scan('finance_transactions', 'updatedAt', settings.sweep.financeCursor, deadline, (d) =>
      postFinanceTxn(ctx, d),
    );
    // Bills scan by updatedAt (a payment bumps it, which is only a re-check);
    // payments by paymentDate (they carry no updatedAt and are never edited).
    const bills = await scan('vendor_invoices', 'updatedAt', settings.sweep.billsCursor, deadline, (d) => postBill(ctx, d));
    const billPayments = await scan('vendor_invoice_payments', 'paymentDate', settings.sweep.billPaymentsCursor, deadline, (d) =>
      postBillPayment(ctx, d),
    );
    // Stock movements only exist in the books once stock tracking is on.
    const stock =
      settings.inventoryMode === 'PERPETUAL'
        ? await scan('stock_adjustments', 'createdAt', settings.sweep.stockCursor, deadline, (d) => postStockMovement(ctx, d))
        : { counts: zero(), cursor: null, truncated: false };
    const orders = await scan('delivery_orders', 'updatedAt', settings.sweep.ordersCursor, deadline, (d) =>
      postOnlineOrder(ctx, d),
    );
    const payoutCredits = await scan('payout_credits', 'createdAt', settings.sweep.payoutCreditsCursor, deadline, (d) =>
      postPayoutCredit(ctx, d),
    );
    const payouts = await scan('payouts', 'settledAt', settings.sweep.payoutsCursor, deadline, (d) => postPayout(ctx, d));
    const extensions: Record<string, unknown> = {};
    let extensionsTruncated = false;
    for (const [name, fn] of sweepExtensions) {
      try {
        const r = await fn(deadline);
        extensions[name] = r;
        extensionsTruncated = extensionsTruncated || r.truncated;
      } catch (err) {
        // An extension must never stop the store's own books from posting.
        extensions[name] = { error: err instanceof Error ? err.message : String(err) };
        console.error(`[ledger] sweep extension ${name} failed`, err);
      }
    }
    const summary = {
      retried,
      extensions,
      sales: sales.counts,
      sessions: sessions.counts,
      finance: finance.counts,
      bills: bills.counts,
      billPayments: billPayments.counts,
      stock: stock.counts,
      orders: orders.counts,
      payoutCredits: payoutCredits.counts,
      payouts: payouts.counts,
      truncated:
        sales.truncated ||
        sessions.truncated ||
        finance.truncated ||
        bills.truncated ||
        billPayments.truncated ||
        stock.truncated ||
        orders.truncated ||
        payoutCredits.truncated ||
        payouts.truncated ||
        extensionsTruncated,
      durationMs: Date.now() - started,
      outstandingExceptions: ctx.exceptionKeys.size,
    };
    const toTs = (d: Date | null) => (d ? Timestamp.fromDate(d) : null);
    await ledgerCol.settings().set(
      {
        sweep: {
          ...(sales.cursor ? { salesCursor: toTs(sales.cursor) } : {}),
          ...(sessions.cursor ? { sessionsCursor: toTs(sessions.cursor) } : {}),
          ...(finance.cursor ? { financeCursor: toTs(finance.cursor) } : {}),
          ...(bills.cursor ? { billsCursor: toTs(bills.cursor) } : {}),
          ...(billPayments.cursor ? { billPaymentsCursor: toTs(billPayments.cursor) } : {}),
          ...(stock.cursor ? { stockCursor: toTs(stock.cursor) } : {}),
          ...(orders.cursor ? { ordersCursor: toTs(orders.cursor) } : {}),
          ...(payoutCredits.cursor ? { payoutCreditsCursor: toTs(payoutCredits.cursor) } : {}),
          ...(payouts.cursor ? { payoutsCursor: toTs(payouts.cursor) } : {}),
          lastRunAt: FieldValue.serverTimestamp(),
          lastRunSummary: summary,
        },
      },
      { merge: true },
    );
    return { status: 'ok' as const, ...summary };
  },

  /**
   * An expense/income was deleted (hard delete in finance-transaction.service):
   * reverse whatever it had posted. No-op unless the tenant has accounting on
   * and set up. Never throws — the delete already happened.
   */
  async onFinanceTransactionDeleted(id: string, actor: Actor) {
    try {
      if (!(await featureFlagService.isEnabled(ACCOUNTING_FEATURE_KEY, {}))) return;
      const settings = await getSettings();
      if (!settings.initialized) return;
      const key = `ftx_${id}`;
      const stateRef = ledgerCol.sources().doc(key);
      await runPosting(async (t, batch) => {
        const st = (await t.get(stateRef)).data();
        if (!st?.journalId) return null;
        const orig = await t.get(ledgerCol.journals().doc(st.journalId));
        if (orig.exists) {
          const j = orig.data() as JournalDoc;
          const revId = batch.add({
            date: todayDate(),
            memo: `Reverses ${j.number}: the ${j.source === 'INCOME' ? 'income' : 'expense'} entry was deleted`,
            source: 'REVERSAL',
            sourceType: 'finance_transaction',
            sourceId: id,
            sourceRef: j.sourceRef,
            lines: reverseLines(j.lines),
            status: 'POSTED',
            createdBy: actor,
            auto: true,
            reverses: { id: orig.id, number: j.number },
          });
          batch.linkReversal(orig.id, revId);
        }
        batch.setSource(key, { journalId: null, fingerprint: 'deleted', deleted: true });
        return batch;
      });
    } catch (err) {
      console.error(`[ledger] reversing deleted finance transaction ${id} failed:`, (err as Error).message);
      await ledgerCol.exceptions().doc(`ftxdel_${id}`).set(
        {
          sourceType: 'finance_transaction_deleted',
          sourceId: id,
          sourceRef: null,
          message: `Deleted entry could not be reversed: ${(err as Error).message}. Post a manual reversal.`,
          attempts: FieldValue.increment(1),
          firstSeenAt: FieldValue.serverTimestamp(),
          lastSeenAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      ).catch(() => undefined);
    }
  },

  /**
   * Every tenant with the feature ON and its books set up. Driven by the
   * `ledgerSweep` Cloud Function via `/api/internal/accounting/sweep`.
   */
  async sweepAll() {
    const tenants = await appDb().collection('tenants').get();
    const results: Array<{ tenantId: string; status: string; detail?: unknown }> = [];
    let failed = 0;
    for (const t of tenants.docs) {
      const data = t.data() as { status?: string; slug?: string };
      if (data.status === 'SUSPENDED' || data.status === 'ARCHIVED' || isPlatformTenantData(data)) continue;
      const r = await tenantStorage.run({ tenantId: t.id, tenantSlug: data.slug ?? '' }, async () => {
        try {
          if (!(await featureFlagService.isEnabled(ACCOUNTING_FEATURE_KEY, {}))) return null;
          return await this.syncTenant({ budgetMs: 40_000 });
        } catch (err) {
          failed++;
          return { status: 'error', message: (err as Error).message };
        }
      });
      if (r) {
        const outstanding = (r as { outstandingExceptions?: number }).outstandingExceptions ?? 0;
        if (outstanding > 0) failed++;
        results.push({ tenantId: t.id, status: r.status, detail: r });
      }
    }
    return { tenants: results.length, failed, results };
  },
};

export { RunContext };
