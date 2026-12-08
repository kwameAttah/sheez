import { onDocumentCreated } from 'firebase-functions/v2/firestore';
import { logger } from 'firebase-functions/v2';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { db } from '../lib/admin';

/**
 * Maintains a per-month finance rollup as transactions are created:
 *   /tenants/{tenantId}/aggregates/finance_monthly/months/{YYYYMM}
 *
 * Tracks income/expense totals + per-category counters so dashboards can
 * read a single doc instead of walking the finance_transactions collection.
 *
 * Idempotent via a per-tx marker subcollection — same pattern as sales rollup.
 */
export const onFinanceTransactionCreated = onDocumentCreated(
  {
    document: 'tenants/{tenantId}/finance_transactions/{txId}',
    region: 'us-central1',
    database: 'default',
  },
  async (event) => {
    const tenantId = event.params.tenantId;
    const txId = event.params.txId;
    const data = event.data?.data();
    if (!data) return;

    const type = (data.type as string) ?? 'EXPENSE';
    const amountCents = (data.amountCents as number) ?? 0;
    const categoryId = (data.categoryId as string) ?? 'uncategorized';
    const transactionDate = (data.transactionDate as Timestamp) ?? Timestamp.now();
    const d = transactionDate.toDate();
    const monthKey = `${d.getFullYear()}${String(d.getMonth() + 1).padStart(2, '0')}`;

    const tenantRoot = db.collection('tenants').doc(tenantId);
    const monthRef = tenantRoot
      .collection('aggregates')
      .doc('finance_monthly')
      .collection('months')
      .doc(monthKey);
    const markerRef = monthRef.collection('processed').doc(txId);

    const isIncome = type === 'INCOME';

    try {
      await db.runTransaction(async (t) => {
        const marker = await t.get(markerRef);
        if (marker.exists) return;

        t.set(
          monthRef,
          {
            monthKey,
            totalIncomeCents: FieldValue.increment(isIncome ? amountCents : 0),
            totalExpenseCents: FieldValue.increment(isIncome ? 0 : amountCents),
            incomeCount: FieldValue.increment(isIncome ? 1 : 0),
            expenseCount: FieldValue.increment(isIncome ? 0 : 1),
            [`byCategory.${categoryId}.totalCents`]: FieldValue.increment(amountCents),
            [`byCategory.${categoryId}.count`]: FieldValue.increment(1),
            [`byCategory.${categoryId}.type`]: type,
            updatedAt: FieldValue.serverTimestamp(),
          },
          { merge: true }
        );
        t.set(markerRef, { processedAt: FieldValue.serverTimestamp() });
      });
    } catch (err) {
      logger.error('finance-rollup failed', { tenantId, txId, error: err });
      throw err;
    }
  }
);
