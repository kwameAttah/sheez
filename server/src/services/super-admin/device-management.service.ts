import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { AppError } from '../../middleware/errorHandler.js';
import { auditService } from './audit.service.js';

const MAX_IMAGE_BYTES = 5 * 1024 * 1024 * 1.34; // ~6.7MB base64 for a 5MB file

/**
 * DEVICE ASSIGNMENTS — which of OUR hardware a store is holding.
 *
 * This is deliberately an *assignment* ledger, not an asset register: the
 * register (procurement, purchase price, warranty, depreciation) is managed
 * elsewhere, so a row here answers one question — "which store has this unit,
 * since when, and is it still out?". `assetTag` is the seam back to the
 * register when one exists; nothing here depends on it.
 *
 * ONE ROW PER PHYSICAL UNIT. Two printers = two rows, so a serial, a
 * condition and a return date stay attached to the thing they describe.
 */
export const DEVICE_TYPES = [
  'LAPTOP',
  'DESKTOP',
  'TABLET',
  'PHONE',
  'PRINTER',
  'SCANNER',
  'MONITOR',
  'CASH_DRAWER',
  'ROUTER',
  'OTHER',
] as const;
export type DeviceTypeValue = (typeof DEVICE_TYPES)[number];

/** Where the unit is now. Only ASSIGNED counts as "out with the store". */
export const DEVICE_STATUSES = ['ASSIGNED', 'RETURNED', 'LOST', 'DAMAGED'] as const;
export type DeviceStatusValue = (typeof DEVICE_STATUSES)[number];

export const DEVICE_CONDITIONS = ['NEW', 'GOOD', 'FAIR', 'POOR'] as const;
export type DeviceConditionValue = (typeof DEVICE_CONDITIONS)[number];

export interface DeviceInput {
  type: DeviceTypeValue;
  brand: string;
  model?: string | null;
  color?: string | null;
  serialNumber?: string | null;
  /** Id of this unit in the (externally managed) device register. */
  assetTag?: string | null;
  status?: DeviceStatusValue;
  condition?: DeviceConditionValue | null;
  /** When we handed it over. Defaults to now on create. */
  assignedAt?: string | null;
  returnedAt?: string | null;
  /** Who at the store received it, and on what number. */
  assignedToName?: string | null;
  assignedToPhone?: string | null;
  /** Free text — branch / counter / room the unit sits at. */
  location?: string | null;
  datePurchased?: string | null;
  amount?: number | null;
  otherSpecs?: string | null;
  image?: string | null;
  /**
   * Handover evidence — public URLs of photos uploaded through
   * `POST /api/system/devices/photo`. Replaced wholesale on update (the
   * editor always sends the full list), capped at [MAX_DEVICE_PHOTOS].
   */
  photoUrls?: string[] | null;
  note?: string | null;
}

/** Enough for "front, back, serial plate, signed note" without becoming an album. */
export const MAX_DEVICE_PHOTOS = 8;

