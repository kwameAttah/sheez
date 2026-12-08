import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';
import { customerTierService } from './customer-tier.service.js';
import { ghanaPhoneCandidates, ghanaPhonePrefixCandidates } from '../lib/phone.js';
import {
  MARKETPLACE_PLACEHOLDER_NAME,
  isSentinelPhone,
} from '../lib/marketplace-contact.js';

export interface CreateCustomerInput {
  name: string;
  phone: string;
  email?: string;
  defaultAddress?: string;
  landmark?: string;
  notes?: string;
  dateOfBirth?: string;
  workplace?: string;
  gender?: 'MALE' | 'FEMALE';
  tierId?: string;
  groupIds?: string[];
}

export interface UpdateCustomerInput {
  name?: string;
  phone?: string;
  email?: string;
  defaultAddress?: string;
  landmark?: string;
  notes?: string;
  dateOfBirth?: string | null;
  workplace?: string | null;
  gender?: 'MALE' | 'FEMALE' | null;
  tierId?: string;
  groupIds?: string[];
}

export interface CustomerListParams {
  search?: string;
  page?: number;
  limit?: number;
  tierId?: string;
  activity?: 'active' | 'inactive';
  period?: 'all' | 'today' | 'week' | 'month';
  /** Only customers labelled with this group — the group's member list. */
  groupId?: string;
}

export interface CreateAddressInput {
  customerId: string;
  label?: string;
  address: string;
  landmark?: string;
  deliveryZoneId?: string;
  isDefault?: boolean;
}

