import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { CustomerSegmentType } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

interface SegmentDoc {
  name: string;
  nameLower: string;
  type: CustomerSegmentType;
  description: string | null;
  tierId: string | null;
  tierName: string | null;
  tierColor: string | null;
  groupId: string | null;
  groupName: string | null;
  rules: SegmentRules | null;
  customerCount: number;
  isActive: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface SegmentRules {
  minOrders?: number | null;
  minSpent?: number | null;
  lastOrderWithinDays?: number | null;
}

interface MemberDoc {
  segmentId: string;
  customerId: string;
  createdAt: Timestamp;
}

function segments() {
  return getTenantRoot().collection('customer_segments');
}
function members() {
  return getTenantRoot().collection('customer_segment_members');
}
function customers() {
  return getTenantRoot().collection('customers');
}
function tiers() {
  return getTenantRoot().collection('customer_tiers');
}
function campaignSegments() {
  return getTenantRoot().collection('sms_campaign_segments');
}

function memberId(segmentId: string, customerId: string) {
  return `${segmentId}__${customerId}`;
}

async function loadTierSnapshot(tierId: string | null | undefined) {
  if (!tierId) return { name: null, color: null };
  const doc = await tiers().doc(tierId).get();
  if (!doc.exists) return { name: null, color: null };
  const data = doc.data() as { name: string; color: string };
  return { name: data.name, color: data.color };
}

async function findByName(name: string) {
  const snap = await segments().where('nameLower', '==', name.toLowerCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

async function countCampaignSegments(segmentId: string) {
  const snap = await campaignSegments()
    .where('segmentId', '==', segmentId)
    .count()
    .get();
  return snap.data().count;
}

async function countMembers(segmentId: string) {
  const snap = await members().where('segmentId', '==', segmentId).count().get();
  return snap.data().count;
}

function toDto(id: string, data: SegmentDoc, membersCount: number, campaignsCount: number) {
  return {
    id,
    name: data.name,
    type: data.type,
    description: data.description,
    tierId: data.tierId,
    tier: data.tierId ? { id: data.tierId, name: data.tierName, color: data.tierColor } : null,
    groupId: data.groupId ?? null,
    rules: data.rules,
    customerCount: data.customerCount,
    isActive: data.isActive,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    _count: { members: membersCount, campaignSegments: campaignsCount },
  };
}

export const smsSegmentService = {
  async list() {
    // Fetch active segments and order in memory to avoid an
    // (isActive, createdAt) composite index — segment volume per tenant is tiny,
    // and this mirrors the in-memory ordering used by sms-campaign.service.list().
    const snap = await segments().where('isActive', '==', true).get();
    const docs = snap.docs.sort(
      (a, b) =>
        ((b.data() as SegmentDoc).createdAt?.toMillis() ?? 0) -
        ((a.data() as SegmentDoc).createdAt?.toMillis() ?? 0),
    );
    return Promise.all(
      docs.map(async (d) => {
        const [m, c] = await Promise.all([countMembers(d.id), countCampaignSegments(d.id)]);
        return toDto(d.id, d.data() as SegmentDoc, m, c);
      })
    );
  },

  async getById(id: string) {
    const doc = await segments().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Segment not found');
    const [m, c] = await Promise.all([countMembers(id), countCampaignSegments(id)]);
    return toDto(doc.id, doc.data() as SegmentDoc, m, c);
  },

  async create(input: {
    name: string;
    type: CustomerSegmentType;
    description?: string;
    tierId?: string;
    rules?: SegmentRules;
  }) {
    if (await findByName(input.name)) {
      throw new AppError(409, 'A segment with this name already exists');
    }
    if (input.type === 'TIER_BASED' && !input.tierId) {
      throw new AppError(400, 'Tier ID is required for tier-based segments');
    }
    if (input.type === 'RULE_BASED' && !input.rules) {
      throw new AppError(400, 'Rules are required for rule-based segments');
    }

    const tier = input.type === 'TIER_BASED' ? await loadTierSnapshot(input.tierId) : { name: null, color: null };
    const ref = segments().doc();
    const now = FieldValue.serverTimestamp();

    // Convert money rules to cents at write time.
    const rulesNormalized: SegmentRules | null =
      input.type === 'RULE_BASED' && input.rules
        ? {
            minOrders: input.rules.minOrders ?? null,
            minSpent:
              input.rules.minSpent !== undefined && input.rules.minSpent !== null
                ? toCents(input.rules.minSpent)
                : null,
            lastOrderWithinDays: input.rules.lastOrderWithinDays ?? null,
          }
        : null;

    await ref.set({
      name: input.name,
      nameLower: input.name.toLowerCase(),
      type: input.type,
      description: input.description ?? null,
      tierId: input.type === 'TIER_BASED' ? input.tierId ?? null : null,
      tierName: tier.name,
      tierColor: tier.color,
      rules: rulesNormalized,
      customerCount: 0,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });

    const count = (await this.resolveMembers(ref.id)).length;
    await ref.update({
      customerCount: count,
      updatedAt: FieldValue.serverTimestamp(),
    });
    const after = await ref.get();
    return toDto(ref.id, after.data() as SegmentDoc, count, 0);
  },

  async update(
    id: string,
    input: {
      name?: string;
      description?: string;
      tierId?: string;
      rules?: SegmentRules;
    }
  ) {
    const ref = segments().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Segment not found');
    const cur = existing.data() as SegmentDoc;

    if (input.name && input.name !== cur.name) {
      if (await findByName(input.name)) {
        throw new AppError(409, 'A segment with this name already exists');
      }
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.description !== undefined) patch.description = input.description ?? null;
    if (input.tierId !== undefined) {
      const tier = await loadTierSnapshot(input.tierId);
      patch.tierId = input.tierId;
      patch.tierName = tier.name;
      patch.tierColor = tier.color;
    }
    if (input.rules !== undefined) {
      patch.rules = {
        minOrders: input.rules.minOrders ?? null,
        minSpent:
          input.rules.minSpent !== undefined && input.rules.minSpent !== null
            ? toCents(input.rules.minSpent)
            : null,
        lastOrderWithinDays: input.rules.lastOrderWithinDays ?? null,
      };
    }

    await ref.update(patch);
    const count = (await this.resolveMembers(id)).length;
    await ref.update({ customerCount: count });
    const after = await ref.get();
    const campaignsCount = await countCampaignSegments(id);
    return toDto(ref.id, after.data() as SegmentDoc, count, campaignsCount);
  },

  async delete(id: string) {
    const ref = segments().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Segment not found');
    await ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
    return { message: 'Segment deleted successfully' };
  },

  async resolveMembers(
    segmentId: string
  ): Promise<Array<{ id: string; name: string; phone: string }>> {
    const segDoc = await segments().doc(segmentId).get();
    if (!segDoc.exists) throw new AppError(404, 'Segment not found');
    const segment = segDoc.data() as SegmentDoc;

    if (segment.type === 'ALL') {
      const snap = await customers().where('smsOptIn', '==', true).get();
      return snap.docs.map((d) => {
        const data = d.data() as { name: string; phone: string };
        return { id: d.id, name: data.name, phone: data.phone };
      });
    }

    if (segment.type === 'TIER_BASED') {
      if (!segment.tierId) return [];
      const snap = await customers()
        .where('smsOptIn', '==', true)
        .where('tierId', '==', segment.tierId)
        .get();
      return snap.docs.map((d) => {
        const data = d.data() as { name: string; phone: string };
        return { id: d.id, name: data.name, phone: data.phone };
      });
    }

    if (segment.type === 'RULE_BASED') {
      const rules = segment.rules;
      if (!rules) return [];
      // Firestore can't AND multiple range/inequality fields, so we apply
      // the most-selective constraint as a query and filter the rest in
      // memory.
      let q: FirebaseFirestore.Query = customers().where('smsOptIn', '==', true);
      const cutoff =
        rules.lastOrderWithinDays !== null && rules.lastOrderWithinDays !== undefined
          ? new Date(Date.now() - rules.lastOrderWithinDays * 24 * 60 * 60 * 1000)
          : null;
      const snap = await q.get();
      return snap.docs
        .filter((d) => {
          const data = d.data() as {
            totalOrders: number;
            totalSpentCents: number;
            lastOrderAt: Timestamp | null;
            name: string;
            phone: string;
          };
          if (rules.minOrders !== null && rules.minOrders !== undefined) {
            if (data.totalOrders < rules.minOrders) return false;
          }
          if (rules.minSpent !== null && rules.minSpent !== undefined) {
            if (data.totalSpentCents < rules.minSpent) return false;
          }
          if (cutoff) {
            if (!data.lastOrderAt || data.lastOrderAt.toMillis() < cutoff.getTime()) {
              return false;
            }
          }
          return true;
        })
        .map((d) => {
          const data = d.data() as { name: string; phone: string };
          return { id: d.id, name: data.name, phone: data.phone };
        });
    }

    if (segment.type === 'MANUAL') {
      const memberSnap = await members().where('segmentId', '==', segmentId).get();
      const customerIds = memberSnap.docs.map((d) => (d.data() as MemberDoc).customerId);
      if (customerIds.length === 0) return [];
      const refs = customerIds.map((id) => customers().doc(id));
      const docs = await customers().firestore.getAll(...refs);
      return docs
        .filter((d) => d.exists)
        .map((d) => {
          const data = d.data() as { name: string; phone: string; smsOptIn: boolean };
          if (!data.smsOptIn) return null;
          return { id: d.id, name: data.name, phone: data.phone };
        })
        .filter((v): v is { id: string; name: string; phone: string } => v !== null);
    }

    if (segment.type === 'GROUP_BASED') {
      if (!segment.groupId) return [];
      const gid = segment.groupId;
      // Filter opted-in customers by group membership in memory (mirrors
      // RULE_BASED) to avoid an (smsOptIn, groupIds array-contains) composite
      // index.
      const snap = await customers().where('smsOptIn', '==', true).get();
      return snap.docs
        .filter((d) => {
          const ids = (d.data() as { groupIds?: string[] }).groupIds;
          return Array.isArray(ids) && ids.includes(gid);
        })
        .map((d) => {
          const data = d.data() as { name: string; phone: string };
          return { id: d.id, name: data.name, phone: data.phone };
        });
    }

    return [];
  },

  async previewMembers(segmentId: string) {
    const list = await this.resolveMembers(segmentId);
    await segments().doc(segmentId).update({
      customerCount: list.length,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return { count: list.length, customers: list.slice(0, 100) };
  },

  async addMembers(segmentId: string, customerIds: string[]) {
    const segDoc = await segments().doc(segmentId).get();
    if (!segDoc.exists) throw new AppError(404, 'Segment not found');
    const segment = segDoc.data() as SegmentDoc;
    if (segment.type !== 'MANUAL') {
      throw new AppError(400, 'Can only add members to manual segments');
    }

    let added = 0;
    for (let i = 0; i < customerIds.length; i += 400) {
      const slice = customerIds.slice(i, i + 400);
      const batch = members().firestore.batch();
      for (const customerId of slice) {
        const ref = members().doc(memberId(segmentId, customerId));
        batch.set(
          ref,
          {
            segmentId,
            customerId,
            createdAt: FieldValue.serverTimestamp(),
          },
          { merge: true }
        );
        added++;
      }
      await batch.commit();
    }

    const count = await countMembers(segmentId);
    await segments().doc(segmentId).update({
      customerCount: count,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return { added, totalMembers: count };
  },

  async removeMember(segmentId: string, customerId: string) {
    const segDoc = await segments().doc(segmentId).get();
    if (!segDoc.exists) throw new AppError(404, 'Segment not found');
    const segment = segDoc.data() as SegmentDoc;
    if (segment.type !== 'MANUAL') {
      throw new AppError(400, 'Can only remove members from manual segments');
    }
    await members().doc(memberId(segmentId, customerId)).delete();
    const count = await countMembers(segmentId);
    await segments().doc(segmentId).update({
      customerCount: count,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return { totalMembers: count };
  },

  // ── Group-backed segments ──────────────────────────────────────────────────
  // A customer "group" (a manually-assigned label set at create/import time) is
  // surfaced to the SMS composer as a mirrored GROUP_BASED segment, so the
  // audience picker — which only reads customer_segments — shows groups with no
  // extra wiring. The customer-group.service owns the group docs and calls these.
  async ensureGroupSegment(groupId: string, groupName: string): Promise<string> {
    // Single-field equality on groupId — no composite index. Old (non-group)
    // segments lack the field and never match.
    const snap = await segments().where('groupId', '==', groupId).limit(1).get();
    const now = FieldValue.serverTimestamp();
    if (!snap.empty) {
      await snap.docs[0].ref.update({
        name: groupName,
        nameLower: groupName.toLowerCase(),
        groupName,
        isActive: true,
        updatedAt: now,
      });
      return snap.docs[0].id;
    }
    const ref = segments().doc();
    await ref.set({
      name: groupName,
      nameLower: groupName.toLowerCase(),
      type: 'GROUP_BASED',
      description: null,
      tierId: null,
      tierName: null,
      tierColor: null,
      groupId,
      groupName,
      rules: null,
      customerCount: 0,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });
    const count = (await this.resolveMembers(ref.id)).length;
    await ref.update({ customerCount: count, updatedAt: FieldValue.serverTimestamp() });
    return ref.id;
  },

  async syncGroupSegmentName(groupId: string, groupName: string) {
    const snap = await segments().where('groupId', '==', groupId).limit(1).get();
    if (snap.empty) return;
    await snap.docs[0].ref.update({
      name: groupName,
      nameLower: groupName.toLowerCase(),
      groupName,
      updatedAt: FieldValue.serverTimestamp(),
    });
  },

  async deactivateGroupSegment(groupId: string) {
    const snap = await segments().where('groupId', '==', groupId).limit(1).get();
    if (snap.empty) return;
    await snap.docs[0].ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
  },
};

void fromCents;