interface DeviceDoc {
  tenantId: string;
  type: string;
  brand: string;
  model: string | null;
  color: string | null;
  serialNumber: string | null;
  assetTag: string | null;
  status: string | null;
  condition: string | null;
  assignedAt: Timestamp | null;
  returnedAt: Timestamp | null;
  assignedToName: string | null;
  assignedToPhone: string | null;
  location: string | null;
  datePurchased: Timestamp | null;
  amount: number | null;
  otherSpecs: string | null;
  image: string | null;
  photoUrls: string[] | null;
  note: string | null;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

// Flat top-level collection keyed by device id, with a tenantId field — keeps
// update/delete-by-id trivial (the service receives a bare deviceId). Platform
// data, Admin-SDK only.
function devices() {
  return appDb().collection('tenant_devices');
}
function tenants() {
  return appDb().collection('tenants');
}

function validateImage(image: string | null | undefined) {
  if (image && Buffer.byteLength(image, 'utf8') > MAX_IMAGE_BYTES) {
    throw new AppError(400, 'Image exceeds 5MB limit');
  }
}

/**
 * Evidence photos are URLs we minted ourselves in `POST /devices/photo`, never
 * caller-supplied content — so this only guards the shape and the count.
 */
function cleanPhotoUrls(urls: string[] | null | undefined): string[] {
  if (!urls) return [];
  const cleaned = urls
    .map((u) => (typeof u === 'string' ? u.trim() : ''))
    .filter((u) => u.startsWith('https://'));
  if (cleaned.length > MAX_DEVICE_PHOTOS) {
    throw new AppError(400, `A device can carry at most ${MAX_DEVICE_PHOTOS} photos`);
  }
  return cleaned;
}

function toDate(value: string | null | undefined): Timestamp | null {
  if (!value) return null;
  const d = new Date(value);
  if (Number.isNaN(d.getTime())) throw new AppError(400, 'Invalid date');
  return Timestamp.fromDate(d);
}

/**
 * Rows written before assignments existed carry no `status`/`assignedAt`, and
 * Firestore's `==` never matches a missing field — so the defaults live HERE,
 * on read, rather than in a backfill: an old row is a device that is out with
 * the store since the day it was recorded.
 */
function toDto(id: string, d: DeviceDoc) {
  return {
    id,
    tenantId: d.tenantId,
    type: d.type,
    brand: d.brand,
    model: d.model ?? null,
    color: d.color ?? null,
    serialNumber: d.serialNumber ?? null,
    assetTag: d.assetTag ?? null,
    status: (d.status as DeviceStatusValue) ?? 'ASSIGNED',
    condition: d.condition ?? null,
    assignedAt: (d.assignedAt ?? d.createdAt)?.toDate?.() ?? null,
    returnedAt: d.returnedAt ? d.returnedAt.toDate() : null,
    assignedToName: d.assignedToName ?? null,
    assignedToPhone: d.assignedToPhone ?? null,
    location: d.location ?? null,
    datePurchased: d.datePurchased ? d.datePurchased.toDate() : null,
    amount: d.amount ?? null,
    otherSpecs: d.otherSpecs ?? null,
    image: d.image ?? null,
    photoUrls: d.photoUrls ?? [],
    note: d.note ?? null,
    createdAt: d.createdAt?.toDate?.() ?? null,
    updatedAt: d.updatedAt?.toDate?.() ?? null,
  };
}

export type DeviceDto = ReturnType<typeof toDto>;

/** Newest assignment first, with anything still out ranked above returns. */
function sortDevices(rows: DeviceDto[]) {
  return rows.sort((a, b) => {
    const outA = a.status === 'ASSIGNED' ? 0 : 1;
    const outB = b.status === 'ASSIGNED' ? 0 : 1;
    if (outA !== outB) return outA - outB;
    return (b.assignedAt?.getTime() ?? 0) - (a.assignedAt?.getTime() ?? 0);
  });
}

/** Firestore caps `in` at 30 values, so id lists are queried in chunks. */
function chunk<T>(items: T[], size: number): T[][] {
  const out: T[][] = [];
  for (let i = 0; i < items.length; i += size) out.push(items.slice(i, i + size));
  return out;
}

export const deviceManagementService = {
  async list(tenantId: string) {
    const snap = await devices().where('tenantId', '==', tenantId).get();
    return sortDevices(snap.docs.map((d) => toDto(d.id, d.data() as DeviceDoc)));
  },

  /**
   * Every assignment on the platform, each carrying its store's name/slug —
   * the "who has serial X?" view. [search] matches serial, asset tag, brand,
   * model, type, location, receiver and store name/slug (case-insensitive).
   */
  async listAll(params: { search?: string; status?: string } = {}) {
    const snap = await devices().get();
    const rows = snap.docs.map((d) => toDto(d.id, d.data() as DeviceDoc));

    const tenantIds = [...new Set(rows.map((r) => r.tenantId).filter(Boolean))];
    const nameById = new Map<string, { name: string; slug: string }>();
    if (tenantIds.length) {
      const docs = await appDb().getAll(...tenantIds.map((id) => tenants().doc(id)));
      for (const d of docs) {
        const t = d.exists ? (d.data() as { name?: string; slug?: string }) : null;
        nameById.set(d.id, { name: t?.name ?? 'Unknown store', slug: t?.slug ?? '' });
      }
    }

    const withTenant = rows.map((r) => ({
      ...r,
      tenantName: nameById.get(r.tenantId)?.name ?? 'Unknown store',
      tenantSlug: nameById.get(r.tenantId)?.slug ?? '',
    }));

    const status = params.status?.trim().toUpperCase();
    const term = params.search?.trim().toLowerCase();
    const filtered = withTenant.filter((r) => {
      if (status && r.status !== status) return false;
      if (!term) return true;
      return [
        r.serialNumber,
        r.assetTag,
        r.brand,
        r.model,
        r.type,
        r.location,
        r.assignedToName,
        r.tenantName,
        r.tenantSlug,
      ].some((v) => (v ?? '').toLowerCase().includes(term));
    });

    return sortDevices(filtered as DeviceDto[]) as (DeviceDto & {
      tenantName: string;
      tenantSlug: string;
    })[];
  },

  /**
   * Assignment counts for a page of stores, in one chunked query rather than
   * two aggregations per store. `assigned` is what the Stores list shows —
   * units currently out, not the store's whole history.
   */
  async countsByTenant(tenantIds: string[]) {
    const counts = new Map<string, { total: number; assigned: number }>();
    for (const id of tenantIds) counts.set(id, { total: 0, assigned: 0 });
    if (!tenantIds.length) return counts;

    const snaps = await Promise.all(
      chunk(tenantIds, 30).map((ids) =>
        devices().where('tenantId', 'in', ids).select('tenantId', 'status').get(),
      ),
    );
    for (const snap of snaps) {
      for (const doc of snap.docs) {
        const d = doc.data() as { tenantId?: string; status?: string };
        const entry = d.tenantId ? counts.get(d.tenantId) : undefined;
        if (!entry) continue;
        entry.total += 1;
        if ((d.status ?? 'ASSIGNED') === 'ASSIGNED') entry.assigned += 1;
      }
    }
    return counts;
  },

  /** Platform-wide fleet totals for the console's stat cards. */
  async summary() {
    const snap = await devices().select('tenantId', 'status', 'amount').get();
    const holders = new Set<string>();
    let total = 0;
    let assigned = 0;
    let returned = 0;
    let unaccounted = 0; // LOST or DAMAGED
    let assignedValue = 0;

    for (const doc of snap.docs) {
      const d = doc.data() as { tenantId?: string; status?: string; amount?: number };
      const status = d.status ?? 'ASSIGNED';
      total += 1;
      if (status === 'ASSIGNED') {
        assigned += 1;
        assignedValue += d.amount ?? 0;
        if (d.tenantId) holders.add(d.tenantId);
      } else if (status === 'RETURNED') {
        returned += 1;
      } else {
        unaccounted += 1;
      }
    }

    return { total, assigned, returned, unaccounted, storesHolding: holders.size, assignedValue };
  },

  async create(tenantId: string, input: DeviceInput, actorId?: string | null) {
    const tenantDoc = await tenants().doc(tenantId).get();
    if (!tenantDoc.exists) throw new AppError(404, 'Tenant not found');

    validateImage(input.image);

    const now = FieldValue.serverTimestamp();
    const status = input.status ?? 'ASSIGNED';
    const ref = devices().doc();
    await ref.set({
      tenantId,
      type: input.type,
      brand: input.brand,
      model: input.model || null,
      color: input.color || null,
      serialNumber: input.serialNumber || null,
      assetTag: input.assetTag || null,
      status,
      condition: input.condition || null,
      // A device recorded here has been handed over — default the date to now
      // so "since when" is never blank.
      assignedAt: toDate(input.assignedAt) ?? Timestamp.now(),
      returnedAt: status === 'RETURNED' ? (toDate(input.returnedAt) ?? Timestamp.now()) : null,
      assignedToName: input.assignedToName || null,
      assignedToPhone: input.assignedToPhone || null,
      location: input.location || null,
      datePurchased: toDate(input.datePurchased),
      amount: input.amount ?? null,
      otherSpecs: input.otherSpecs || null,
      image: input.image || null,
      photoUrls: cleanPhotoUrls(input.photoUrls),
      note: input.note || null,
      createdAt: now,
      updatedAt: now,
    });

    const dto = toDto(ref.id, (await ref.get()).data() as DeviceDoc);
    if (actorId) {
      await auditService.log('TENANT', 'DEVICE_CREATE', actorId, tenantId, undefined, {
        deviceId: ref.id,
        type: dto.type,
        brand: dto.brand,
      });
    }
    return dto;
  },

  async update(deviceId: string, input: Partial<DeviceInput>, actorId?: string | null) {
    const ref = devices().doc(deviceId);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Device not found');
    const existing = doc.data() as DeviceDoc;

    validateImage(input.image);

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.type !== undefined) patch.type = input.type;
    if (input.brand !== undefined) patch.brand = input.brand;
    if (input.model !== undefined) patch.model = input.model || null;
    if (input.color !== undefined) patch.color = input.color || null;
    if (input.serialNumber !== undefined) patch.serialNumber = input.serialNumber || null;
    if (input.assetTag !== undefined) patch.assetTag = input.assetTag || null;
    if (input.condition !== undefined) patch.condition = input.condition || null;
    if (input.assignedToName !== undefined) patch.assignedToName = input.assignedToName || null;
    if (input.assignedToPhone !== undefined) patch.assignedToPhone = input.assignedToPhone || null;
    if (input.location !== undefined) patch.location = input.location || null;
    if (input.assignedAt !== undefined) patch.assignedAt = toDate(input.assignedAt);
    if (input.returnedAt !== undefined) patch.returnedAt = toDate(input.returnedAt);
    if (input.datePurchased !== undefined) patch.datePurchased = toDate(input.datePurchased);
    if (input.amount !== undefined) patch.amount = input.amount ?? null;
    if (input.otherSpecs !== undefined) patch.otherSpecs = input.otherSpecs || null;
    if (input.image !== undefined) patch.image = input.image || null;
    if (input.photoUrls !== undefined) patch.photoUrls = cleanPhotoUrls(input.photoUrls);
    if (input.note !== undefined) patch.note = input.note || null;

    // The return date follows the status unless the caller set one explicitly:
    // closing an assignment stamps today, re-opening one clears the stamp, so
    // a device can never read "out with the store" AND carry a return date.
    if (input.status !== undefined) {
      patch.status = input.status;
      const wasOut = (existing.status ?? 'ASSIGNED') === 'ASSIGNED';
      if (input.status !== 'ASSIGNED' && wasOut && input.returnedAt === undefined) {
        patch.returnedAt = Timestamp.now();
      }
      if (input.status === 'ASSIGNED' && input.returnedAt === undefined) {
        patch.returnedAt = null;
      }
    }

    await ref.set(patch, { merge: true });

    const dto = toDto(deviceId, (await ref.get()).data() as DeviceDoc);
    if (actorId) {
      await auditService.log(
        'TENANT',
        'DEVICE_UPDATE',
        actorId,
        existing.tenantId,
        { deviceId, type: existing.type, brand: existing.brand, status: existing.status ?? 'ASSIGNED' },
        { deviceId, type: dto.type, brand: dto.brand, status: dto.status },
      );
    }
    return dto;
  },

  async delete(deviceId: string, actorId?: string | null) {
    const ref = devices().doc(deviceId);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Device not found');
    const existing = doc.data() as DeviceDoc;

    await ref.delete();

    if (actorId) {
      await auditService.log(
        'TENANT',
        'DEVICE_DELETE',
        actorId,
        existing.tenantId,
        { deviceId, type: existing.type, brand: existing.brand },
        undefined,
      );
    }
    return { tenantId: existing.tenantId, type: existing.type, brand: existing.brand };
  },
};
