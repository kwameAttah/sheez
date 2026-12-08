import { Timestamp } from 'firebase-admin/firestore';
import { CouponRedemptionStatus } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';

interface DashboardParams {
  startDate?: string;
  endDate?: string;
}

interface RedemptionListParams {
  couponId?: string;
  status?: CouponRedemptionStatus;
  page?: number;
  limit?: number;
}

interface RedemptionDoc {
  couponId: string;
  saleId: string | null;
  deliveryOrderId: string | null;
  customerId: string | null;
  customerPhone: string | null;
  discountAmountCents: number;
  status: CouponRedemptionStatus;
  createdAt: Timestamp;
  voidedAt: Timestamp | null;
}

function redemptions() {
  return getTenantRoot().collection('coupon_redemptions');
}
function validations() {
  return getTenantRoot().collection('coupon_validation_logs');
}
function coupons() {
  return getTenantRoot().collection('coupons');
}
function sales() {
  return getTenantRoot().collection('sales');
}
function deliveryOrders() {
  return getTenantRoot().collection('delivery_orders');
}

function applyDateRange(
  q: FirebaseFirestore.Query,
  startDate?: string,
  endDate?: string,
  field: string = 'createdAt'
): FirebaseFirestore.Query {
  if (startDate) q = q.where(field, '>=', Timestamp.fromDate(new Date(startDate)));
  if (endDate) {
    const end = new Date(endDate);
    end.setUTCHours(23, 59, 59, 999);
    q = q.where(field, '<=', Timestamp.fromDate(end));
  }
  return q;
}

