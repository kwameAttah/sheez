import { categoryService } from './category.service.js';
import { productService } from './product.service.js';
import { modifierService } from './modifier.service.js';
import { settingsService } from './settings.service.js';

export interface MenuVisibilityOpts {
  productIdFilter?: string[] | null;
  includeBuckets?: boolean;
}

/**
 * WHICH PRODUCTS A CUSTOMER OUTSIDE THE SHOP MAY SEE — the one predicate.
 *
 * Returns the full product DTOs (so a caller that needs stock or SKU still has
 * them) already filtered by every rule that decides public visibility: active,
 * not gift-only, not private-only, and not sitting in a buckets category the
 * caller hasn't opted into. Extracted so the storefront menu below and the
 * Asetena marketplace menu (services/marketplace.service.ts) answer the
 * question identically — an item hidden from the storefront must not become
 * orderable over WhatsApp because a second copy of these rules drifted.
 */
export async function listPublicVisibleProducts(opts?: MenuVisibilityOpts) {
  const categories = await categoryService.list(false);
  const bucketCategoryIds = new Set(
    categories.filter((c) => ((c as any).isBuckets ?? false) === true).map((c) => c.id),
  );

  const productsResult = await productService.list({ isActive: true, giftOnly: false, limit: 1000 });
  let products = productsResult.data;
  if (opts?.productIdFilter) {
    // Private path: the day's whitelist decides everything — keep whatever is
    // whitelisted (privateOnly items included).
    const allowed = new Set(opts.productIdFilter);
    products = products.filter((p) => allowed.has(p.id));
  } else {
    // Public path: hide products flagged private-only (they only ever appear in
    // private link menus / whitelisted daily menus).
    products = products.filter((p) => !(p as any).privateOnly);
  }
  // Buckets stay out unless the caller opts in. The public /menu opts in only
  // when the tenant is entitled + toggled on; the private daily menu never does.
  if (!opts?.includeBuckets) {
    products = products.filter((p) => !(p.categoryId && bucketCategoryIds.has(p.categoryId)));
  }

  return { categories, products, bucketCategoryIds };
}

/**
 * The categorized storefront menu (active products grouped by category, with
 * modifier groups when the tenant enables modifiers). Shared by the public
 * storefront `/menu` and the private pre-order `/menu?date=` (which passes the
 * day's `productIdFilter`). Preserves the exact API shape the customer SPA
 * expects: `modifierGroups: [{ modifierGroup: {...}, sortOrder }]`.
 */
export async function buildCategorizedMenu(opts?: MenuVisibilityOpts) {
  const { categories, products } = await listPublicVisibleProducts(opts);

  const settings = await settingsService.get();
  const modifiersEnabled = (settings as any).modifiersEnabled ?? false;

  let productModifiersMap: Record<string, any[]> = {};
  if (modifiersEnabled) {
    const allProductIds = products.map((p) => p.id);
    const groupsByProduct = await modifierService.getProductsModifiersBatch(allProductIds);
    productModifiersMap = Object.fromEntries(
      Object.entries(groupsByProduct).map(([pid, groups]) => [
        pid,
        groups.map((g, i) => ({ modifierGroup: g, sortOrder: i })),
      ]),
    );
  }

  const mapProduct = (p: any) => ({
    id: p.id,
    name: p.name,
    description: p.description,
    sellingPrice: Number(p.sellingPrice),
    image: p.image,
    ...(modifiersEnabled && productModifiersMap[p.id]
      ? { modifierGroups: productModifiersMap[p.id] }
      : {}),
  });

  let categorizedMenu = categories
    .map((category) => ({
      id: category.id,
      name: category.name,
      color: category.color,
      sortOrder: category.sortOrder,
      // The POS "main menu" this category sits under (null = ungrouped). The
      // storefront's "Menu sections" layout mirrors the till with it.
      group: (category as any).group ?? null,
      isBuckets: (category as any).isBuckets ?? false,
      products: products.filter((p) => p.categoryId === category.id).map(mapProduct),
    }))
    .filter((cat) => cat.products.length > 0);

  // Belt and braces: listPublicVisibleProducts has already dropped the ITEMS of
  // an opted-out buckets category, so such a category is empty by the line
  // above. Kept so the category-level rule stays visible at the shape it applies
  // to, and so a future caller that supplies its own product list is still safe.
  if (!opts?.includeBuckets) {
    categorizedMenu = categorizedMenu.filter((cat) => !cat.isBuckets);
  }

  const uncategorized = products.filter((p) => !p.categoryId).map(mapProduct);

  return { categories: categorizedMenu, uncategorized };
}