interface CustomerDoc {
  name: string;
  nameLower: string;
  phone: string;
  phoneNormalized: string;
  email: string | null;
  emailLower: string | null;
  defaultAddress: string | null;
  landmark: string | null;
  notes: string | null;
  dateOfBirth: Timestamp | null;
  workplace: string | null;
  gender: 'MALE' | 'FEMALE' | null;
  totalOrders: number;
  totalSpentCents: number;
  totalQuantity: number;
  lastOrderAt: Timestamp | null;
  tierId: string | null;
  tierName: string | null;
  tierColor: string | null;
  tierManualOverride: boolean;
  groupIds: string[];
  smsOptIn: boolean;
  smsOptInAt: Timestamp | null;
  smsOptOutAt: Timestamp | null;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface AddressDoc {
  customerId: string;
  label: string;
  address: string;
  landmark: string | null;
  deliveryZoneId: string | null;
  deliveryZoneName: string | null;
  isDefault: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

/**
 * A soft-deleted customer, parked in `customers_deleted/{customerId}`.
 *
 * Soft delete MOVES the document out of `customers` rather than flagging it in
 * place. Thirteen services read the `customers` collection directly (POS
 * lookup, SMS segments, tiers, reports, coupons, feedback, offline sync, …); a
 * `deletedAt` flag would have to be honoured by every one of them, would need a
 * composite index per existing query, and — because Firestore's `==` never
 * matches a document that lacks the field — a backfill over every existing
 * customer, where a miss makes a tenant's whole customer list vanish. Moving
 * the doc keeps all thirteen correct for free and mirrors the archive/restore
 * shape already used by `data-management.service.ts`.
 *
 * The full customer + its addresses ride along so `restore()` can put the
 * record back under its ORIGINAL id — historical `customerId` references on
 * sales and delivery orders keep resolving after a restore.
 */
interface DeletedCustomerDoc {
  customerId: string;
  // Denormalized so the trash list renders (and searches) without unpacking.
  name: string;
  nameLower: string;
  phone: string;
  phoneNormalized: string;
  totalOrders: number;
  totalSpentCents: number;
  customer: CustomerDoc;
  addresses: Array<{ id: string; data: AddressDoc }>;
  deletedAt: Timestamp;
  deletedById: string | null;
  deletedByName: string | null;
}

function customers() {
  return getTenantRoot().collection('customers');
}
function customersDeleted() {
  return getTenantRoot().collection('customers_deleted');
}
function customerAddresses() {
  return getTenantRoot().collection('customer_addresses');
}
function tiers() {
  return getTenantRoot().collection('customer_tiers');
}
function deliveryZones() {
  return getTenantRoot().collection('delivery_zones');
}
function deliveryOrders() {
  return getTenantRoot().collection('delivery_orders');
}
function sales() {
  return getTenantRoot().collection('sales');
}

function lower(value: string | null | undefined): string | null {
  return value ? value.toLowerCase() : null;
}

function normalizePhone(phone: string) {
  return phone.replace(/[\s\-]/g, '');
}

/**
 * Start of the requested calendar period, used to filter customers by when they
 * were added (`createdAt`). Ghana (Africa/Accra) is UTC, so the server's local
 * midnight matches local midnight in-store. Returns null for "all"/undefined.
 */
function periodStart(period?: string): Date | null {
  if (!period || period === 'all') return null;
  const now = new Date();
  if (period === 'today') return new Date(now.getFullYear(), now.getMonth(), now.getDate());
  if (period === 'week') {
    const d = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    d.setDate(d.getDate() - ((d.getDay() + 6) % 7)); // Monday-start week
    return d;
  }
  if (period === 'month') return new Date(now.getFullYear(), now.getMonth(), 1);
  return null;
}

/** Last-30-days ordered / not-ordered filter, applied in memory everywhere:
 *  `lastOrderAt` may be null and chaining range filters across two fields is
 *  unsupported by Firestore. */
function applyActivity<T extends { data: { lastOrderAt: Timestamp | null } }>(
  rows: T[],
  activity?: 'active' | 'inactive'
): T[] {
  if (!activity) return rows;
  const cutoff = new Date();
  cutoff.setDate(cutoff.getDate() - 30);
  return activity === 'active'
    ? rows.filter((r) => r.data.lastOrderAt && r.data.lastOrderAt.toMillis() >= cutoff.getTime())
    : rows.filter((r) => !r.data.lastOrderAt || r.data.lastOrderAt.toMillis() < cutoff.getTime());
}

async function loadAddresses(customerId: string) {
  const snap = await customerAddresses().where('customerId', '==', customerId).get();
  return snap.docs.map((d) => {
    const data = d.data() as AddressDoc;
    return {
      id: d.id,
      ...data,
      deliveryZone: data.deliveryZoneId
        ? { id: data.deliveryZoneId, name: data.deliveryZoneName }
        : null,
      createdAt: data.createdAt.toDate(),
      updatedAt: data.updatedAt.toDate(),
    };
  });
}

function toDto(
  id: string,
  data: CustomerDoc,
  options: {
    addresses?: ReturnType<typeof shapeAddress>[];
    deliveryOrdersCount?: number;
    salesCount?: number;
  } = {}
) {
  return {
    id,
    name: data.name,
    phone: data.phone,
    email: data.email,
    defaultAddress: data.defaultAddress,
    landmark: data.landmark,
    notes: data.notes,
    dateOfBirth: data.dateOfBirth?.toDate() ?? null,
    workplace: data.workplace,
    gender: data.gender ?? null,
    totalOrders: data.totalOrders,
    totalSpent: fromCents(data.totalSpentCents),
    totalQuantity: data.totalQuantity,
    lastOrderAt: data.lastOrderAt?.toDate() ?? null,
    tierId: data.tierId,
    tier: data.tierId ? { id: data.tierId, name: data.tierName, color: data.tierColor } : null,
    tierManualOverride: data.tierManualOverride,
    groupIds: data.groupIds ?? [],
    smsOptIn: data.smsOptIn,
    smsOptInAt: data.smsOptInAt?.toDate() ?? null,
    smsOptOutAt: data.smsOptOutAt?.toDate() ?? null,
    addresses: options.addresses ?? [],
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    _count: {
      ...(options.deliveryOrdersCount !== undefined
        ? { deliveryOrders: options.deliveryOrdersCount }
        : {}),
      ...(options.salesCount !== undefined ? { sales: options.salesCount } : {}),
    },
  };
}

function shapeAddress(d: { id: string; data: AddressDoc }) {
  return {
    id: d.id,
    customerId: d.data.customerId,
    label: d.data.label,
    address: d.data.address,
    landmark: d.data.landmark,
    deliveryZoneId: d.data.deliveryZoneId,
    deliveryZone: d.data.deliveryZoneId
      ? { id: d.data.deliveryZoneId, name: d.data.deliveryZoneName }
      : null,
    isDefault: d.data.isDefault,
  };
}

async function findByPhone(phone: string) {
  // phoneNormalized is strip-only, so a contact may be stored as "0249...",
  // "+233249..." or "233249...". Match across all equivalent Ghana forms so we
  // don't create duplicate records for the same number (the SMS money path also
  // dedupes recipients by the canonical number at send time).
  const candidates = ghanaPhoneCandidates(phone);
  const tried = (candidates.length ? candidates : [normalizePhone(phone)]).slice(0, 30);
  const snap = await customers()
    .where('phoneNormalized', 'in', tried)
    .limit(1)
    .get();
  return snap.empty ? null : snap.docs[0];
}

async function loadTierSnapshot(tierId: string | null | undefined) {
  if (!tierId) return { name: null, color: null };
  const doc = await tiers().doc(tierId).get();
  if (!doc.exists) return { name: null, color: null };
  const data = doc.data() as { name: string; color: string };
  return { name: data.name, color: data.color };
}

async function searchByPrefix(term: string, limit: number) {
  const lower = term.toLowerCase();
  const end = lower + '';
  // phoneNormalized is strip-only, so the same number can be stored as
  // "0553…", "+233553…", "233553…" or "553…" (see lib/phone.ts). Search must
  // match across ALL of those — the create-time dup check (findByPhone) already
  // does — or a customer becomes invisible in search yet still 409s on create.
  // ghanaPhonePrefixCandidates handles partial terms too, and returns [] for
  // digit-less terms so name/email searches skip the phone legs.
  const phonePrefixes = ghanaPhonePrefixCandidates(term);
  const merged = new Map<string, FirebaseFirestore.QueryDocumentSnapshot>();
  await Promise.all([
    customers()
      .where('nameLower', '>=', lower)
      .where('nameLower', '<=', end)
      .limit(limit)
      .get()
      .then((s) => s.docs.forEach((d) => merged.set(d.id, d))),
    ...phonePrefixes.map((prefix) =>
      customers()
        .where('phoneNormalized', '>=', prefix)
        .where('phoneNormalized', '<=', prefix + '')
        .limit(limit)
        .get()
        .then((s) => s.docs.forEach((d) => merged.set(d.id, d)))
    ),
    customers()
      .where('emailLower', '>=', lower)
      .where('emailLower', '<=', end)
      .limit(limit)
      .get()
      .then((s) => s.docs.forEach((d) => merged.set(d.id, d))),
  ]);
  return Array.from(merged.values());
}

export const customerService = {
  async list(params: CustomerListParams = {}) {
    const { search, page = 1, limit = 50, tierId, activity, period, groupId } = params;
    const skip = (page - 1) * limit;
    const start = periodStart(period);

    let rows: Array<{ id: string; data: CustomerDoc }> = [];
    let total: number;

    if (groupId) {
      // One group's members. `groupIds` is an array field, so `array-contains`
      // rides Firestore's automatic single-field index; filtering, sorting and
      // paging in memory keeps it that way. Pairing `array-contains` with
      // `orderBy(nameLower)` (or with the period range) would need a composite
      // index deployed before this screen worked at all — and a group is a
      // hand-assigned label, so the member set is small enough to hold.
      const snap = await customers().where('groupIds', 'array-contains', groupId).get();
      let members = snap.docs.map((d) => ({ id: d.id, data: d.data() as CustomerDoc }));

      if (search) {
        // Substring match over the loaded set — freer than the prefix legs the
        // collection-wide search has to use, since everything is already here.
        // The phone leg still goes through ghanaPhonePrefixCandidates: the same
        // number may be stored as "0553…", "+233553…" or "553…", and a member
        // you cannot find is a member you delete twice.
        const term = search.trim().toLowerCase();
        const phoneTerms =
          normalizePhone(term).replace(/\D/g, '').length >= 3
            ? ghanaPhonePrefixCandidates(term)
                .map((c) => c.replace(/\D/g, ''))
                .filter((c) => c.length >= 3)
            : [];
        members = members.filter((r) => {
          const name = r.data.nameLower ?? r.data.name.toLowerCase();
          if (name.includes(term) || (r.data.emailLower ?? '').includes(term)) return true;
          if (!phoneTerms.length) return false;
          const phone = (r.data.phoneNormalized ?? normalizePhone(r.data.phone)).replace(/\D/g, '');
          return phoneTerms.some((t) => phone.includes(t));
        });
      }
      if (tierId) members = members.filter((r) => r.data.tierId === tierId);
      if (start) {
        members = members.filter(
          (r) => r.data.createdAt && r.data.createdAt.toMillis() >= start.getTime()
        );
      }
      members = applyActivity(members, activity);
      members.sort((a, b) => a.data.name.localeCompare(b.data.name));
      total = members.length;
      rows = members.slice(skip, skip + limit);
    } else if (search) {
      const candidates = await searchByPrefix(search, limit * 4);
      let filtered = candidates.map((d) => ({ id: d.id, data: d.data() as CustomerDoc }));
      if (tierId) filtered = filtered.filter((r) => r.data.tierId === tierId);
      if (start) {
        filtered = filtered.filter(
          (r) => r.data.createdAt && r.data.createdAt.toMillis() >= start.getTime()
        );
      }
      filtered = applyActivity(filtered, activity);
      filtered.sort((a, b) => a.data.name.localeCompare(b.data.name));
      total = filtered.length;
      rows = filtered.slice(skip, skip + limit);
    } else if (start) {
      // Period filter: range + orderBy on the SAME field (createdAt) keeps this
      // a single-field index — no composite index required. Newest first.
      const q = customers().where('createdAt', '>=', Timestamp.fromDate(start));
      const totalSnap = await q.count().get();
      total = totalSnap.data().count;
      const docsSnap = await q.orderBy('createdAt', 'desc').offset(skip).limit(limit).get();
      rows = docsSnap.docs.map((d) => ({ id: d.id, data: d.data() as CustomerDoc }));
    } else {
      let q: FirebaseFirestore.Query = customers();
      if (tierId) q = q.where('tierId', '==', tierId);
      const totalSnap = await q.count().get();
      total = totalSnap.data().count;
      const docsSnap = await q.orderBy('nameLower', 'asc').offset(skip).limit(limit).get();
      rows = docsSnap.docs.map((d) => ({ id: d.id, data: d.data() as CustomerDoc }));

      rows = applyActivity(rows, activity);
    }

    const enriched = await Promise.all(
      rows.map(async (r) => {
        const [addrSnap, deliveryCount] = await Promise.all([
          customerAddresses().where('customerId', '==', r.id).get(),
          deliveryOrders().where('customerId', '==', r.id).count().get(),
        ]);
        const addresses = addrSnap.docs.map((d) =>
          shapeAddress({ id: d.id, data: d.data() as AddressDoc })
        );
        return toDto(r.id, r.data, {
          addresses,
          deliveryOrdersCount: deliveryCount.data().count,
        });
      })
    );

    return {
      data: enriched,
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  /**
   * Total / male / female customer counts for the requested period (by
   * `createdAt`). Index-safe: "all" uses single-field `.count()` aggregations;
   * bounded periods use one single-field range query and count gender in-memory.
   */
  async getStats(period?: string): Promise<{ total: number; male: number; female: number }> {
    const start = periodStart(period);
    if (!start) {
      const [totalSnap, maleSnap, femaleSnap] = await Promise.all([
        customers().count().get(),
        customers().where('gender', '==', 'MALE').count().get(),
        customers().where('gender', '==', 'FEMALE').count().get(),
      ]);
      return {
        total: totalSnap.data().count,
        male: maleSnap.data().count,
        female: femaleSnap.data().count,
      };
    }

    const snap = await customers()
      .where('createdAt', '>=', Timestamp.fromDate(start))
      .select('gender')
      .get();
    let male = 0;
    let female = 0;
    for (const doc of snap.docs) {
      const g = (doc.data() as { gender?: string }).gender;
      if (g === 'MALE') male++;
      else if (g === 'FEMALE') female++;
    }
    return { total: snap.size, male, female };
  },

  async getById(id: string) {
    const doc = await customers().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Customer not found');
    const data = doc.data() as CustomerDoc;
    const addresses = await loadAddresses(id);
    return toDto(id, data, { addresses });
  },

  async getByPhone(phone: string) {
    const docSnap = await findByPhone(phone);
    if (!docSnap) throw new AppError(404, 'Customer not found');
    const data = docSnap.data() as CustomerDoc;
    const addresses = await loadAddresses(docSnap.id);
    return toDto(docSnap.id, data, { addresses });
  },

  async searchByPhone(query: string) {
    const candidates = await searchByPrefix(query, 10);
    const enriched = await Promise.all(
      candidates.map(async (d) => {
        const data = d.data() as CustomerDoc;
        const addresses = await loadAddresses(d.id);
        return toDto(d.id, data, { addresses });
      })
    );
    enriched.sort((a, b) => b.totalOrders - a.totalOrders);
    return enriched.slice(0, 10);
  },

  async lookupByPhone(phone: string) {
    const docSnap = await findByPhone(phone);
    if (!docSnap) return null;
    const data = docSnap.data() as CustomerDoc;
    const [addresses, deliveryCount, salesCount] = await Promise.all([
      loadAddresses(docSnap.id),
      deliveryOrders().where('customerId', '==', docSnap.id).count().get(),
      sales().where('customerId', '==', docSnap.id).count().get(),
    ]);
    return toDto(docSnap.id, data, {
      addresses,
      deliveryOrdersCount: deliveryCount.data().count,
      salesCount: salesCount.data().count,
    });
  },

  /**
   * Find a customer by phone or create one. Used by the public storefront
   * (sheez-app.web.app) where guest orders need a customer record but we
   * don't want to fail on duplicates. If the existing record's name has
   * drifted, the name is updated to the latest value supplied.
   */
  async findOrCreateByPhone(input: {
    phone: string;
    name: string;
    email?: string;
    defaultAddress?: string;
  }) {
    const existing = await findByPhone(input.phone);
    if (existing) {
      const data = existing.data() as CustomerDoc;
      const patch: Record<string, unknown> = {};
      if (data.name !== input.name) {
        patch.name = input.name;
        patch.nameLower = input.name.toLowerCase();
      }
      // Backfill email only when the customer has none yet — never clobber an
      // existing email with a (possibly different) one supplied at checkout.
      if (input.email && !data.email) {
        patch.email = input.email;
        patch.emailLower = input.email.toLowerCase();
      }
      if (Object.keys(patch).length > 0) {
        patch.updatedAt = FieldValue.serverTimestamp();
        await customers().doc(existing.id).update(patch);
      }
      const after = await customers().doc(existing.id).get();
      return toDto(existing.id, after.data() as CustomerDoc, { addresses: [] });
    }
    return this.create({
      name: input.name,
      phone: input.phone,
      email: input.email,
      defaultAddress: input.defaultAddress,
    });
  },

  /**
   * Find or create the customer behind a marketplace (WhatsApp) order.
   *
   * A marketplace customer is identified two ways at once and they can disagree:
   * the partner's stable `profileId`, and the phone number they gave. Resolution
   * is **profileId first**, because that is the identity that survives a customer
   * changing their number, and because it is how every order placed before real
   * contact details were required was filed — under a sentinel
   * `asetena:{profileId}` phone that nobody could ring.
   *
   * Finding such a record UPGRADES it in place: the real phone and name are
   * written onto the same document id, so the customer keeps their order history,
   * their totals and their tier. Minting a fresh record on the first order that
   * carried a phone would have silently split every returning customer in two —
   * and the split would only be visible as a tier that quietly reset.
   *
   * Falls back to the ordinary phone match, so a WhatsApp customer who has also
   * ordered at the counter lands on the record the shop already has.
   */
  async findOrCreateForMarketplace(input: {
    profileId: string;
    phone: string;
    name: string;
    defaultAddress?: string;
  }) {
    // `==` never matches a document that lacks the field, so records written
    // before this existed simply don't match — no backfill, no index deploy
    // (single-field indexes are automatic).
    const byProfile = input.profileId
      ? await customers()
          .where('marketplaceProfileId', '==', input.profileId)
          .limit(1)
          .get()
      : null;
    const existing = (!byProfile?.empty && byProfile?.docs[0]) || (await findByPhone(input.phone));

    if (existing) {
      const data = existing.data() as CustomerDoc & { marketplaceProfileId?: string };
      const patch: Record<string, unknown> = {};
      // The sentinel is not a phone; a real one always wins over it. A real
      // stored number is left alone — the shop may have corrected it by hand.
      if (!data.phone || isSentinelPhone(data.phone)) {
        patch.phone = input.phone;
        patch.phoneNormalized = normalizePhone(input.phone);
      }
      // Same rule for the placeholder name every marketplace order used to carry.
      if (!data.name || data.name === MARKETPLACE_PLACEHOLDER_NAME) {
        patch.name = input.name;
        patch.nameLower = input.name.toLowerCase();
      }
      if (input.profileId && data.marketplaceProfileId !== input.profileId) {
        patch.marketplaceProfileId = input.profileId;
      }
      if (input.defaultAddress && !data.defaultAddress) {
        patch.defaultAddress = input.defaultAddress;
      }
      if (Object.keys(patch).length > 0) {
        patch.updatedAt = FieldValue.serverTimestamp();
        await customers().doc(existing.id).update(patch);
      }
      const after = await customers().doc(existing.id).get();
      return toDto(existing.id, after.data() as CustomerDoc, { addresses: [] });
    }

    const created = await this.create({
      name: input.name,
      phone: input.phone,
      defaultAddress: input.defaultAddress,
    });
    if (input.profileId) {
      await customers().doc(created.id).update({
        marketplaceProfileId: input.profileId,
        updatedAt: FieldValue.serverTimestamp(),
      });
    }
    return created;
  },

  async create(input: CreateCustomerInput) {
    const existing = await findByPhone(input.phone);
    if (existing) {
      // Name the existing record: the stored phone may be in a different format
      // than what was typed (e.g. +233… vs 0…), so without this the user can't
      // tell which customer the 409 is about.
      const d = existing.data() as { name?: string; phone?: string };
      throw new AppError(
        409,
        `Customer with this phone number already exists: "${d.name ?? 'unnamed'}" (${d.phone ?? input.phone})`
      );
    }
    const tier = await loadTierSnapshot(input.tierId);

    const ref = customers().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      name: input.name,
      nameLower: input.name.toLowerCase(),
      phone: input.phone,
      phoneNormalized: normalizePhone(input.phone),
      email: input.email ?? null,
      emailLower: lower(input.email),
      defaultAddress: input.defaultAddress ?? null,
      landmark: input.landmark ?? null,
      notes: input.notes ?? null,
      dateOfBirth: input.dateOfBirth ? Timestamp.fromDate(new Date(input.dateOfBirth)) : null,
      workplace: input.workplace ?? null,
      gender: input.gender ?? null,
      totalOrders: 0,
      totalSpentCents: 0,
      totalQuantity: 0,
      lastOrderAt: null,
      tierId: input.tierId ?? null,
      tierName: tier.name,
      tierColor: tier.color,
      tierManualOverride: !!input.tierId,
      groupIds: input.groupIds ?? [],
      smsOptIn: true,
      smsOptInAt: now,
      smsOptOutAt: null,
      createdAt: now,
      updatedAt: now,
    });

    if (!input.tierId) {
      customerTierService.evaluateTier(ref.id).catch(console.error);
    }

    const after = await ref.get();
    return toDto(ref.id, after.data() as CustomerDoc, { addresses: [] });
  },

  async update(id: string, input: UpdateCustomerInput) {
    const ref = customers().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Customer not found');
    const cur = existing.data() as CustomerDoc;

    if (input.phone && input.phone !== cur.phone) {
      if (await findByPhone(input.phone)) {
        throw new AppError(409, 'Phone number already in use');
      }
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.phone !== undefined) {
      patch.phone = input.phone;
      patch.phoneNormalized = normalizePhone(input.phone);
    }
    if (input.email !== undefined) {
      patch.email = input.email ?? null;
      patch.emailLower = lower(input.email);
    }
    if (input.defaultAddress !== undefined) patch.defaultAddress = input.defaultAddress ?? null;
    if (input.landmark !== undefined) patch.landmark = input.landmark ?? null;
    if (input.notes !== undefined) patch.notes = input.notes ?? null;
    if (input.dateOfBirth !== undefined) {
      patch.dateOfBirth = input.dateOfBirth
        ? Timestamp.fromDate(new Date(input.dateOfBirth))
        : null;
    }
    if (input.workplace !== undefined) patch.workplace = input.workplace ?? null;
    if (input.gender !== undefined) patch.gender = input.gender ?? null;
    if (input.tierId !== undefined) {
      const tier = await loadTierSnapshot(input.tierId);
      patch.tierId = input.tierId;
      patch.tierName = tier.name;
      patch.tierColor = tier.color;
      patch.tierManualOverride = true;
    }
    if (input.groupIds !== undefined) patch.groupIds = input.groupIds;

    await ref.update(patch);
    const after = await ref.get();
    const addresses = await loadAddresses(id);
    return toDto(ref.id, after.data() as CustomerDoc, { addresses });
  },

  /** Opt a customer in/out of SMS marketing (compliance opt-out trail). */
  async setSmsConsent(id: string, optIn: boolean) {
    const ref = customers().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Customer not found');
    const now = FieldValue.serverTimestamp();
    await ref.update(
      optIn
        ? { smsOptIn: true, smsOptInAt: now, smsOptOutAt: null, updatedAt: now }
        : { smsOptIn: false, smsOptOutAt: now, updatedAt: now },
    );
    const after = await ref.get();
    const addresses = await loadAddresses(id);
    return toDto(id, after.data() as CustomerDoc, { addresses });
  },

  async addAddress(input: CreateAddressInput) {
    const customerDoc = await customers().doc(input.customerId).get();
    if (!customerDoc.exists) throw new AppError(404, 'Customer not found');

    if (input.isDefault) {
      const existing = await customerAddresses()
        .where('customerId', '==', input.customerId)
        .where('isDefault', '==', true)
        .get();
      await Promise.all(
        existing.docs.map((d) =>
          d.ref.update({ isDefault: false, updatedAt: FieldValue.serverTimestamp() })
        )
      );
    }

    let zoneName: string | null = null;
    if (input.deliveryZoneId) {
      const z = await deliveryZones().doc(input.deliveryZoneId).get();
      if (z.exists) zoneName = (z.data() as { name: string }).name;
    }

    const ref = customerAddresses().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      customerId: input.customerId,
      label: input.label || 'Home',
      address: input.address,
      landmark: input.landmark ?? null,
      deliveryZoneId: input.deliveryZoneId ?? null,
      deliveryZoneName: zoneName,
      isDefault: input.isDefault || false,
      createdAt: now,
      updatedAt: now,
    });
    const after = await ref.get();
    return shapeAddress({ id: ref.id, data: after.data() as AddressDoc });
  },

