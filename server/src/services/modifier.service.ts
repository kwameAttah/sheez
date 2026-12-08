import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

interface ModifierEmbed {
  id: string;
  name: string;
  priceAdjustmentCents: number;
  isDefault: boolean;
  sortOrder: number;
  isActive: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface GroupDoc {
  name: string;
  description: string | null;
  required: boolean;
  multiSelect: boolean;
  minSelections: number;
  maxSelections: number;
  sortOrder: number;
  isActive: boolean;
  modifiers: ModifierEmbed[];
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

interface ProductLinkDoc {
  productId: string;
  groupId: string;
  sortOrder: number;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function groups() {
  return getTenantRoot().collection('modifier_groups');
}

function productLinks() {
  return getTenantRoot().collection('product_modifier_links');
}

function products() {
  return getTenantRoot().collection('products');
}

function linkId(productId: string, groupId: string) {
  return `${productId}__${groupId}`;
}

function modifierToDto(m: ModifierEmbed) {
  return {
    id: m.id,
    name: m.name,
    priceAdjustment: fromCents(m.priceAdjustmentCents),
    isDefault: m.isDefault,
    sortOrder: m.sortOrder,
    isActive: m.isActive,
    createdAt: m.createdAt.toDate(),
    updatedAt: m.updatedAt.toDate(),
  };
}

function groupToDto(
  id: string,
  data: GroupDoc,
  options: { onlyActiveModifiers?: boolean; productSummaries?: Array<{ id: string; productId: string; sortOrder: number; product: { id: string; name: string; sku?: string | null } | null }> } = {}
) {
  const mods = options.onlyActiveModifiers
    ? data.modifiers.filter((m) => m.isActive)
    : data.modifiers;
  return {
    id,
    name: data.name,
    description: data.description,
    required: data.required,
    multiSelect: data.multiSelect,
    minSelections: data.minSelections,
    maxSelections: data.maxSelections,
    sortOrder: data.sortOrder,
    isActive: data.isActive,
    modifiers: mods
      .slice()
      .sort((a, b) => a.sortOrder - b.sortOrder)
      .map(modifierToDto),
    products: options.productSummaries ?? [],
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
  };
}

async function listProductsForGroup(groupId: string, includeSku = false) {
  const linkSnap = await productLinks()
    .where('groupId', '==', groupId)
    .orderBy('sortOrder', 'asc')
    .get();
  const summaries = await Promise.all(
    linkSnap.docs.map(async (link) => {
      const data = link.data() as ProductLinkDoc;
      const productDoc = await products().doc(data.productId).get();
      const productData = productDoc.exists
        ? (productDoc.data() as { name: string; sku: string | null })
        : null;
      return {
        id: link.id,
        productId: data.productId,
        sortOrder: data.sortOrder,
        product: productData
          ? {
              id: data.productId,
              name: productData.name,
              ...(includeSku ? { sku: productData.sku } : {}),
            }
          : null,
      };
    })
  );
  return summaries;
}

function nowTs() {
  return FieldValue.serverTimestamp();
}

function newModifierId() {
  // Use a Firestore-style auto ID for stable, deterministic identifiers
  // without pulling in another dependency.
  return groups().doc().id;
}

export const modifierService = {
  // -------- Modifier groups --------
  async listGroups() {
    const snap = await groups()
      .where('isActive', '==', true)
      .orderBy('sortOrder', 'asc')
      .get();
    return Promise.all(
      snap.docs.map(async (d) => {
        const summaries = await listProductsForGroup(d.id);
        return groupToDto(d.id, d.data() as GroupDoc, {
          onlyActiveModifiers: true,
          productSummaries: summaries,
        });
      })
    );
  },

  async getGroup(id: string) {
    const doc = await groups().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Modifier group not found');
    const summaries = await listProductsForGroup(id, true);
    return groupToDto(doc.id, doc.data() as GroupDoc, { productSummaries: summaries });
  },

  async createGroup(data: {
    name: string;
    description?: string;
    required?: boolean;
    multiSelect?: boolean;
    minSelections?: number;
    maxSelections?: number;
    sortOrder?: number;
    modifiers?: Array<{
      name: string;
      priceAdjustment?: number;
      isDefault?: boolean;
      sortOrder?: number;
    }>;
  }) {
    const now = nowTs();
    const ref = groups().doc();
    // The options are embedded in an ARRAY, and Firestore refuses a
    // serverTimestamp() sentinel inside one ("cannot be used inside of an
    // array"), which made creating a group together with its options fail
    // outright. A concrete Timestamp, as addModifier/updateModifier use.
    const embeddedAt = Timestamp.now();
    const initialModifiers: ModifierEmbed[] = (data.modifiers ?? []).map((m, i) => ({
      id: newModifierId(),
      name: m.name,
      priceAdjustmentCents: toCents(m.priceAdjustment ?? 0),
      isDefault: m.isDefault ?? false,
      sortOrder: m.sortOrder ?? i,
      isActive: true,
      createdAt: embeddedAt,
      updatedAt: embeddedAt,
    }));

    const groupDoc: Omit<GroupDoc, 'createdAt' | 'updatedAt'> & {
      createdAt: FirebaseFirestore.FieldValue;
      updatedAt: FirebaseFirestore.FieldValue;
    } = {
      name: data.name,
      description: data.description ?? null,
      required: data.required ?? false,
      multiSelect: data.multiSelect ?? true,
      minSelections: data.minSelections ?? 0,
      maxSelections: data.maxSelections ?? 0,
      sortOrder: data.sortOrder ?? 0,
      isActive: true,
      modifiers: initialModifiers,
      createdAt: now,
      updatedAt: now,
    };
    await ref.set(groupDoc);
    const after = await ref.get();
    return groupToDto(ref.id, after.data() as GroupDoc);
  },

  async updateGroup(
    id: string,
    data: {
      name?: string;
      description?: string;
      required?: boolean;
      multiSelect?: boolean;
      minSelections?: number;
      maxSelections?: number;
      sortOrder?: number;
      isActive?: boolean;
    }
  ) {
    const ref = groups().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Modifier group not found');

    const patch: Record<string, unknown> = { updatedAt: nowTs() };
    for (const [key, value] of Object.entries(data)) {
      if (value === undefined) continue;
      patch[key] = value;
    }
    await ref.update(patch);
    const after = await ref.get();
    const summaries = await listProductsForGroup(id);
    return groupToDto(ref.id, after.data() as GroupDoc, { productSummaries: summaries });
  },

  async deleteGroup(id: string) {
    const ref = groups().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Modifier group not found');
    await ref.update({ isActive: false, updatedAt: nowTs() });
    const after = await ref.get();
    return groupToDto(ref.id, after.data() as GroupDoc);
  },

  // -------- Individual modifiers (embedded array on the group doc) --------
  async addModifier(
    groupId: string,
    data: {
      name: string;
      priceAdjustment?: number;
      isDefault?: boolean;
      sortOrder?: number;
    }
  ) {
    const ref = groups().doc(groupId);
    const result = await ref.firestore.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      if (!snap.exists) throw new AppError(404, 'Modifier group not found');
      const cur = snap.data() as GroupDoc;
      const ts = Timestamp.now();
      const newModifier: ModifierEmbed = {
        id: newModifierId(),
        name: data.name,
        priceAdjustmentCents: toCents(data.priceAdjustment ?? 0),
        isDefault: data.isDefault ?? false,
        sortOrder: data.sortOrder ?? cur.modifiers.length,
        isActive: true,
        createdAt: ts,
        updatedAt: ts,
      };
      const updated = [...cur.modifiers, newModifier];
      tx.update(ref, { modifiers: updated, updatedAt: nowTs() });
      return newModifier;
    });
    return modifierToDto(result);
  },

  async updateModifier(
    id: string,
    data: {
      name?: string;
      priceAdjustment?: number;
      isDefault?: boolean;
      sortOrder?: number;
      isActive?: boolean;
    }
  ) {
    // Find the parent group by scanning — modifier IDs aren't indexed across
    // groups in Firestore. Acceptable since modifier groups are bounded
    // (typically <50 per tenant).
    const allGroups = await groups().get();
    let parentRef: FirebaseFirestore.DocumentReference | null = null;
    let parentData: GroupDoc | null = null;
    for (const d of allGroups.docs) {
      const data = d.data() as GroupDoc;
      if (data.modifiers.some((m) => m.id === id)) {
        parentRef = d.ref;
        parentData = data;
        break;
      }
    }
    if (!parentRef || !parentData) throw new AppError(404, 'Modifier not found');

    const updatedModifiers = parentData.modifiers.map((m) => {
      if (m.id !== id) return m;
      const ts = Timestamp.now();
      return {
        ...m,
        name: data.name ?? m.name,
        priceAdjustmentCents:
          data.priceAdjustment !== undefined ? toCents(data.priceAdjustment) : m.priceAdjustmentCents,
        isDefault: data.isDefault ?? m.isDefault,
        sortOrder: data.sortOrder ?? m.sortOrder,
        isActive: data.isActive ?? m.isActive,
        updatedAt: ts,
      };
    });
    await parentRef.update({ modifiers: updatedModifiers, updatedAt: nowTs() });
    const result = updatedModifiers.find((m) => m.id === id)!;
    return modifierToDto(result);
  },

  async deleteModifier(id: string) {
    const allGroups = await groups().get();
    for (const d of allGroups.docs) {
      const data = d.data() as GroupDoc;
      if (data.modifiers.some((m) => m.id === id)) {
        const remaining = data.modifiers.filter((m) => m.id !== id);
        await d.ref.update({ modifiers: remaining, updatedAt: nowTs() });
        return { message: 'Modifier deleted' };
      }
    }
    throw new AppError(404, 'Modifier not found');
  },

  // -------- Product assignments --------
  async assignProducts(groupId: string, productIds: string[]) {
    const groupDoc = await groups().doc(groupId).get();
    if (!groupDoc.exists) throw new AppError(404, 'Modifier group not found');

    const results: Array<{ id: string; productId: string; modifierGroupId: string; sortOrder: number }> = [];
    for (let i = 0; i < productIds.length; i += 400) {
      const slice = productIds.slice(i, i + 400);
      const batch = productLinks().firestore.batch();
      slice.forEach((productId, idx) => {
        const id = linkId(productId, groupId);
        const ref = productLinks().doc(id);
        const sortOrder = i + idx;
        batch.set(
          ref,
          {
            productId,
            groupId,
            sortOrder,
            createdAt: nowTs(),
            updatedAt: nowTs(),
          },
          { merge: true }
        );
        results.push({ id, productId, modifierGroupId: groupId, sortOrder });
      });
      await batch.commit();
    }
    return results;
  },

  async unassignProduct(groupId: string, productId: string) {
    const ref = productLinks().doc(linkId(productId, groupId));
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Assignment not found');
    await ref.delete();
    return { id: ref.id, productId, modifierGroupId: groupId };
  },

  // -------- Product modifiers query (for POS / public storefront) --------
  async getProductModifiers(productId: string) {
    const linkSnap = await productLinks()
      .where('productId', '==', productId)
      .orderBy('sortOrder', 'asc')
      .get();
    const groupIds = linkSnap.docs.map((d) => (d.data() as ProductLinkDoc).groupId);

    const groupSnaps = await Promise.all(groupIds.map((gid) => groups().doc(gid).get()));
    return linkSnap.docs.map((linkDoc, i) => {
      const linkData = linkDoc.data() as ProductLinkDoc;
      const gSnap = groupSnaps[i];
      return {
        id: linkDoc.id,
        productId,
        modifierGroupId: linkData.groupId,
        sortOrder: linkData.sortOrder,
        modifierGroup: gSnap.exists
          ? groupToDto(gSnap.id, gSnap.data() as GroupDoc, { onlyActiveModifiers: true })
          : null,
      };
    });
  },

  async getProductsModifiersBatch(productIds: string[]) {
    if (productIds.length === 0) return {};

    // Firestore caps "in" filters at 30 values, so chunk.
    const allLinks: FirebaseFirestore.QueryDocumentSnapshot[] = [];
    for (let i = 0; i < productIds.length; i += 30) {
      const slice = productIds.slice(i, i + 30);
      const snap = await productLinks()
        .where('productId', 'in', slice)
        .orderBy('sortOrder', 'asc')
        .get();
      allLinks.push(...snap.docs);
    }

    const groupIds = Array.from(
      new Set(allLinks.map((d) => (d.data() as ProductLinkDoc).groupId))
    );
    const groupSnaps = await Promise.all(groupIds.map((gid) => groups().doc(gid).get()));
    const groupById = new Map<string, FirebaseFirestore.DocumentSnapshot>();
    groupSnaps.forEach((s, i) => groupById.set(groupIds[i], s));

    const map: Record<string, ReturnType<typeof groupToDto>[]> = {};
    for (const link of allLinks) {
      const data = link.data() as ProductLinkDoc;
      const gSnap = groupById.get(data.groupId);
      if (!gSnap?.exists) continue;
      const groupData = gSnap.data() as GroupDoc;
      if (!groupData.isActive) continue;
      if (!map[data.productId]) map[data.productId] = [];
      map[data.productId].push(
        groupToDto(gSnap.id, groupData, { onlyActiveModifiers: true })
      );
    }
    return map;
  },
};