export const couponReportService = {
  async getDashboard(params: DashboardParams = {}) {
    const redemptionsQ = applyDateRange(
      redemptions().where('status', '==', CouponRedemptionStatus.APPLIED),
      params.startDate,
      params.endDate
    );
    const validationsQ = applyDateRange(validations(), params.startDate, params.endDate);

    const [redemptionsSnap, validationsCount] = await Promise.all([
      redemptionsQ.get(),
      validationsQ.count().get(),
    ]);

    const totalRedemptions = redemptionsSnap.size;
    const totalValidations = validationsCount.data().count;
    const redemptionRate =
      totalValidations > 0
        ? Math.round((totalRedemptions / totalValidations) * 10000) / 100
        : 0;

    let totalDiscountCents = 0;
    const couponCounts = new Map<string, { count: number; discountCents: number }>();
    const dateCountMap = new Map<string, number>();
    let posCount = 0;
    let onlineCount = 0;
    const saleIds: string[] = [];
    const orderIds: string[] = [];

    for (const d of redemptionsSnap.docs) {
      const data = d.data() as RedemptionDoc;
      totalDiscountCents += data.discountAmountCents;
      const acc = couponCounts.get(data.couponId) ?? { count: 0, discountCents: 0 };
      acc.count++;
      acc.discountCents += data.discountAmountCents;
      couponCounts.set(data.couponId, acc);

      const dayKey = data.createdAt.toDate().toISOString().split('T')[0];
      dateCountMap.set(dayKey, (dateCountMap.get(dayKey) ?? 0) + 1);

      if (data.saleId) {
        posCount++;
        saleIds.push(data.saleId);
      }
      if (data.deliveryOrderId) {
        onlineCount++;
        orderIds.push(data.deliveryOrderId);
      }
    }

    let revenueInfluencedCents = 0;
    const fetchTotalsFor = async (
      collection: FirebaseFirestore.CollectionReference,
      ids: string[]
    ) => {
      let total = 0;
      const refs = ids.map((id) => collection.doc(id));
      if (refs.length === 0) return 0;
      const snaps = await collection.firestore.getAll(...refs);
      for (const s of snaps) {
        if (!s.exists) continue;
        const data = s.data() as { totalCents?: number; isVoided?: boolean };
        if (data.isVoided) continue;
        total += data.totalCents ?? 0;
      }
      return total;
    };
    revenueInfluencedCents += await fetchTotalsFor(sales(), saleIds);
    revenueInfluencedCents += await fetchTotalsFor(deliveryOrders(), orderIds);

    // Top 10 coupons by redemption count.
    const topCouponsRaw = Array.from(couponCounts.entries())
      .sort((a, b) => b[1].count - a[1].count)
      .slice(0, 10);

    const topCouponDocs = await Promise.all(
      topCouponsRaw.map(([id]) => coupons().doc(id).get())
    );
    const topCoupons = topCouponsRaw.map(([couponId, agg], i) => {
      const doc = topCouponDocs[i];
      const data = doc.exists
        ? (doc.data() as { code: string; name: string; type: string })
        : { code: '', name: '', type: undefined };
      return {
        couponId,
        code: data.code ?? '',
        name: data.name ?? '',
        type: data.type,
        redemptionCount: agg.count,
        totalDiscount: fromCents(agg.discountCents),
      };
    });

    const usageOverTime = Array.from(dateCountMap.entries())
      .map(([date, count]) => ({ date, count }))
      .sort((a, b) => a.date.localeCompare(b.date));

    return {
      totalRedemptions,
      redemptionRate,
      totalDiscountGiven: fromCents(totalDiscountCents),
      revenueInfluenced: fromCents(revenueInfluencedCents),
      topCoupons,
      usageOverTime,
      byChannel: { pos: posCount, online: onlineCount },
    };
  },

  async getRedemptions(params: RedemptionListParams = {}) {
    const { couponId, status, page = 1, limit = 20 } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = redemptions();
    if (couponId) q = q.where('couponId', '==', couponId);
    if (status) q = q.where('status', '==', status);

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('createdAt', 'desc').offset(skip).limit(limit).get();

    const couponIds = Array.from(
      new Set(docsSnap.docs.map((d) => (d.data() as RedemptionDoc).couponId))
    );
    const couponSnaps = await Promise.all(couponIds.map((id) => coupons().doc(id).get()));
    const couponMap = new Map<string, { code: string; name: string; type: string }>();
    couponSnaps.forEach((s) => {
      if (s.exists) couponMap.set(s.id, s.data() as { code: string; name: string; type: string });
    });

    return {
      data: docsSnap.docs.map((d) => {
        const data = d.data() as RedemptionDoc;
        const coupon = couponMap.get(data.couponId) ?? null;
        return {
          id: d.id,
          couponId: data.couponId,
          coupon: coupon
            ? { id: data.couponId, code: coupon.code, name: coupon.name, type: coupon.type }
            : null,
          saleId: data.saleId,
          deliveryOrderId: data.deliveryOrderId,
          customerId: data.customerId,
          customerPhone: data.customerPhone,
          discountAmount: fromCents(data.discountAmountCents),
          status: data.status,
          createdAt: data.createdAt.toDate(),
          voidedAt: data.voidedAt?.toDate() ?? null,
        };
      }),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async exportRedemptions(params: Omit<RedemptionListParams, 'page' | 'limit'> = {}) {
    let q: FirebaseFirestore.Query = redemptions();
    if (params.couponId) q = q.where('couponId', '==', params.couponId);
    if (params.status) q = q.where('status', '==', params.status);
    const snap = await q.orderBy('createdAt', 'desc').get();

    const couponIds = Array.from(
      new Set(snap.docs.map((d) => (d.data() as RedemptionDoc).couponId))
    );
    const couponSnaps = await Promise.all(couponIds.map((id) => coupons().doc(id).get()));
    const couponMap = new Map<string, { code: string; name: string; type: string }>();
    couponSnaps.forEach((s) => {
      if (s.exists) couponMap.set(s.id, s.data() as { code: string; name: string; type: string });
    });

    return snap.docs.map((d) => {
      const data = d.data() as RedemptionDoc;
      const coupon = couponMap.get(data.couponId) ?? null;
      return {
        id: d.id,
        couponId: data.couponId,
        coupon,
        saleId: data.saleId,
        deliveryOrderId: data.deliveryOrderId,
        customerId: data.customerId,
        customerPhone: data.customerPhone,
        discountAmount: fromCents(data.discountAmountCents),
        status: data.status,
        createdAt: data.createdAt.toDate(),
      };
    });
  },
};
