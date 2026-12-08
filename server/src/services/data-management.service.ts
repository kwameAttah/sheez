import { FieldValue } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';

export type DataCategory =
  | 'sales'
  | 'customers'
  | 'delivery_orders'
  | 'analytics'
  | 'inventory'
  | 'products'
  | 'kitchen'
  | 'finance'
  | 'sms'
  | 'feedback'
  | 'coupons'
  | 'media';

interface PurgeResult {
  category: string;
  deleted: number;
}

interface ArchiveResult {
  category: string;
  archived: number;
}

/** Per-category collection groupings (mirrors the hard-purge `purge()` switch,
 *  without the cross-category nullify cascades — a soft archive stays reversible
 *  by leaving references intact). `primary` matches `getCounts()` so the
 *  reported archived count lines up with what the UI showed. */
interface CategoryColls {
  primary: string;
  collections: string[];
  subcollections: { parent: string; sub: string }[];
}

const CATEGORY_COLLECTIONS: Record<DataCategory, CategoryColls> = {
  feedback: {
    primary: 'feedback_submissions',
    collections: ['feedback_submissions'],
    subcollections: [{ parent: 'feedback_submissions', sub: 'responses' }],
  },
  sms: {
    primary: 'sms_messages',
    collections: [
      'sms_messages',
      'sms_campaign_segments',
      'sms_campaigns',
      'sms_audit_logs',
      'sms_usage_daily',
      'sms_templates',
    ],
    subcollections: [],
  },
  coupons: {
    primary: 'coupons',
    collections: [
      'coupon_redemptions',
      'coupon_validation_logs',
      'coupon_audit_logs',
      'coupons',
    ],
    subcollections: [],
  },
  finance: {
    primary: 'finance_transactions',
    collections: [
      'vendor_invoice_payments',
      'vendor_invoices',
      'petty_cash',
      'daily_cash_records',
      'budgets',
      'finance_transactions',
    ],
    subcollections: [],
  },
  sales: {
    primary: 'sales',
    collections: ['tax_collected', 'sales', 'sessions'],
    subcollections: [
      { parent: 'sales', sub: 'items' },
      { parent: 'sales', sub: 'payments' },
    ],
  },
  delivery_orders: {
    primary: 'delivery_orders',
    collections: ['delivery_order_status_history', 'delivery_orders'],
    subcollections: [{ parent: 'delivery_orders', sub: 'items' }],
  },
  // Storefront ("Online store") traffic analytics — the visit/funnel events that
  // power the public-link dashboard. Standalone log collection: no cascades, so
  // archive/restore is a clean copy-out/copy-back.
  analytics: {
    primary: 'public_link_visits',
    collections: ['public_link_visits'],
    subcollections: [],
  },
  inventory: {
    primary: 'stock_adjustments',
    collections: ['stock_adjustments'],
    subcollections: [],
  },
  customers: {
    primary: 'customers',
    collections: ['customer_segment_members', 'customer_addresses', 'customers'],
    subcollections: [],
  },
  kitchen: {
    primary: 'preparations',
    collections: [
      'waste_logs',
      'preparations',
      'recipe_ingredients',
      'recipes',
      'ingredient_purchases',
      'kitchen_ingredient_stock',
      'ingredients',
      'kitchens',
    ],
    subcollections: [],
  },
  products: {
    primary: 'products',
    collections: [
      'product_tax_rates',
      'product_modifier_links',
      'recipe_ingredients',
      'recipes',
      'products',
    ],
    subcollections: [],
  },
  media: { primary: 'media', collections: ['media'], subcollections: [] },
};

/** Copy every doc in [collection] into the archive `docs` subcollection (storing
 *  its full path for exact restore), then delete the original. 200-doc batches. */
