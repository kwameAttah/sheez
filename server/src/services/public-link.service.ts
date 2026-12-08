import { createHash } from 'crypto';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { PublicLinkEventType } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';

function detectDeviceType(ua?: string): string {
  if (!ua) return 'unknown';
  const lower = ua.toLowerCase();
  if (/tablet|ipad|playbook|silk/.test(lower)) return 'tablet';
  if (
    /mobile|iphone|android(?!.*tablet)|webos|ipod|blackberry|opera mini|iemobile/.test(lower)
  )
    return 'mobile';
  return 'desktop';
}

function hashVisitor(ip: string, ua: string): string {
  return createHash('sha256').update(`${ip}|${ua}`).digest('hex');
}

interface TrackEventInput {
  sessionId: string;
  eventType: PublicLinkEventType;
  ip: string;
  userAgent?: string;
  referrer?: string;
  deliveryOrderId?: string;
  city?: string;
  region?: string;
  country?: string;
}

interface DashboardParams {
  startDate?: string;
  endDate?: string;
}

interface ActivityParams {
  page?: number;
  limit?: number;
  eventType?: PublicLinkEventType;
  startDate?: string;
  endDate?: string;
}

interface VisitDoc {
  sessionId: string;
  visitorHash: string;
  eventType: PublicLinkEventType;
  deliveryOrderId: string | null;
  referrer: string | null;
  userAgent: string | null;
  deviceType: string | null;
  city: string | null;
  region: string | null;
  country: string | null;
  createdAt: Timestamp;
}

function visits() {
  return getTenantRoot().collection('public_link_visits');
}
function deliveryOrders() {
  return getTenantRoot().collection('delivery_orders');
}

function applyDateRange(
  q: FirebaseFirestore.Query,
  startDate?: string,
  endDate?: string
): FirebaseFirestore.Query {
  if (startDate) q = q.where('createdAt', '>=', Timestamp.fromDate(new Date(startDate)));
  if (endDate) {
    const end = new Date(endDate);
    end.setHours(23, 59, 59, 999);
    q = q.where('createdAt', '<=', Timestamp.fromDate(end));
  }
  return q;
}

