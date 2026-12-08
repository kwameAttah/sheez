import { onDocumentCreated } from 'firebase-functions/v2/firestore';
import { logger } from 'firebase-functions/v2';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { db } from '../lib/admin';

/**
 * Maintains pre-aggregated sales counters as sales are created.
 *
 * Updates two docs per sale:
 *   /tenants/{tenantId}/aggregates/today
 *   /tenants/{tenantId}/aggregates/by_day/{YYYYMMDD}
 *
 * Idempotency: a marker doc is written under each aggregate's `processed`
 * subcollection keyed by saleId. The transaction reads the marker first and
 * no-ops if it already exists, so retries from Cloud Functions never
 * double-count.
 *
 * NOTE: voided sales are also counted in `salesCount` initially. If the
 * client voids a sale, the API decrements customer/session counters but does
 * NOT touch the rollup. A future onUpdate trigger should reverse the rollup
 * on `isVoided: true` transitions — leaving as TODO until the void path
 * needs accurate dashboards.
 */
export const onSaleCreated = onDocumentCreated(
  {
    document: 'tenants/{tenantId}/sales/{saleId}',
    region: 'us-central1',
    database: 'default',
  },
  async (event) => {
    const tenantId = event.params.tenantId;
    const saleId = event.params.saleId;
    const data = event.data?.data();
    if (!data) return;

    const totalCents = (data.totalCents as number) ?? 0;
    const subtotalCents = (data.subtotalCents as number) ?? 0;
    const taxCents = (data.taxCents as number) ?? 0;
    const isVoided = (data.isVoided as boolean) ?? false;
    const createdAt = (data.createdAt as Timestamp) ?? Timestamp.now();
    const dateKey = createdAt.toDate().toISOString().split('T')[0].replace(/-/g, '');

    const tenantRoot = db.collection('tenants').doc(tenantId);
    const todayRef = tenantRoot.collection('aggregates').doc('today');
    const dayRef = tenantRoot.collection('aggregates').doc('by_day').collection('days').doc(dateKey);
    const todayMarkerRef = todayRef.collection('processed').doc(saleId);
    const dayMarkerRef = dayRef.collection('processed').doc(saleId);

    try {
      await db.runTransaction(async (t) => {
        const [todayMarker, dayMarker] = await Promise.all([
          t.get(todayMarkerRef),
          t.get(dayMarkerRef),
        ]);

        // Reset `today` counters if the stored date no longer matches today's
        // key. Done atomically so concurrent invocations don't fight.
        const todaySnap = await t.get(todayRef);
        const todayData = todaySnap.exists ? todaySnap.data() ?? {} : {};
        const isNewDay = todayData.dateKey !== dateKey;

        if (!todayMarker.exists) {
          if (isNewDay) {
            t.set(todayRef, {
              dateKey,
              salesCount: isVoided ? 0 : 1,
              grossCents: isVoided ? 0 : totalCents,
              subtotalCents: isVoided ? 0 : subtotalCents,
              taxCents: isVoided ? 0 : taxCents,
              voidedCount: isVoided ? 1 : 0,
              updatedAt: FieldValue.serverTimestamp(),
            });
          } else {
            t.set(
              todayRef,
              {
                dateKey,
                salesCount: FieldValue.increment(isVoided ? 0 : 1),
                grossCents: FieldValue.increment(isVoided ? 0 : totalCents),
                subtotalCents: FieldValue.increment(isVoided ? 0 : subtotalCents),
                taxCents: FieldValue.increment(isVoided ? 0 : taxCents),
                voidedCount: FieldValue.increment(isVoided ? 1 : 0),
                updatedAt: FieldValue.serverTimestamp(),
              },
              { merge: true }
            );
          }
          t.set(todayMarkerRef, { processedAt: FieldValue.serverTimestamp() });
        }

        if (!dayMarker.exists) {
          t.set(
            dayRef,
            {
              dateKey,
              salesCount: FieldValue.increment(isVoided ? 0 : 1),
              grossCents: FieldValue.increment(isVoided ? 0 : totalCents),
              subtotalCents: FieldValue.increment(isVoided ? 0 : subtotalCents),
              taxCents: FieldValue.increment(isVoided ? 0 : taxCents),
              voidedCount: FieldValue.increment(isVoided ? 1 : 0),
              updatedAt: FieldValue.serverTimestamp(),
            },
            { merge: true }
          );
          t.set(dayMarkerRef, { processedAt: FieldValue.serverTimestamp() });
        }
      });
    } catch (err) {
      logger.error('sales-rollup failed', { tenantId, saleId, error: err });
      throw err; // let Cloud Functions retry
    }
  }
);
