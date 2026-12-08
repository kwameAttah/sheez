import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';
import { cleanBranchIds } from '../lib/branch-menu.js';

export interface CreateCategoryInput {
  name: string;
  description?: string;
  color?: string;
  sortOrder?: number;
  group?: string;
  isBuckets?: boolean;
  // Branches whose till sells this category. null/empty = every branch.
  branchIds?: string[] | null;
}

export interface UpdateCategoryInput {
  name?: string;
  description?: string;
  color?: string;
  sortOrder?: number;
  isActive?: boolean;
  group?: string;
  isBuckets?: boolean;
  branchIds?: string[] | null;
}

interface CategoryDoc {
  name: string;
  description: string | null;
  color: string | null;
  sortOrder: number;
  isActive: boolean;
  // Optional "main category" the tenant groups subcategories under (free-form,
  // e.g. "Food" / "Drinks"). null = ungrouped.
  group: string | null;
  // Marks a "buckets" menu section (e.g. Smoovie soups/stews sold by the bucket).
  // Buckets categories are dropped from menus unless the caller opts in via
  // buildCategorizedMenu's includeBuckets. Absent ⇒ false.
  isBuckets: boolean;
  // Branches whose till sells this category (lib/branch-menu.ts). Absent, null
  // or empty ⇒ every branch.
  branchIds?: string[] | null;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function categories() {
  return getTenantRoot().collection('categories');
}

function products() {
  return getTenantRoot().collection('products');
}

function toDto(id: string, data: CategoryDoc, productCount: number) {
  return {
    id,
    name: data.name,
    description: data.description,
    color: data.color,
    sortOrder: data.sortOrder,
    isActive: data.isActive,
    group: data.group ?? null,
    isBuckets: data.isBuckets ?? false,
    branchIds: cleanBranchIds(data.branchIds),
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    productCount,
  };
}

async function countProductsForCategory(categoryId: string): Promise<number> {
  const snap = await products().where('categoryId', '==', categoryId).count().get();
  return snap.data().count;
}

async function findByName(name: string) {
  const snap = await categories().where('name', '==', name).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

export const categoryService = {
  async list(includeInactive = false) {
    let query = categories().orderBy('sortOrder', 'asc');
    if (!includeInactive) {
      query = query.where('isActive', '==', true);
    }
    const snap = await query.get();

    const results = await Promise.all(
      snap.docs.map(async (doc) => {
        const count = await countProductsForCategory(doc.id);
        return toDto(doc.id, doc.data() as CategoryDoc, count);
      })
    );

    results.sort((a, b) => {
      if (a.sortOrder !== b.sortOrder) return a.sortOrder - b.sortOrder;
      return a.name.localeCompare(b.name);
    });

    return results;
  },

  async getById(id: string) {
    const doc = await categories().doc(id).get();
    if (!doc.exists) {
      throw new AppError(404, 'Category not found');
    }
    const productCount = await countProductsForCategory(id);
    return toDto(doc.id, doc.data() as CategoryDoc, productCount);
  },

  async create(input: CreateCategoryInput) {
    if (await findByName(input.name)) {
      throw new AppError(409, 'Category with this name already exists');
    }

    const now = FieldValue.serverTimestamp();
    const ref = categories().doc();
    const data = {
      name: input.name,
      description: input.description ?? null,
      color: input.color ?? null,
      sortOrder: input.sortOrder ?? 0,
      isActive: true,
      group: input.group?.trim() || null,
      isBuckets: input.isBuckets ?? false,
      branchIds: cleanBranchIds(input.branchIds),
      createdAt: now,
      updatedAt: now,
    };
    await ref.set(data);

    const created = await ref.get();
    return toDto(ref.id, created.data() as CategoryDoc, 0);
  },

  async update(id: string, input: UpdateCategoryInput) {
    const ref = categories().doc(id);
    const existing = await ref.get();
    if (!existing.exists) {
      throw new AppError(404, 'Category not found');
    }

    if (input.name && input.name !== (existing.data() as CategoryDoc).name) {
      if (await findByName(input.name)) {
        throw new AppError(409, 'Category with this name already exists');
      }
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) patch.name = input.name;
    if (input.description !== undefined) patch.description = input.description;
    if (input.color !== undefined) patch.color = input.color;
    if (input.sortOrder !== undefined) patch.sortOrder = input.sortOrder;
    if (input.isActive !== undefined) patch.isActive = input.isActive;
    if (input.group !== undefined) patch.group = input.group?.trim() || null;
    if (input.isBuckets !== undefined) patch.isBuckets = input.isBuckets;
    if (input.branchIds !== undefined) patch.branchIds = cleanBranchIds(input.branchIds);

    await ref.update(patch);
    const updated = await ref.get();
    const productCount = await countProductsForCategory(id);
    return toDto(ref.id, updated.data() as CategoryDoc, productCount);
  },

  async delete(id: string) {
    const ref = categories().doc(id);
    const doc = await ref.get();
    if (!doc.exists) {
      throw new AppError(404, 'Category not found');
    }

    const productCount = await countProductsForCategory(id);
    if (productCount > 0) {
      // Soft-delete if any product still references this category.
      await ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
      return { message: 'Category deactivated (has products)' };
    }

    await ref.delete();
    return { message: 'Category deleted successfully' };
  },
};