export const publicLinkService = {
  async trackEvent(input: TrackEventInput) {
    const visitorHash = hashVisitor(input.ip, input.userAgent || '');
    const deviceType = detectDeviceType(input.userAgent);
    const ref = visits().doc();
    await ref.set({
      sessionId: input.sessionId,
      visitorHash,
      eventType: input.eventType,
      deliveryOrderId: input.deliveryOrderId ?? null,
      referrer: input.referrer || null,
      userAgent: input.userAgent || null,
      deviceType,
      city: input.city || null,
      region: input.region || null,
      country: input.country || null,
      createdAt: FieldValue.serverTimestamp(),
    });
    const after = await ref.get();
    return { id: ref.id, ...(after.data() as VisitDoc) };
  },

  async linkSessionToOrder(sessionId: string, deliveryOrderId: string) {
    const snap = await visits().where('sessionId', '==', sessionId).get();
    for (let i = 0; i < snap.docs.length; i += 400) {
      const slice = snap.docs.slice(i, i + 400);
      const batch = visits().firestore.batch();
      slice.forEach((d) => batch.update(d.ref, { deliveryOrderId }));
      await batch.commit();
    }
    return { count: snap.size };
  },

  async getDashboard(params: DashboardParams = {}) {
    try {
      const baseQuery = applyDateRange(visits(), params.startDate, params.endDate);
      const snap = await baseQuery.get();

      let totalVisits = 0;
      let totalOrders = 0;
      const uniqueVisitors = new Set<string>();
      const eventCounts = new Map<string, number>();
      const deviceCounts = new Map<string, number>();
      const dailyMap = new Map<string, { visits: number; orders: number }>();
      const referrerCounts = new Map<string, number>();
      const locationCounts = new Map<
        string,
        { country: string; region: string; city: string; count: number }
      >();

      for (const d of snap.docs) {
        const data = d.data() as VisitDoc;
        eventCounts.set(data.eventType, (eventCounts.get(data.eventType) ?? 0) + 1);
        if (data.eventType === 'PAGE_VIEW') {
          totalVisits++;
          uniqueVisitors.add(data.visitorHash);
          deviceCounts.set(
            data.deviceType ?? 'unknown',
            (deviceCounts.get(data.deviceType ?? 'unknown') ?? 0) + 1
          );
          if (data.referrer) {
            referrerCounts.set(data.referrer, (referrerCounts.get(data.referrer) ?? 0) + 1);
          }
          if (data.country) {
            const key = `${data.country}|${data.region ?? ''}|${data.city ?? ''}`;
            const acc = locationCounts.get(key) ?? {
              country: data.country,
              region: data.region ?? 'Unknown',
              city: data.city ?? 'Unknown',
              count: 0,
            };
            acc.count++;
            locationCounts.set(key, acc);
          }
        } else if (data.eventType === 'ORDER_PLACED') {
          totalOrders++;
        }

        const dayKey = data.createdAt.toDate().toISOString().split('T')[0];
        const day = dailyMap.get(dayKey) ?? { visits: 0, orders: 0 };
        if (data.eventType === 'PAGE_VIEW') day.visits++;
        if (data.eventType === 'ORDER_PLACED') day.orders++;
        dailyMap.set(dayKey, day);
      }

      const conversionRate =
        totalVisits > 0 ? Number(((totalOrders / totalVisits) * 100).toFixed(1)) : 0;

      return {
        totalVisits,
        uniqueVisitors: uniqueVisitors.size,
        totalOrders,
        conversionRate,
        funnel: [
          { stage: 'PAGE_VIEW', count: eventCounts.get('PAGE_VIEW') ?? 0 },
          { stage: 'MENU_VIEW', count: eventCounts.get('MENU_VIEW') ?? 0 },
          { stage: 'CHECKOUT_START', count: eventCounts.get('CHECKOUT_START') ?? 0 },
          { stage: 'ORDER_PLACED', count: eventCounts.get('ORDER_PLACED') ?? 0 },
        ],
        deviceBreakdown: Array.from(deviceCounts.entries()).map(([device, count]) => ({
          device,
          count,
        })),
        visitsTrend: Array.from(dailyMap.entries())
          .sort((a, b) => a[0].localeCompare(b[0]))
          .map(([date, v]) => ({ date, visits: v.visits, orders: v.orders })),
        topReferrers: Array.from(referrerCounts.entries())
          .sort((a, b) => b[1] - a[1])
          .slice(0, 10)
          .map(([referrer, count]) => ({ referrer: referrer || 'Direct', count })),
        topLocations: Array.from(locationCounts.values())
          .sort((a, b) => b.count - a.count)
          .slice(0, 15),
      };
    } catch (err) {
      console.error('Public link dashboard query failed:', err);
      return {
        totalVisits: 0,
        uniqueVisitors: 0,
        totalOrders: 0,
        conversionRate: 0,
        funnel: [
          { stage: 'PAGE_VIEW', count: 0 },
          { stage: 'MENU_VIEW', count: 0 },
          { stage: 'CHECKOUT_START', count: 0 },
          { stage: 'ORDER_PLACED', count: 0 },
        ],
        deviceBreakdown: [],
        visitsTrend: [],
        topReferrers: [],
        topLocations: [],
      };
    }
  },

  async getActivity(params: ActivityParams = {}) {
    const page = params.page || 1;
    const limit = params.limit || 25;
    const skip = (page - 1) * limit;

    try {
      let q: FirebaseFirestore.Query = visits();
      if (params.eventType) q = q.where('eventType', '==', params.eventType);
      q = applyDateRange(q, params.startDate, params.endDate);

      const totalSnap = await q.count().get();
      const total = totalSnap.data().count;
      const docsSnap = await q.orderBy('createdAt', 'desc').offset(skip).limit(limit).get();

      const orderIds = Array.from(
        new Set(
          docsSnap.docs
            .map((d) => (d.data() as VisitDoc).deliveryOrderId)
            .filter((v): v is string => !!v)
        )
      );
      const orderMap = new Map<
        string,
        { orderNumber: string; status: string; total: number }
      >();
      if (orderIds.length > 0) {
        const orderRefs = orderIds.map((id) => deliveryOrders().doc(id));
        const orderSnaps = await deliveryOrders().firestore.getAll(...orderRefs);
        orderSnaps.forEach((s) => {
          if (!s.exists) return;
          const data = s.data() as { orderNumber: string; status: string; totalCents: number };
          orderMap.set(s.id, {
            orderNumber: data.orderNumber,
            status: data.status,
            total: fromCents(data.totalCents),
          });
        });
      }

      return {
        data: docsSnap.docs.map((d) => {
          const data = d.data() as VisitDoc;
          return {
            id: d.id,
            sessionId: data.sessionId,
            visitorHash: data.visitorHash,
            eventType: data.eventType,
            deliveryOrderId: data.deliveryOrderId,
            deliveryOrder: data.deliveryOrderId ? orderMap.get(data.deliveryOrderId) ?? null : null,
            referrer: data.referrer,
            userAgent: data.userAgent,
            deviceType: data.deviceType,
            city: data.city,
            region: data.region,
            country: data.country,
            createdAt: data.createdAt.toDate(),
          };
        }),
        pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
      };
    } catch (err) {
      console.error('Public link activity query failed:', err);
      return {
        data: [],
        pagination: { page, limit, total: 0, totalPages: 0 },
      };
    }
  },
};
