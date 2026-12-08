#!/usr/bin/env tsx
/**
 * Pure invariant test for PER-WIDGET DASHBOARD VISIBILITY (RBAC).
 *
 * The dashboard used to hand every authenticated user the whole store's figures
 * — a cashier could read the weekly takings straight off `GET /api/dashboard`.
 * The fix gives each stat its own `dashboard.*` permission and strips withheld
 * figures on the SERVER (client card-hiding is only UX). This test pins the two
 * halves of that contract so a future edit can't silently re-open the leak:
 *
 *   - the catalog: the four data keys exist under the "Dashboard" group
 *   - the seeding: OWNER/MANAGER get all four; a CASHIER keeps only "today"
 *     (sales_today) and never gets weekly/monthly, low-stock or top-products
 *     by default; DRIVER/KITCHEN get none
 *   - the stripping: filterDashboardStats() nulls exactly the figures the
 *     caller's key set doesn't cover — and always keeps session identity while
 *     withholding its takings from a role without sales_today
 *
 * Pure (no Firestore) — run directly:  npx tsx scripts/test-dashboard-permissions.ts
 */
import { permissionDefs, roleMatrix } from '../src/constants/permissions.js';
import {
  DASHBOARD_DATA_KEYS,
  DASHBOARD_DRILLDOWN_GUARDS,
  filterDashboardStats,
  type RawDashboardStats,
} from '../src/lib/dashboard-visibility.js';

let failures = 0;
function check(name: string, cond: boolean) {
  if (cond) {
    console.log(`  ✓ ${name}`);
  } else {
    failures++;
    console.error(`  ✗ ${name}`);
  }
}

const KEYS = Object.values(DASHBOARD_DATA_KEYS);
const roleKeys = (role: string) =>
  new Set(roleMatrix.find((r) => r.role === role)?.keys ?? []);

console.log('\n1. Catalog — the four data keys live under the Dashboard group');
{
  const byKey = new Map(permissionDefs.map((d) => [d.key, d]));
  check('dashboard.view still present', byKey.has('dashboard.view'));
  for (const k of KEYS) {
    check(`${k} is defined`, byKey.has(k));
    check(`${k} is grouped "Dashboard"`, byKey.get(k)?.group === 'Dashboard');
  }
}

console.log('\n2. Default seeding per role (roleMatrix)');
{
  const owner = roleKeys('OWNER');
  const manager = roleKeys('MANAGER');
  const cashier = roleKeys('CASHIER');
  const driver = roleKeys('DRIVER');
  const kitchen = roleKeys('KITCHEN');
  const sysadmin = roleKeys('SYSTEM_ADMIN');

  check('OWNER gets all four', KEYS.every((k) => owner.has(k)));
  check('MANAGER gets all four', KEYS.every((k) => manager.has(k)));
  check('SYSTEM_ADMIN gets all four', KEYS.every((k) => sysadmin.has(k)));

  check('CASHIER gets sales_today', cashier.has(DASHBOARD_DATA_KEYS.salesToday));
  check(
    'CASHIER does NOT get weekly/monthly',
    !cashier.has(DASHBOARD_DATA_KEYS.salesTrends)
  );
  check('CASHIER does NOT get low-stock', !cashier.has(DASHBOARD_DATA_KEYS.lowStock));
  check(
    'CASHIER does NOT get top-products',
    !cashier.has(DASHBOARD_DATA_KEYS.topProducts)
  );
  check(
    'CASHIER is not accidentally granted the dashboard page',
    !cashier.has('dashboard.view')
  );

  check('DRIVER gets none of the four', KEYS.every((k) => !driver.has(k)));
  check('KITCHEN gets none of the four', KEYS.every((k) => !kitchen.has(k)));
}

