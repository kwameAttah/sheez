import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { DriverStatus } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

/**
 * Driver = a User with role=DRIVER. Driver-specific state lives in two
 * sibling collections:
 *   /tenants/{t}/driver_shifts/{shiftId}
 *   /tenants/{t}/delivery_orders/{orderId}      (queried by driverId)
 *
 * Phase 2.5 will fold User into Firebase Auth; until then we read user docs
 * from `/tenants/{t}/users/{userId}` (ETL-populated).
 */

export interface DriverListParams {
  status?: DriverStatus;
  onShift?: boolean;
}

interface UserDoc {
  name: string;
  phone: string | null;
  email: string | null;
  role: string;
  isActive: boolean;
}

interface DriverShiftDoc {
  driverId: string;
  status: DriverStatus;
  startedAt: Timestamp;
  endedAt: Timestamp | null;
  totalEarningsCents: number;
}

interface DeliveryOrderRow {
  driverId: string | null;
  status: string;
  deliveryFeeCents: number;
  deliveredAt: Timestamp | null;
  dispatchedAt: Timestamp | null;
}

function users() {
  return getTenantRoot().collection('users');
}
function shifts() {
  return getTenantRoot().collection('driver_shifts');
}
function deliveryOrders() {
  return getTenantRoot().collection('delivery_orders');
}

async function activeShift(driverId: string) {
  const snap = await shifts()
    .where('driverId', '==', driverId)
    .where('endedAt', '==', null)
    .orderBy('startedAt', 'desc')
    .limit(1)
    .get();
  return snap.empty ? null : snap.docs[0];
}

function shapeShift(id: string, data: DriverShiftDoc) {
  return {
    id,
    driverId: data.driverId,
    status: data.status,
    startedAt: data.startedAt.toDate(),
    endedAt: data.endedAt?.toDate() ?? null,
    totalEarnings: fromCents(data.totalEarningsCents),
  };
}

async function shapeDriverFromUser(id: string, data: UserDoc, includeRecentShifts = false) {
  const [shiftDoc, totalDeliveries] = await Promise.all([
    activeShift(id),
    deliveryOrders().where('driverId', '==', id).where('status', '==', 'DELIVERED').count().get(),
  ]);

  let recentShifts: ReturnType<typeof shapeShift>[] = [];
  if (includeRecentShifts) {
    const snap = await shifts()
      .where('driverId', '==', id)
      .orderBy('startedAt', 'desc')
      .limit(10)
      .get();
    recentShifts = snap.docs.map((d) => shapeShift(d.id, d.data() as DriverShiftDoc));
  }

  return {
    id,
    name: data.name,
    phone: data.phone,
    email: data.email,
    isActive: data.isActive,
    currentShift: shiftDoc ? shapeShift(shiftDoc.id, shiftDoc.data() as DriverShiftDoc) : null,
    status: shiftDoc ? (shiftDoc.data() as DriverShiftDoc).status : ('OFFLINE' as DriverStatus),
    totalDeliveries: totalDeliveries.data().count,
    ...(includeRecentShifts ? { driverShifts: recentShifts } : {}),
  };
}

export const driverService = {
  async list(params: DriverListParams = {}) {
    const { status, onShift } = params;
    const snap = await users()
      .where('role', '==', 'DRIVER')
      .where('isActive', '==', true)
      .get();

    let drivers = await Promise.all(
      snap.docs.map(async (d) => shapeDriverFromUser(d.id, d.data() as UserDoc))
    );
    if (onShift) drivers = drivers.filter((d) => d.currentShift !== null);
    if (status) drivers = drivers.filter((d) => d.status === status);
    return drivers;
  },

  async getById(id: string) {
    const userDoc = await users().doc(id).get();
    if (!userDoc.exists) throw new AppError(404, 'Driver not found');
    const data = userDoc.data() as UserDoc;
    if (data.role !== 'DRIVER') throw new AppError(404, 'Driver not found');

    const base = await shapeDriverFromUser(id, data, true);

    const earningsSnap = await shifts().where('driverId', '==', id).get();
    let totalEarningsCents = 0;
    for (const s of earningsSnap.docs) {
      totalEarningsCents += (s.data() as DriverShiftDoc).totalEarningsCents;
    }

    const recentDelivered = await deliveryOrders()
      .where('driverId', '==', id)
      .where('status', '==', 'DELIVERED')
      .orderBy('deliveredAt', 'desc')
      .limit(20)
      .get();

    return {
      ...base,
      totalEarnings: fromCents(totalEarningsCents),
      driverOrders: recentDelivered.docs.map((d) => ({
        id: d.id,
        ...(d.data() as Record<string, unknown>),
      })),
    };
  },

  async startShift(driverId: string) {
    const userDoc = await users().doc(driverId).get();
    if (!userDoc.exists || (userDoc.data() as UserDoc).role !== 'DRIVER') {
      throw new AppError(404, 'Driver not found');
    }
    if (await activeShift(driverId)) {
      throw new AppError(400, 'Driver already has an active shift');
    }

    const ref = shifts().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      driverId,
      status: 'AVAILABLE' as DriverStatus,
      startedAt: now,
      endedAt: null,
      totalEarningsCents: 0,
    });
    const after = await ref.get();
    return shapeShift(ref.id, after.data() as DriverShiftDoc);
  },

  async endShift(driverId: string) {
    const shiftDoc = await activeShift(driverId);
    if (!shiftDoc) throw new AppError(404, 'No active shift found');
    await shiftDoc.ref.update({
      endedAt: FieldValue.serverTimestamp(),
      status: 'OFFLINE' as DriverStatus,
    });
    const after = await shiftDoc.ref.get();
    return shapeShift(after.id, after.data() as DriverShiftDoc);
  },

  async updateStatus(driverId: string, status: DriverStatus) {
    const shiftDoc = await activeShift(driverId);
    if (!shiftDoc) throw new AppError(404, 'No active shift found');
    await shiftDoc.ref.update({ status });
    const after = await shiftDoc.ref.get();
    return shapeShift(after.id, after.data() as DriverShiftDoc);
  },

  async getActiveOrders(driverId: string) {
    const snap = await deliveryOrders()
      .where('driverId', '==', driverId)
      .where('status', '==', 'DISPATCHED')
      .orderBy('dispatchedAt', 'asc')
      .get();
    return snap.docs.map((d) => ({ id: d.id, ...(d.data() as Record<string, unknown>) }));
  },

  async getPerformanceStats(driverId: string, startDate?: string, endDate?: string) {
    let q: FirebaseFirestore.Query = deliveryOrders()
      .where('driverId', '==', driverId)
      .where('status', '==', 'DELIVERED');
    if (startDate) q = q.where('deliveredAt', '>=', Timestamp.fromDate(new Date(startDate)));
    if (endDate) q = q.where('deliveredAt', '<=', Timestamp.fromDate(new Date(endDate)));
    const snap = await q.get();

    let totalEarningsCents = 0;
    let totalMinutes = 0;
    let withDuration = 0;
    for (const d of snap.docs) {
      const data = d.data() as DeliveryOrderRow;
      totalEarningsCents += data.deliveryFeeCents ?? 0;
      if (data.deliveredAt && data.dispatchedAt) {
        totalMinutes += (data.deliveredAt.toMillis() - data.dispatchedAt.toMillis()) / 60_000;
        withDuration++;
      }
    }
    return {
      totalDeliveries: snap.size,
      avgDeliveryTime: withDuration > 0 ? totalMinutes / withDuration : 0,
      totalEarnings: fromCents(totalEarningsCents),
    };
  },
};
