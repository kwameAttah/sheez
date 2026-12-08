/**
 * sheez Cloud Functions entry.
 *
 * Triggers (Phase 3 — Firestore aggregation):
 *   - onSaleCreated              — daily/today sales rollup
 *   - onProductWritten           — low-stock marker maintenance
 *   - onFinanceTransactionCreated — per-month finance rollup
 *   - payoutSweep                — hourly automatic momo payouts (scheduled)
 *   - abandonedOrderSweep        — cancels pay-online orders nobody paid for (scheduled)
 *
 * The HTTPS API (Express app) lives in /server and is deployed separately;
 * Firebase Hosting rewrites `/api/**` to it. Adding it to this Functions
 * codebase is a follow-up once the Vercel cutover is on the hot path.
 */
export { onSaleCreated } from './triggers/sales-rollup';
export { onProductWritten } from './triggers/low-stock';
export { onFinanceTransactionCreated } from './triggers/finance-rollup';
export { payoutSweep } from './triggers/payout-sweep';
export { abandonedOrderSweep } from './triggers/abandoned-order-sweep';
export { graceReminderSweep } from './triggers/grace-reminder-sweep';
export { ledgerSweep } from './triggers/ledger-sweep';
