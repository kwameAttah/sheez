import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';
import { smsSegmentService } from './sms-segment.service.js';

/**
 * Customer groups — manually-assigned labels (e.g. "VIP", "Wholesale",
 * "World Cup promo") set when creating/importing a customer. Distinct from
 * tiers (which are spend-driven, auto-assigned). Each group is mirrored as a
 * GROUP_BASED customer_segment so it's selectable as an SMS audience without
 * any change to the campaign composer (which reads customer_segments).
 *
 * Membership is stored inline on the customer doc as `groupIds: string[]`, so
 * deleting a group needs no per-customer cleanup — stale ids simply stop
 * matching the (now inactive) mirrored segment.
 */

export interface CreateGroupInput {
  name: string;
  color?: string;
  description?: string;
}

export interface UpdateGroupInput {
  name?: string;
  color?: string;
  description?: string;
  isActive?: boolean;
}

interface GroupDoc {
  name: string;
  nameLower: string;
  color: string;
  description: string | null;
  isActive: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function groups() {
  return getTenantRoot().collection('customer_groups');
}
function customers() {
  return getTenantRoot().collection('customers');
}

async function countGroupCustomers(groupId: string) {
  const snap = await customers().where('groupIds', 'array-contains', groupId).count().get();
  return snap.data().count;
}

async function findByName(name: string) {
  const snap = await groups().where('nameLower', '==', name.toLowerCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

function toDto(id: string, data: GroupDoc, customerCount: number) {
  return {
    id,
    name: data.name,
    color: data.color,
    description: data.description,
    isActive: data.isActive,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    _count: { customers: customerCount },
  };
}

export const customerGroupService = {
  async list() {
    // Active groups, ordered by name in memory (no composite index needed).
    const snap = await groups().where('isActive', '==', true).get();
    const docs = snap.docs.sort((a, b) =>
      ((a.data() as GroupDoc).nameLower ?? '').localeCompare((b.data() as GroupDoc).nameLower ?? ''),
    );
    const counts = await Promise.all(docs.map((d) => countGroupCustomers(d.id)));
    return docs.map((d, i) => toDto(d.id, d.data() as GroupDoc, counts[i]));
  },

  async getById(id: string) {
    const doc = await groups().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Customer group not found');
    const count = await countGroupCustomers(id);
    return toDto(doc.id, doc.data() as GroupDoc, count);
  },

  async create(input: CreateGroupInput) {
    if (await findByName(input.name)) {
      throw new AppError(409, 'A group with this name already exists');
    }
    const ref = groups().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      name: input.name,
      nameLower: input.name.toLowerCase(),
      color: input.color ?? '#677a54',
      description: input.description ?? null,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });
    // Mirror as a GROUP_BASED segment so the group is selectable as an audience.
    await smsSegmentService.ensureGroupSegment(ref.id, input.name);
    const after = await ref.get();
    return toDto(ref.id, after.data() as GroupDoc, 0);
  },

  async update(id: string, input: UpdateGroupInput) {
    const ref = groups().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Customer group not found');
    const cur = existing.data() as GroupDoc;

    if (input.name && input.name !== cur.name) {
      if (await findByName(input.name)) {
        throw new AppError(409, 'A group with this name already exists');
      }
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.color !== undefined) patch.color = input.color;
    if (input.description !== undefined) patch.description = input.description ?? null;
    if (input.isActive !== undefined) patch.isActive = input.isActive;

    await ref.update(patch);

    // Keep the mirrored segment in sync.
    if (input.isActive === false) {
      await smsSegmentService.deactivateGroupSegment(id);
    } else {
      await smsSegmentService.ensureGroupSegment(id, input.name ?? cur.name);
    }
    const after = await ref.get();
    const count = await countGroupCustomers(id);
    return toDto(ref.id, after.data() as GroupDoc, count);
  },

  /**
   * Bulk-add existing customers to a group. Membership is inline `groupIds` on
   * each customer, so this is an arrayUnion per customer — idempotent (adding a
   * customer already in the group is a no-op) and needs no counter upkeep (the
   * group's customerCount is computed on read). `update` (not `set`) so a stale
   * or since-deleted id is skipped rather than creating a phantom customer doc;
   * batched to bound concurrency. Returns how many customers were written and
   * the group's resulting member count.
   */
  async addMembers(id: string, customerIds: string[]) {
    const ref = groups().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Customer group not found');
    if (!(doc.data() as GroupDoc).isActive) {
      throw new AppError(400, 'Cannot add members to a deleted group');
    }

    const uniqueIds = [...new Set(customerIds)];
    let added = 0;
    const CHUNK = 100;
    for (let i = 0; i < uniqueIds.length; i += CHUNK) {
      const results = await Promise.allSettled(
        uniqueIds.slice(i, i + CHUNK).map((customerId) =>
          customers()
            .doc(customerId)
            .update({ groupIds: FieldValue.arrayUnion(id), updatedAt: FieldValue.serverTimestamp() }),
        ),
      );
      added += results.filter((r) => r.status === 'fulfilled').length;
    }

    const customerCount = await countGroupCustomers(id);
    return { added, customerCount };
  },

  /**
   * Take customers OUT of a group without touching the customers themselves —
   * the mirror image of [addMembers], and the reason a group row offers both
   * "Remove from group" and "Delete customer": this one only drops the label.
   * `arrayRemove` so it is idempotent (removing a non-member is a no-op) and
   * `update` so a since-deleted id is skipped rather than resurrected. The
   * mirrored SMS segment resolves its recipients from `groupIds` at send time,
   * so the audience shrinks with no segment write.
   */
  async removeMembers(id: string, customerIds: string[]) {
    const ref = groups().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Customer group not found');

    const uniqueIds = [...new Set(customerIds)];
    let removed = 0;
    const CHUNK = 100;
    for (let i = 0; i < uniqueIds.length; i += CHUNK) {
      const results = await Promise.allSettled(
        uniqueIds.slice(i, i + CHUNK).map((customerId) =>
          customers()
            .doc(customerId)
            .update({ groupIds: FieldValue.arrayRemove(id), updatedAt: FieldValue.serverTimestamp() }),
        ),
      );
      removed += results.filter((r) => r.status === 'fulfilled').length;
    }

    const customerCount = await countGroupCustomers(id);
    return { removed, customerCount };
  },

  async delete(id: string) {
    const ref = groups().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Customer group not found');
    // Soft-delete the group and its mirrored segment. No per-customer cleanup
    // needed: stale groupIds stop matching the (now inactive) segment.
    await ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
    await smsSegmentService.deactivateGroupSegment(id);
    return { message: 'Group deleted successfully' };
  },
};
