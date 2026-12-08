/**
 * Branch menus: which branches a category is sold at.
 *
 * A category may carry `branchIds`. Absent, null or empty means "sold at every
 * branch", so a store that never set it is unchanged and nothing needs a
 * backfill. The till of a branch shows only the categories sold there, and only
 * the products in them. A product with no category shows everywhere.
 *
 * It narrows what the TILL lists. The catalogue (Products, Categories,
 * Inventory, the online store, reports) stays whole, and the sale path does not
 * read it.
 *
 * The app holds the same rule for its offline cache
 * (`categorySoldAtBranch` in `models/category.dart`); keep the two in step.
 */

/** A stored or submitted list, cleaned: trimmed, de-duplicated, null when empty. */
export function cleanBranchIds(value: unknown): string[] | null {
  if (!Array.isArray(value)) return null;
  const out: string[] = [];
  for (const v of value) {
    if (typeof v !== 'string') continue;
    const id = v.trim();
    if (id && !out.includes(id)) out.push(id);
  }
  return out.length > 0 ? out : null;
}

/** True when a category with these `branchIds` is sold at `branchId`. */
export function categorySoldAtBranch(branchIds: unknown, branchId: string): boolean {
  const ids = cleanBranchIds(branchIds);
  return ids === null || ids.includes(branchId);
}
