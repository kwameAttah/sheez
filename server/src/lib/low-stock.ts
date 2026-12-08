/**
 * The low-stock rule, in one place.
 *
 * Three things have to agree on what "low stock" means, and when they drifted
 * apart the dashboard told a store it had 147 products running out while the
 * Inventory page said 8. The other 139 were cooked dishes — Main Meals, Soups,
 * Sides — sitting at `quantity 0, minStock 0` with `trackStock: false`, which is
 * exactly the resting state of an item a restaurant never counts. `0 <= 0` is
 * true, so they all looked "out of stock".
 *
 * The three consumers:
 *   - the `onProductWritten` trigger in functions/src/triggers/low-stock.ts,
 *     which maintains the `aggregates/low_stock_items` markers the dashboard
 *     counts. It CANNOT import this (separate package), so it mirrors the rule
 *     verbatim — change one, change the other.
 *   - scripts/reconcile-low-stock-markers.ts, which repairs those markers.
 *   - reportsService.lowStock()'s live-scan fallback.
 *
 * Deliberately PRODUCT-LEVEL only. The tenant-wide master switch
 * (`settings.stockTrackingEnabled`) is applied at READ time instead — the
 * trigger has no cheap way to know it, and flipping it must not require
 * rewriting every marker in the tenant. Callers that surface low stock already
 * short-circuit on it (dashboardService.getStats, reportsService.lowStock).
 */
export interface LowStockCandidate {
  isActive?: boolean;
  /** Per-product opt-out. Absent means tracked — see productTracksStock(). */
  trackStock?: boolean;
  quantity?: number;
  minStock?: number;
}

export function isLowStockProduct(p: LowStockCandidate): boolean {
  // The two flags are compared DIFFERENTLY, on purpose.
  //
  // `isActive === true` (strict): every other consumer selects products with
  // `where('isActive', '==', true)`, and a Firestore equality never matches a
  // document missing the field. A product with no `isActive` is already
  // invisible to the Inventory page and the active-product count, so it must be
  // invisible here too — treating it as active would mint markers for products
  // nobody can see.
  //
  // `trackStock !== false` (lenient): this one is only ever read off the doc,
  // never queried, and it post-dates most products. Absent means tracked —
  // the same reading as productTracksStock() in services/stock-mode.ts.
  if (p.isActive !== true) return false;
  if (p.trackStock === false) return false;
  return (p.quantity ?? 0) <= (p.minStock ?? 0);
}
