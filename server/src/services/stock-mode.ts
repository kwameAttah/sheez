import { FieldValue } from 'firebase-admin/firestore';
import { getTenantRoot, getBranchId } from '../lib/tenant-context.js';
import { branchService } from './branch.service.js';

export type StockMode = 'SHARED' | 'PER_BRANCH';

/**
 * Stock storage strategy:
 *  - SHARED (default): one pool on `products.quantity` — unchanged legacy behaviour.
 *  - PER_BRANCH: each branch tracks its own quantity in
 *    `product_stock/{branchId}__{productId}` while the product doc remains the
 *    shared catalog (name/price/sku). The product's `quantity` is then only a
 *    seed default.
 */
export async function getStockMode(): Promise<StockMode> {
  return (await branchService.getConfig()).stockMode;
}

export function productStockCollection() {
  return getTenantRoot().collection('product_stock');
}

export function productStockRef(productId: string, branchId: string = getBranchId()) {
  return productStockCollection().doc(`${branchId}__${productId}`);
}

/**
 * Seed per-branch stock for one branch from the products catalog's current
 * `quantity`/`minStock`. Used when an admin first switches a tenant to
 * PER_BRANCH (seeds the default branch) so the active branch isn't empty.
 * Idempotent: only writes stock docs that don't already exist.
 */
export async function seedBranchStockFromCatalog(branchId: string) {
  const productsSnap = await getTenantRoot().collection('products').get();
  let batch = getTenantRoot().firestore.batch();
  let ops = 0;
  for (const doc of productsSnap.docs) {
    const ref = productStockRef(doc.id, branchId);
    if ((await ref.get()).exists) continue;
    const d = doc.data() as { quantity?: number; minStock?: number };
    batch.set(ref, {
      branchId,
      productId: doc.id,
      quantity: d.quantity ?? 0,
      minStock: d.minStock ?? 0,
      updatedAt: FieldValue.serverTimestamp(),
    });
    if (++ops >= 400) {
      await batch.commit();
      batch = getTenantRoot().firestore.batch();
      ops = 0;
    }
  }
  if (ops > 0) await batch.commit();
}

/**
 * Whether a product's stock should be tracked right now: the tenant-wide master
 * switch (`settings.stockTrackingEnabled`) AND the product's own `trackStock`
 * flag. Both default on, so an item is tracked unless someone explicitly opted it
 * (or the whole tenant) out. When this is false the POS must not decrement/restore
 * its stock, must not block selling it at 0, and must exclude it from low-stock
 * alerts. Mirrored verbatim on the Flutter client (`Product.tracksStock`).
 */
export function productTracksStock(
  globalEnabled: boolean,
  product: { trackStock?: boolean },
): boolean {
  return globalEnabled && product.trackStock !== false;
}