  async deleteAddress(addressId: string) {
    const ref = customerAddresses().doc(addressId);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Address not found');
    await ref.delete();
    return { message: 'Address deleted' };
  },

  async getOrderHistory(customerId: string, params: { page?: number; limit?: number } = {}) {
    const { page = 1, limit = 20 } = params;
    const customerDoc = await customers().doc(customerId).get();
    if (!customerDoc.exists) throw new AppError(404, 'Customer not found');

    const [delSnap, salesSnap] = await Promise.all([
      deliveryOrders().where('customerId', '==', customerId).orderBy('createdAt', 'desc').get(),
      sales()
        .where('customerId', '==', customerId)
        .where('isVoided', '==', false)
        .orderBy('createdAt', 'desc')
        .get(),
    ]);

    const combined = [
      ...delSnap.docs.map((d) => {
        const data = d.data() as Record<string, unknown> & { orderNumber: string; createdAt: Timestamp };
        return { ...data, id: d.id, orderType: 'DELIVERY' as const, orderNumber: data.orderNumber, date: data.createdAt.toDate() };
      }),
      ...salesSnap.docs.map((d) => {
        const data = d.data() as Record<string, unknown> & { receiptNumber: string; createdAt: Timestamp };
        return { ...data, id: d.id, orderType: 'POS' as const, orderNumber: data.receiptNumber, date: data.createdAt.toDate() };
      }),
    ].sort((a, b) => b.date.getTime() - a.date.getTime());

    const total = combined.length;
    const skip = (page - 1) * limit;
    return {
      data: combined.slice(skip, skip + limit),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getProfile(id: string) {
    const customerDoc = await customers().doc(id).get();
    if (!customerDoc.exists) throw new AppError(404, 'Customer not found');
    const data = customerDoc.data() as CustomerDoc;
    const addresses = await loadAddresses(id);
    const dto = toDto(id, data, { addresses });

    const monthsSinceCreated = Math.max(
      1,
      (Date.now() - data.createdAt.toMillis()) / (1000 * 60 * 60 * 24 * 30)
    );
    const purchaseFrequency = Math.round((data.totalOrders / monthsSinceCreated) * 10) / 10;

    const [salesSnap, delSnap] = await Promise.all([
      sales()
        .where('customerId', '==', id)
        .where('isVoided', '==', false)
        .orderBy('createdAt', 'desc')
        .limit(10)
        .get(),
      deliveryOrders().where('customerId', '==', id).orderBy('createdAt', 'desc').limit(10).get(),
    ]);

    const recentOrders = [
      ...salesSnap.docs.map((s) => {
        const sd = s.data() as { receiptNumber: string; totalCents: number; createdAt: Timestamp; items?: Array<{ productName: string; quantity: number }> };
        return {
          orderType: 'POS' as const,
          orderNumber: sd.receiptNumber,
          total: fromCents(sd.totalCents),
          date: sd.createdAt.toDate().toISOString(),
          items: sd.items ?? [],
        };
      }),
      ...delSnap.docs.map((d) => {
        const dd = d.data() as { orderNumber: string; totalCents: number; createdAt: Timestamp; items?: Array<{ productName: string; quantity: number }> };
        return {
          orderType: 'DELIVERY' as const,
          orderNumber: dd.orderNumber,
          total: fromCents(dd.totalCents),
          date: dd.createdAt.toDate().toISOString(),
          items: dd.items ?? [],
        };
      }),
    ]
      .sort((a, b) => new Date(b.date).getTime() - new Date(a.date).getTime())
      .slice(0, 10);

    const sixMonthsAgo = new Date();
    sixMonthsAgo.setMonth(sixMonthsAgo.getMonth() - 6);
    const chartSnap = await sales()
      .where('customerId', '==', id)
      .where('isVoided', '==', false)
      .where('createdAt', '>=', Timestamp.fromDate(sixMonthsAgo))
      .get();
    const monthly = new Map<string, { total: number; orderCount: number }>();
    for (let i = 5; i >= 0; i--) {
      const d = new Date();
      d.setMonth(d.getMonth() - i);
      const key = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
      monthly.set(key, { total: 0, orderCount: 0 });
    }
    for (const s of chartSnap.docs) {
      const sd = s.data() as { totalCents: number; createdAt: Timestamp };
      const d = sd.createdAt.toDate();
      const key = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
      const entry = monthly.get(key);
      if (entry) {
        entry.total += fromCents(sd.totalCents);
        entry.orderCount++;
      }
    }
    const monthlySpending = Array.from(monthly.entries()).map(([month, data]) => ({
      month,
      total: Math.round(data.total * 100) / 100,
      orderCount: data.orderCount,
    }));

    return { ...dto, purchaseFrequency, recentOrders, monthlySpending };
  },

  async bulkCreate(
    rows: Array<{
      row: number;
      name?: string;
      phone?: string | number;
      email?: string;
      defaultAddress?: string;
      landmark?: string;
      notes?: string;
      workplace?: string;
    }>,
    options: { groupIds?: string[] } = {}
  ) {
    const errors: Array<{ row: number; message: string }> = [];
    const validRows: Array<{
      row: number;
      name: string;
      phone: string;
      phoneNormalized: string;
      email?: string;
      defaultAddress?: string;
      landmark?: string;
      notes?: string;
      workplace?: string;
    }> = [];

    for (const r of rows) {
      const name = typeof r.name === 'string' ? r.name.trim() : '';
      if (!name) {
        errors.push({ row: r.row, message: 'Name is required' });
        continue;
      }
      let phoneRaw =
        typeof r.phone === 'string' || typeof r.phone === 'number' ? String(r.phone).trim() : '';
      const phone = phoneRaw.replace(/[\s\-]/g, '');
      if (!phone) {
        errors.push({ row: r.row, message: 'Phone is required' });
        continue;
      }
      const email = typeof r.email === 'string' ? r.email.trim() : undefined;
      if (email && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
        errors.push({ row: r.row, message: `Invalid email: ${email}` });
        continue;
      }
      validRows.push({
        row: r.row,
        name,
        phone,
        phoneNormalized: phone,
        email: email || undefined,
        defaultAddress: typeof r.defaultAddress === 'string' ? r.defaultAddress.trim() || undefined : undefined,
        landmark: typeof r.landmark === 'string' ? r.landmark.trim() || undefined : undefined,
        notes: typeof r.notes === 'string' ? r.notes.trim() || undefined : undefined,
        workplace: typeof r.workplace === 'string' ? r.workplace.trim() || undefined : undefined,
      });
    }

    if (validRows.length === 0) {
      return { created: 0, skipped: 0, errors };
    }

    // Filter out existing phones (chunked WHERE-IN, max 30).
    const existingSet = new Set<string>();
    for (let i = 0; i < validRows.length; i += 30) {
      const slice = validRows.slice(i, i + 30).map((r) => r.phoneNormalized);
      const snap = await customers()
        .where('phoneNormalized', 'in', slice)
        .select('phoneNormalized')
        .get();
      snap.docs.forEach((d) =>
        existingSet.add((d.data() as { phoneNormalized: string }).phoneNormalized)
      );
    }
    const toInsert = validRows.filter((r) => !existingSet.has(r.phoneNormalized));
    const skipped = validRows.length - toInsert.length;

    const now = FieldValue.serverTimestamp();
    for (let i = 0; i < toInsert.length; i += 400) {
      const slice = toInsert.slice(i, i + 400);
      const batch = customers().firestore.batch();
      for (const r of slice) {
        const ref = customers().doc();
        batch.set(ref, {
          name: r.name,
          nameLower: r.name.toLowerCase(),
          phone: r.phone,
          phoneNormalized: r.phoneNormalized,
          email: r.email ?? null,
          emailLower: r.email ? r.email.toLowerCase() : null,
          defaultAddress: r.defaultAddress ?? null,
          landmark: r.landmark ?? null,
          notes: r.notes ?? null,
          dateOfBirth: null,
          workplace: r.workplace ?? null,
          gender: null,
          totalOrders: 0,
          totalSpentCents: 0,
          totalQuantity: 0,
          lastOrderAt: null,
          tierId: null,
          tierName: null,
          tierColor: null,
          tierManualOverride: false,
          groupIds: options.groupIds ?? [],
          smsOptIn: true,
          smsOptInAt: now,
          smsOptOutAt: null,
          createdAt: now,
          updatedAt: now,
        });
      }
      await batch.commit();
    }

    return { created: toInsert.length, skipped, errors };
  },

  /**
   * Soft delete: move the customer (and its addresses) into `customers_deleted`.
   * The record leaves every live query — list, stats, POS lookup, SMS
   * audiences, tiers, reports — but stays restorable under the same id.
   *
   * Ordering is deliberate: the trash doc is written FIRST so a mid-way failure
   * can never lose the record, and each step is idempotent, so a retry of a
   * half-finished delete converges (set overwrites; deletes become no-ops).
   */
  async softDelete(id: string, actor?: { id?: string | null; name?: string | null }) {
    const ref = customers().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Customer not found');
    const data = doc.data() as CustomerDoc;

    const addrSnap = await customerAddresses().where('customerId', '==', id).get();

    await customersDeleted()
      .doc(id)
      .set({
        customerId: id,
        name: data.name,
        nameLower: data.nameLower ?? data.name.toLowerCase(),
        phone: data.phone,
        phoneNormalized: data.phoneNormalized ?? normalizePhone(data.phone),
        totalOrders: data.totalOrders ?? 0,
        totalSpentCents: data.totalSpentCents ?? 0,
        customer: data,
        addresses: addrSnap.docs.map((d) => ({ id: d.id, data: d.data() })),
        deletedAt: FieldValue.serverTimestamp(),
        deletedById: actor?.id ?? null,
        deletedByName: actor?.name ?? null,
      });

    for (let i = 0; i < addrSnap.docs.length; i += 400) {
      const slice = addrSnap.docs.slice(i, i + 400);
      const batch = customerAddresses().firestore.batch();
      slice.forEach((d) => batch.delete(d.ref));
      await batch.commit();
    }
    await ref.delete();

    return { id, name: data.name, message: 'Customer moved to trash' };
  },

  /** Soft-delete many at once (the list's multi-select). Missing/already-deleted
   *  ids are counted as failures rather than aborting the whole run. */
  async softDeleteMany(ids: string[], actor?: { id?: string | null; name?: string | null }) {
    const unique = Array.from(new Set(ids));
    let deleted = 0;
    const failed: Array<{ id: string; message: string }> = [];
    // Small concurrency: each delete is ~4 round trips, and a page-select can
    // send dozens of ids.
    for (let i = 0; i < unique.length; i += 10) {
      const slice = unique.slice(i, i + 10);
      await Promise.all(
        slice.map(async (id) => {
          try {
            await this.softDelete(id, actor);
            deleted++;
          } catch (err) {
            failed.push({ id, message: err instanceof Error ? err.message : 'Failed' });
          }
        })
      );
    }
    return { deleted, failed };
  },

  /** The trash, newest deletion first. */
  async listDeleted(params: { page?: number; limit?: number; search?: string } = {}) {
    const { page = 1, limit = 25, search } = params;
    const skip = (page - 1) * limit;

    let rows: Array<{ id: string; data: DeletedCustomerDoc }>;
    let total: number;

    if (search) {
      // Same name/phone prefix legs as the live search, on the trash collection.
      // Each leg ranges over a single field, so no composite index is needed.
      const term = search.toLowerCase();
      const merged = new Map<string, FirebaseFirestore.QueryDocumentSnapshot>();
      await Promise.all([
        customersDeleted()
          .where('nameLower', '>=', term)
          .where('nameLower', '<=', term + '')
          .limit(limit * 4)
          .get()
          .then((s) => s.docs.forEach((d) => merged.set(d.id, d))),
        ...ghanaPhonePrefixCandidates(search).map((prefix) =>
          customersDeleted()
            .where('phoneNormalized', '>=', prefix)
            .where('phoneNormalized', '<=', prefix + '')
            .limit(limit * 4)
            .get()
            .then((s) => s.docs.forEach((d) => merged.set(d.id, d)))
        ),
      ]);
      const all = Array.from(merged.values())
        .map((d) => ({ id: d.id, data: d.data() as DeletedCustomerDoc }))
        .sort((a, b) => (b.data.deletedAt?.toMillis() ?? 0) - (a.data.deletedAt?.toMillis() ?? 0));
      total = all.length;
      rows = all.slice(skip, skip + limit);
    } else {
      const totalSnap = await customersDeleted().count().get();
      total = totalSnap.data().count;
      const snap = await customersDeleted()
        .orderBy('deletedAt', 'desc')
        .offset(skip)
        .limit(limit)
        .get();
      rows = snap.docs.map((d) => ({ id: d.id, data: d.data() as DeletedCustomerDoc }));
    }

    return {
      data: rows.map((r) => ({
        id: r.id,
        name: r.data.name,
        phone: r.data.phone,
        email: r.data.customer?.email ?? null,
        totalOrders: r.data.totalOrders ?? 0,
        totalSpent: fromCents(r.data.totalSpentCents ?? 0),
        addressCount: r.data.addresses?.length ?? 0,
        deletedAt: r.data.deletedAt?.toDate() ?? null,
        deletedBy: r.data.deletedByName ?? null,
      })),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  /** Put a soft-deleted customer back, under its original id. */
  async restore(id: string) {
    const trashRef = customersDeleted().doc(id);
    const snap = await trashRef.get();
    if (!snap.exists) throw new AppError(404, 'Deleted customer not found');
    const rec = snap.data() as DeletedCustomerDoc;

    // The number can be re-registered while the record sits in the trash (POS
    // lookup and the storefront both auto-create on an unknown phone). Restoring
    // over that would leave two live customers with one number — which the
    // create path 409s to prevent — so refuse and let the user merge manually.
    const clash = await findByPhone(rec.customer?.phone ?? rec.phone);
    if (clash) {
      const d = clash.data() as { name?: string };
      throw new AppError(
        409,
        `Can't restore: "${d.name ?? 'another customer'}" now uses ${rec.phone}. Change or delete that customer first.`
      );
    }

    await customers()
      .doc(id)
      // updatedAt is bumped so the offline delta sync re-upserts the customer on
      // clients that dropped it when it was deleted.
      .set({ ...rec.customer, updatedAt: FieldValue.serverTimestamp() });

    for (const addr of rec.addresses ?? []) {
      await customerAddresses().doc(addr.id).set(addr.data);
    }
    await trashRef.delete();

    const after = await customers().doc(id).get();
    const addresses = await loadAddresses(id);
    return toDto(id, after.data() as CustomerDoc, { addresses });
  },

  /** Permanently drop one trashed customer — unrecoverable. */
  async purgeDeleted(id: string) {
    const ref = customersDeleted().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Deleted customer not found');
    await ref.delete();
    return { id, message: 'Customer permanently deleted' };
  },

  /** Permanently drop everything in the trash — unrecoverable. */
  async emptyTrash() {
    let purged = 0;
    while (true) {
      const snap = await customersDeleted().limit(400).get();
      if (snap.empty) break;
      const batch = customersDeleted().firestore.batch();
      snap.docs.forEach((d) => batch.delete(d.ref));
      await batch.commit();
      purged += snap.size;
      if (snap.size < 400) break;
    }
    return { purged };
  },

  /** Ids soft-deleted since [since] — the offline sync's customer tombstones. */
  async deletedIdsSince(since: Date): Promise<string[]> {
    const snap = await customersDeleted()
      .where('deletedAt', '>=', Timestamp.fromDate(since))
      .select()
      .get();
    return snap.docs.map((d) => d.id);
  },
};