async function archiveCollection(
  collection: FirebaseFirestore.CollectionReference,
  docsRef: FirebaseFirestore.CollectionReference
): Promise<number> {
  let total = 0;
  while (true) {
    const snap = await collection.limit(200).get();
    if (snap.empty) return total;
    const batch = collection.firestore.batch();
    snap.docs.forEach((d) => {
      batch.set(docsRef.doc(), {
        collectionPath: collection.path,
        docId: d.id,
        data: d.data(),
      });
      batch.delete(d.ref);
    });
    await batch.commit();
    total += snap.size;
    if (snap.size < 200) return total;
  }
}

/** Bulk-delete every document in a Firestore collection, in 400-doc batches. */
async function deleteAllInCollection(
  collection: FirebaseFirestore.CollectionReference
): Promise<number> {
  let total = 0;
  while (true) {
    const snap = await collection.limit(400).get();
    if (snap.empty) return total;
    const batch = collection.firestore.batch();
    snap.docs.forEach((d) => batch.delete(d.ref));
    await batch.commit();
    total += snap.size;
    if (snap.size < 400) return total;
  }
}

/** Bulk-delete every document under a sub-collection across all parents in `parentCollection`. */
async function deleteAllInSubcollection(
  parentCollection: FirebaseFirestore.CollectionReference,
  subPath: string
): Promise<void> {
  const parents = await parentCollection.get();
  for (const parent of parents.docs) {
    await deleteAllInCollection(parent.ref.collection(subPath));
  }
}

/** Update a field on every doc that currently has a non-null value. */
async function nullifyField(
  collection: FirebaseFirestore.CollectionReference,
  field: string
) {
  const snap = await collection.where(field, '!=', null).get();
  for (let i = 0; i < snap.docs.length; i += 400) {
    const slice = snap.docs.slice(i, i + 400);
    const batch = collection.firestore.batch();
    slice.forEach((d) =>
      batch.update(d.ref, { [field]: null, updatedAt: FieldValue.serverTimestamp() })
    );
    await batch.commit();
  }
}

function root() {
  return getTenantRoot();
}