console.log('\n3. Server stripping — filterDashboardStats() nulls the right figures');
{
  const sample: RawDashboardStats = {
    todaySales: 8,
    weekSales: 5267,
    monthSales: 12000,
    todayTransactions: 3,
    activeProducts: 42,
    lowStockCount: 0,
    activeSession: {
      id: 's1',
      sessionNumber: '20260723-0001',
      openedBy: 'Rebbeca',
      openedAt: new Date(0),
      totalSales: 8,
      totalTransactions: 3,
    },
  };

  // Owner-like: holds everything → nothing stripped.
  const full = filterDashboardStats(sample, new Set(KEYS));
  check('full access keeps todaySales', full.todaySales === 8);
  check('full access keeps weekSales', full.weekSales === 5267);
  check('full access keeps monthSales', full.monthSales === 12000);
  check('full access keeps lowStockCount', full.lowStockCount === 0);
  check('full access keeps session takings', full.activeSession?.totalSales === 8);

  // Cashier default: sales_today only → today stays, the rest is withheld.
  const cashier = filterDashboardStats(
    sample,
    new Set(['dashboard.view', DASHBOARD_DATA_KEYS.salesToday])
  );
  check('cashier keeps todaySales', cashier.todaySales === 8);
  check('cashier keeps todayTransactions', cashier.todayTransactions === 3);
  check('cashier weekSales withheld (null)', cashier.weekSales === null);
  check('cashier monthSales withheld (null)', cashier.monthSales === null);
  check('cashier lowStockCount withheld (null)', cashier.lowStockCount === null);
  check('cashier keeps session identity', cashier.activeSession?.sessionNumber === '20260723-0001');
  check('cashier keeps session takings (has sales_today)', cashier.activeSession?.totalSales === 8);
  check('activeProducts is never gated', cashier.activeProducts === 42);

  // Trends-only viewer: sees week/month but NOT today or session takings.
  const trends = filterDashboardStats(
    sample,
    new Set(['dashboard.view', DASHBOARD_DATA_KEYS.salesTrends])
  );
  check('trends-only keeps weekSales', trends.weekSales === 5267);
  check('trends-only withholds todaySales', trends.todaySales === null);
  check('trends-only withholds session takings', trends.activeSession?.totalSales === null);

  // No data keys: every figure withheld, session identity still present.
  const none = filterDashboardStats(sample, new Set(['dashboard.view']));
  check('empty keeps NO figures', none.todaySales === null && none.weekSales === null && none.lowStockCount === null);
  check('empty still shows the session exists', none.activeSession?.sessionNumber === '20260723-0001');
  check('empty withholds session takings', none.activeSession?.totalSales === null);

  // A closed store (no open session) never throws.
  const noSession = filterDashboardStats({ ...sample, activeSession: null }, new Set(KEYS));
  check('null session stays null', noSession.activeSession === null);
}

console.log('\n4. Stat-card drill-downs — each detail view carries its card\'s own key');
{
  // The stat cards are tappable: each opens the detail behind its figure. The
  // trap is guarding those endpoints by the page the detail resembles
  // (`sales.view` for today's receipts, `inventory.view` for low stock) — that
  // 403s a CASHIER on a card they are looking at, because the default role
  // matrix gives them `dashboard.sales_today` and NOT `sales.view`. Pin the
  // mapping so a future edit can't drift it either way.
  check(
    '/today is gated by dashboard.sales_today',
    DASHBOARD_DRILLDOWN_GUARDS['/today'] === DASHBOARD_DATA_KEYS.salesToday
  );
  check(
    '/week is gated by dashboard.sales_trends',
    DASHBOARD_DRILLDOWN_GUARDS['/week'] === DASHBOARD_DATA_KEYS.salesTrends
  );
  check(
    '/low-stock is gated by dashboard.low_stock',
    DASHBOARD_DRILLDOWN_GUARDS['/low-stock'] === DASHBOARD_DATA_KEYS.lowStock
  );

  const guards = Object.values(DASHBOARD_DRILLDOWN_GUARDS) as string[];
  check('every drill-down guard is a real dashboard data key', guards.every((g) => KEYS.includes(g as (typeof KEYS)[number])));

  // The scenario the mapping exists for, spelled out.
  const cashier = roleKeys('CASHIER');
  check(
    'CASHIER can open the today drill-down (holds its guard)',
    cashier.has(DASHBOARD_DRILLDOWN_GUARDS['/today'])
  );
  check(
    'CASHIER cannot open the week drill-down (no trends key)',
    !cashier.has(DASHBOARD_DRILLDOWN_GUARDS['/week'])
  );
  check(
    'CASHIER cannot open the low-stock drill-down (no low-stock key)',
    !cashier.has(DASHBOARD_DRILLDOWN_GUARDS['/low-stock'])
  );

  const driver = roleKeys('DRIVER');
  check(
    'DRIVER can open none of the drill-downs',
    guards.every((g) => !driver.has(g))
  );
}

if (failures > 0) {
  console.error(`\n✗ ${failures} check(s) failed.\n`);
  process.exit(1);
}
console.log('\n✓ All dashboard-permission invariants hold.\n');
