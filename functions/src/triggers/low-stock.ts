import { onDocumentWritten } from 'firebase-functions/v2/firestore';
import { logger } from 'firebase-functions/v2';
import { FieldValue } from 'firebase-admin/firestore';
import { db } from '../lib/admin';

/**
 * Maintains a flat low-stock list for each tenant:
 *   /tenants/{tenantId}/aggregates/low_stock_items/{productId}
 *
 * Listens on every product write (create / update / delete) and either
 * upserts the marker doc (when stock dips at or below minStock) or removes
 * it. The marker carries a snapshot of name/sku/quantity/minStock so the
 * dashboard can render the list without joining back to the product.
 *
 * Idempotent by construction: each invocation overwrites or deletes a single
 * deterministic doc, so retries don't drift the state.
 */
export const onProductWritten = onDocumentWritten(
  {
    document: 'tenants/{tenantId}/products/{productId}',
    region: 'us-central1',
    database: 'default',
  },
  async (event) => {
    const tenantId = event.params.tenantId;
    const productId = event.params.productId;
    const after = event.data?.after?.data();

    const markerRef = db
      .collection('tenants')
      .doc(tenantId)
      .collection('aggregates')
      .doc('low_stock_items')
      .collection('items')
      .doc(productId);

    try {
      // Product deleted → remove the low-stock marker if present.
      if (!after) {
        await markerRef.delete().catch(() => {});
        return;
      }

      const quantity = (after.quantity as number) ?? 0;
      const minStock = (after.minStock as number) ?? 0;

      // MIRROR of isLowStockProduct() in server/src/lib/low-stock.ts — this is a
      // separate package and cannot import it. Change one, change the other.
      //
      // `trackStock !== false` is the half that was missing: a restaurant's
      // cooked dishes are opted out of stock counting and rest at quantity 0 /
      // minStock 0, so `0 <= 0` flagged every one of them. One store showed 147
      // "low stock" products when only 8 were real.
      //
      // Note the two flags are compared differently: `isActive === true` is
      // strict because every reader selects with `where('isActive','==',true)`
      // and that never matches a missing field, while `trackStock !== false` is
      // lenient because it post-dates most products and absent means tracked.
      const isLowStock =
        after.isActive === true && after.trackStock !== false && quantity <= minStock;

      if (!isLowStock) {
        await markerRef.delete().catch(() => {});
        return;
      }

      await markerRef.set({
        productId,
        name: after.name ?? null,
        sku: after.sku ?? null,
        quantity,
        minStock,
        deficit: minStock - quantity,
        categoryId: after.categoryId ?? null,
        categoryName: after.categoryName ?? null,
        updatedAt: FieldValue.serverTimestamp(),
      });
    } catch (err) {
      logger.error('low-stock failed', { tenantId, productId, error: err });
      throw err;
    }
  }
);