export const dataManagementService = {
  async getCounts(): Promise<Record<DataCategory, number>> {
    const collections: Record<DataCategory, FirebaseFirestore.CollectionReference> = {
      sales: root().collection('sales'),
      customers: root().collection('customers'),
      delivery_orders: root().collection('delivery_orders'),
      analytics: root().collection('public_link_visits'),
      inventory: root().collection('stock_adjustments'),
      products: root().collection('products'),
      kitchen: root().collection('preparations'),
      finance: root().collection('finance_transactions'),
      sms: root().collection('sms_messages'),
      feedback: root().collection('feedback_submissions'),
      coupons: root().collection('coupons'),
      media: root().collection('media'),
    };
    const entries = await Promise.all(
      Object.entries(collections).map(async ([key, ref]) => {
        const snap = await ref.count().get();
        return [key, snap.data().count] as [DataCategory, number];
      })
    );
    return Object.fromEntries(entries) as Record<DataCategory, number>;
  },

  async purge(categories: DataCategory[]): Promise<PurgeResult[]> {
    const selected = new Set(categories);
    const results: PurgeResult[] = [];
    const safeOrder: DataCategory[] = [
      'analytics',
      'feedback',
      'sms',
      'coupons',
      'finance',
      'sales',
      'delivery_orders',
      'inventory',
      'customers',
      'kitchen',
      'products',
      'media',
    ];

    for (const cat of safeOrder) {
      if (!selected.has(cat)) continue;
      let deleted = 0;

      switch (cat) {
        case 'analytics': {
          deleted = await deleteAllInCollection(root().collection('public_link_visits'));
          break;
        }
        case 'feedback': {
          await deleteAllInSubcollection(root().collection('feedback_submissions'), 'responses');
          deleted = await deleteAllInCollection(root().collection('feedback_submissions'));
          break;
        }
        case 'sms': {
          await deleteAllInCollection(root().collection('sms_messages'));
          await deleteAllInCollection(root().collection('sms_campaign_segments'));
          await deleteAllInCollection(root().collection('sms_campaigns'));
          await deleteAllInCollection(root().collection('sms_audit_logs'));
          await deleteAllInCollection(root().collection('sms_usage_daily'));
          deleted = await deleteAllInCollection(root().collection('sms_templates'));
          break;
        }
        case 'coupons': {
          await deleteAllInCollection(root().collection('coupon_redemptions'));
          await deleteAllInCollection(root().collection('coupon_validation_logs'));
          await deleteAllInCollection(root().collection('coupon_audit_logs'));
          deleted = await deleteAllInCollection(root().collection('coupons'));
          break;
        }
        case 'finance': {
          await deleteAllInCollection(root().collection('vendor_invoice_payments'));
          await deleteAllInCollection(root().collection('vendor_invoices'));
          await deleteAllInCollection(root().collection('petty_cash'));
          await deleteAllInCollection(root().collection('daily_cash_records'));
          await deleteAllInCollection(root().collection('budgets'));
          deleted = await deleteAllInCollection(root().collection('finance_transactions'));
          break;
        }
        case 'sales': {
          await deleteAllInCollection(root().collection('tax_collected'));
          // Sale items and payments are subcollections under each sale doc.
          await deleteAllInSubcollection(root().collection('sales'), 'items');
          await deleteAllInSubcollection(root().collection('sales'), 'payments');
          deleted = await deleteAllInCollection(root().collection('sales'));
          await deleteAllInCollection(root().collection('sessions'));
          break;
        }
        case 'delivery_orders': {
          await deleteAllInCollection(root().collection('delivery_order_status_history'));
          await deleteAllInSubcollection(root().collection('delivery_orders'), 'items');
          deleted = await deleteAllInCollection(root().collection('delivery_orders'));
          break;
        }
        case 'inventory': {
          deleted = await deleteAllInCollection(root().collection('stock_adjustments'));
          break;
        }
        case 'customers': {
          if (!selected.has('delivery_orders')) {
            await deleteAllInCollection(root().collection('delivery_order_status_history'));
            await deleteAllInSubcollection(root().collection('delivery_orders'), 'items');
            await deleteAllInCollection(root().collection('delivery_orders'));
          }
          if (!selected.has('sms')) {
            await deleteAllInCollection(root().collection('sms_messages'));
          }
          if (!selected.has('sales')) {
            await nullifyField(root().collection('sales'), 'customerId');
          }
          if (!selected.has('feedback')) {
            await nullifyField(root().collection('feedback_submissions'), 'customerId');
          }
          await deleteAllInCollection(root().collection('customer_segment_members'));
          await deleteAllInCollection(root().collection('customer_addresses'));
          deleted = await deleteAllInCollection(root().collection('customers'));
          break;
        }
        case 'kitchen': {
          await deleteAllInCollection(root().collection('waste_logs'));
          await deleteAllInCollection(root().collection('preparations'));
          await deleteAllInCollection(root().collection('recipe_ingredients'));
          await deleteAllInCollection(root().collection('recipes'));
          await deleteAllInCollection(root().collection('ingredient_purchases'));
          await deleteAllInCollection(root().collection('kitchen_ingredient_stock'));
          deleted = await deleteAllInCollection(root().collection('ingredients'));
          await deleteAllInCollection(root().collection('kitchens'));
          break;
        }
        case 'products': {
          if (!selected.has('sales')) {
            await deleteAllInSubcollection(root().collection('sales'), 'items');
          }
          if (!selected.has('delivery_orders')) {
            await deleteAllInSubcollection(root().collection('delivery_orders'), 'items');
          }
          if (!selected.has('inventory')) {
            await deleteAllInCollection(root().collection('stock_adjustments'));
          }
          if (!selected.has('coupons')) {
            await nullifyField(root().collection('coupons'), 'freeItemProductId');
          }
          await deleteAllInCollection(root().collection('product_tax_rates'));
          await deleteAllInCollection(root().collection('product_modifier_links'));
          await deleteAllInCollection(root().collection('recipe_ingredients'));
          await deleteAllInCollection(root().collection('recipes'));
          deleted = await deleteAllInCollection(root().collection('products'));
          break;
        }
        case 'media': {
          // Cloud Storage objects are not purged here — only Firestore metadata.
          // Operators wanting to free storage should run a separate
          // `gsutil rm -r` on the tenant's bucket prefix.
          deleted = await deleteAllInCollection(root().collection('media'));
          break;
        }
      }

      results.push({ category: cat, deleted });
    }

    return results;
  },

  /** Soft delete: move the selected categories into a recoverable archive batch.
   *  Data disappears from every live collection (so users won't see it) but can
   *  be restored later. */
  async archive(
    categories: DataCategory[],
    userId: string
  ): Promise<{ batchId: string; results: ArchiveResult[] }> {
    const safeOrder: DataCategory[] = [
      'analytics', 'feedback', 'sms', 'coupons', 'finance', 'sales', 'delivery_orders',
      'inventory', 'customers', 'kitchen', 'products', 'media',
    ];
    const selected = new Set(categories);
    const archiveRef = root().collection('data_archives').doc();
    const docsRef = archiveRef.collection('docs');
    const results: ArchiveResult[] = [];
    const counts: Record<string, number> = {};

    for (const cat of safeOrder) {
      if (!selected.has(cat)) continue;
      const cc = CATEGORY_COLLECTIONS[cat];
      // Subcollections first (while their parent docs still exist).
      for (const sc of cc.subcollections) {
        const parents = await root().collection(sc.parent).get();
        for (const parent of parents.docs) {
          await archiveCollection(parent.ref.collection(sc.sub), docsRef);
        }
      }
      let primary = 0;
      for (const name of cc.collections) {
        const n = await archiveCollection(root().collection(name), docsRef);
        if (name === cc.primary) primary = n;
      }
      counts[cat] = primary;
      results.push({ category: cat, archived: primary });
    }

    await archiveRef.set({
      categories,
      counts,
      status: 'ARCHIVED',
      createdById: userId,
      createdAt: FieldValue.serverTimestamp(),
    });

    return { batchId: archiveRef.id, results };
  },

  /** List archive batches, newest first. */
  async listArchives() {
    const snap = await root()
      .collection('data_archives')
      .orderBy('createdAt', 'desc')
      .get();
    return snap.docs.map((d) => {
      const data = d.data();
      return {
        id: d.id,
        categories: data.categories ?? [],
        counts: data.counts ?? {},
        status: data.status ?? 'ARCHIVED',
        createdAt: data.createdAt?.toDate() ?? null,
        restoredAt: data.restoredAt?.toDate() ?? null,
      };
    });
  },

  /** Restore an archived batch back into its live collections. */
  async restore(batchId: string): Promise<{ restored: number }> {
    const archiveRef = root().collection('data_archives').doc(batchId);
    const meta = await archiveRef.get();
    if (!meta.exists) throw new AppError(404, 'Archive batch not found');
    const db = archiveRef.firestore;
    const docsRef = archiveRef.collection('docs');
    let restored = 0;
    while (true) {
      const page = await docsRef.limit(200).get();
      if (page.empty) break;
      const batch = db.batch();
      page.docs.forEach((d) => {
        const rec = d.data() as {
          collectionPath: string;
          docId: string;
          data: Record<string, unknown>;
        };
        batch.set(db.doc(`${rec.collectionPath}/${rec.docId}`), rec.data);
        batch.delete(d.ref);
      });
      await batch.commit();
      restored += page.size;
      if (page.size < 200) break;
    }
    await archiveRef.update({
      status: 'RESTORED',
      restoredAt: FieldValue.serverTimestamp(),
    });
    return { restored };
  },

  /** Permanently drop an archive batch ("empty trash") — unrecoverable. */
  async deleteArchive(batchId: string): Promise<void> {
    const archiveRef = root().collection('data_archives').doc(batchId);
    await deleteAllInCollection(archiveRef.collection('docs'));
    await archiveRef.delete();
  },
};
