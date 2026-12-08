// Dashboard field-level visibility — the authoritative half of the per-widget
// dashboard RBAC. The client hides cards it can't show, but hiding a card does
// NOT stop a curious user from reading the raw figure straight off the API, so
// the SERVER must also strip the data. This module holds that mapping as a pure
// function (no Firestore imports) so it stays trivially unit-testable and is the
// single source of truth for which permission key gates which stat.
//
// Keep in lockstep with the `dashboard.*` keys in `constants/permissions.ts`
// and the card gating in the Flutter dashboard page.

export const DASHBOARD_DATA_KEYS = {
  /** Today's sales total + transaction count + the open session's takings. */
  salesToday: 'dashboard.sales_today',
  /** Week-to-date and month-to-date sales totals (the sensitive business view). */
  salesTrends: 'dashboard.sales_trends',
  /** Low-stock alert count. */
  lowStock: 'dashboard.low_stock',
  /** Top-products widget (its own endpoint is guarded by this key too). */
  topProducts: 'dashboard.top_products',
} as const;

/**
 * Drill-down endpoints behind the tappable stat cards, and the key that guards
 * each one.
 *
 * The rule: **a card's detail view is gated by the SAME key as the figure on the
 * card** — never by the permission of the page it happens to resemble. Guarding
 * `/dashboard/today` on `sales.view`, or `/dashboard/low-stock` on
 * `inventory.view`, would 403 a role that legitimately sees the card (a CASHIER
 * holds `dashboard.sales_today` but need not hold `sales.view`), and guarding it
 * on anything looser would hand out a figure the card itself withholds.
 *
 * Consumed by `dashboard.routes.ts` and pinned by
 * `scripts/test-dashboard-permissions.ts`.
 */
export const DASHBOARD_DRILLDOWN_GUARDS = {
  /** Detail behind "Today's sales" and "Transactions". */
  '/today': DASHBOARD_DATA_KEYS.salesToday,
  /** Detail behind "This week". */
  '/week': DASHBOARD_DATA_KEYS.salesTrends,
  /** Detail behind "Low stock". */
  '/low-stock': DASHBOARD_DATA_KEYS.lowStock,
} as const;

export interface RawDashboardStats {
  todaySales: number;
  weekSales: number;
  monthSales: number;
  todayTransactions: number;
  activeProducts: number;
  lowStockCount: number;
  activeSession: {
    id: string;
    sessionNumber: string;
    openedBy: string | null;
    openedAt: Date;
    totalSales: number;
    totalTransactions: number;
  } | null;
}

/**
 * Return a copy of [stats] with every figure the caller may not see replaced by
 * `null`. Session identity (number, who opened it, how many sales) stays — only
 * the money on it is a sales figure — so a role with `dashboard.view` but no
 * sales key still sees "a session is open" without the takings. `activeProducts`
 * is not surfaced on any card and is never gated.
 *
 * [permittedKeys] must be the caller's fully-resolved key set — for ADMIN /
 * SYSTEM_ADMIN that is every key, so they always see everything.
 */
export function filterDashboardStats(stats: RawDashboardStats, permittedKeys: Set<string>) {
  const can = (k: string) => permittedKeys.has(k);
  const seesToday = can(DASHBOARD_DATA_KEYS.salesToday);
  const seesTrends = can(DASHBOARD_DATA_KEYS.salesTrends);
  const seesLowStock = can(DASHBOARD_DATA_KEYS.lowStock);

  return {
    ...stats,
    todaySales: seesToday ? stats.todaySales : null,
    todayTransactions: seesToday ? stats.todayTransactions : null,
    weekSales: seesTrends ? stats.weekSales : null,
    monthSales: seesTrends ? stats.monthSales : null,
    lowStockCount: seesLowStock ? stats.lowStockCount : null,
    activeSession:
      stats.activeSession === null
        ? null
        : { ...stats.activeSession, totalSales: seesToday ? stats.activeSession.totalSales : null },
  };
}
