import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { IngredientUnit } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

export interface RecipeIngredientInput {
  ingredientId?: string;
  subRecipeId?: string;
  quantity: number;
  unit: IngredientUnit;
}

export interface CreateRecipeInput {
  /** Optional — derived from the linked product's name when omitted. */
  name?: string;
  description?: string;
  productId?: string;
  /**
   * Portions produced by one run of this recipe. Defaults to 1, i.e. the
   * ingredient lines describe what ONE sold product consumes. Values > 1 mean
   * the lines describe a whole batch and every consumer divides by `yield`.
   */
  yield?: number;
  yieldUnit?: string;
  isSemiFinished?: boolean;
  ingredients: RecipeIngredientInput[];
}

export interface UpdateRecipeInput {
  name?: string;
  description?: string;
  productId?: string;
  yield?: number;
  yieldUnit?: string;
  isSemiFinished?: boolean;
  isActive?: boolean;
  ingredients?: RecipeIngredientInput[];
}

export interface RecipeListParams {
  search?: string;
  isSemiFinished?: boolean;
  isActive?: boolean;
  page?: number;
  limit?: number;
}

interface IngredientEmbed {
  id: string;
  ingredientId: string | null;
  ingredientName: string | null;
  ingredientUnit: IngredientUnit | null;
  subRecipeId: string | null;
  subRecipeName: string | null;
  quantity: number;
  unit: IngredientUnit;
  unitCostCents: number;
  totalCostCents: number;
}

interface RecipeDoc {
  name: string;
  nameLower: string;
  description: string | null;
  productId: string | null;
  productName: string | null;
  productSku: string | null;
  productSellingPriceCents: number | null;
  yield: number;
  yieldUnit: string;
  isSemiFinished: boolean;
  isActive: boolean;
  ingredients: IngredientEmbed[];
  ingredientCostCents: number;
  costPerPortionCents: number;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function recipes() {
  return getTenantRoot().collection('recipes');
}
function ingredients() {
  return getTenantRoot().collection('ingredients');
}
function products() {
  return getTenantRoot().collection('products');
}
function preparations() {
  return getTenantRoot().collection('preparations');
}
function recipeIngredientsLinks() {
  return getTenantRoot().collection('recipe_ingredients');
}

function newId() {
  return recipes().doc().id;
}

async function loadProductSnapshot(productId: string | null | undefined) {
  if (!productId) return { name: null, sku: null, sellingPriceCents: null };
  const doc = await products().doc(productId).get();
  if (!doc.exists) return { name: null, sku: null, sellingPriceCents: null };
  const data = doc.data() as { name: string; sku: string | null; sellingPriceCents: number };
  return { name: data.name, sku: data.sku ?? null, sellingPriceCents: data.sellingPriceCents };
}

async function buildIngredientEmbeds(
  inputs: RecipeIngredientInput[]
): Promise<{ embeds: IngredientEmbed[]; totalCostCents: number }> {
  let totalCostCents = 0;
  const embeds: IngredientEmbed[] = [];
  for (const item of inputs) {
    let ingredientName: string | null = null;
    let ingredientUnit: IngredientUnit | null = null;
    let subRecipeName: string | null = null;
    let unitCostCents = 0;
    if (item.ingredientId) {
      const doc = await ingredients().doc(item.ingredientId).get();
      if (doc.exists) {
        const data = doc.data() as { name: string; unit: IngredientUnit; costPerUnitCents: number };
        ingredientName = data.name;
        ingredientUnit = data.unit;
        unitCostCents = data.costPerUnitCents;
      }
    } else if (item.subRecipeId) {
      const doc = await recipes().doc(item.subRecipeId).get();
      if (doc.exists) {
        const data = doc.data() as RecipeDoc;
        subRecipeName = data.name;
        unitCostCents = data.costPerPortionCents;
      }
    }
    const itemTotalCents = unitCostCents * item.quantity;
    totalCostCents += itemTotalCents;
    embeds.push({
      id: newId(),
      ingredientId: item.ingredientId ?? null,
      ingredientName,
      ingredientUnit,
      subRecipeId: item.subRecipeId ?? null,
      subRecipeName,
      quantity: item.quantity,
      unit: item.unit,
      unitCostCents,
      totalCostCents: itemTotalCents,
    });
  }
  return { embeds, totalCostCents };
}

function ingredientToDto(item: IngredientEmbed) {
  return {
    id: item.id,
    ingredientId: item.ingredientId,
    ingredient: item.ingredientId
      ? { id: item.ingredientId, name: item.ingredientName, unit: item.ingredientUnit }
      : null,
    subRecipeId: item.subRecipeId,
    subRecipe: item.subRecipeId
      ? { id: item.subRecipeId, name: item.subRecipeName }
      : null,
    quantity: item.quantity,
    unit: item.unit,
    unitCost: fromCents(item.unitCostCents),
    totalCost: fromCents(item.totalCostCents),
  };
}

function toDto(id: string, data: RecipeDoc, preparationsCount: number = 0) {
  return {
    id,
    name: data.name,
    description: data.description,
    productId: data.productId,
    product: data.productId
      ? {
          id: data.productId,
          name: data.productName,
          sku: data.productSku,
          sellingPrice:
            data.productSellingPriceCents !== null
              ? fromCents(data.productSellingPriceCents)
              : null,
        }
      : null,
    yield: data.yield,
    yieldUnit: data.yieldUnit,
    isSemiFinished: data.isSemiFinished,
    isActive: data.isActive,
    ingredients: data.ingredients.map(ingredientToDto),
    ingredientCost: fromCents(data.ingredientCostCents),
    costPerPortion: fromCents(data.costPerPortionCents),
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    _count: { preparations: preparationsCount },
  };
}

async function findByName(name: string) {
  const snap = await recipes().where('nameLower', '==', name.toLowerCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

async function findByProduct(productId: string) {
  const snap = await recipes().where('productId', '==', productId).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

async function syncRecipeIngredientLinks(recipeId: string, embeds: IngredientEmbed[]) {
  // Mirror ingredient links so other services (ingredient.getById)
  // can do `where('ingredientId', '==', X)` lookups.
  const existing = await recipeIngredientsLinks().where('recipeId', '==', recipeId).get();
  const batch = recipeIngredientsLinks().firestore.batch();
  existing.docs.forEach((d) => batch.delete(d.ref));
  for (const e of embeds) {
    if (!e.ingredientId) continue;
    const ref = recipeIngredientsLinks().doc(`${recipeId}__${e.id}`);
    batch.set(ref, {
      recipeId,
      embedId: e.id,
      ingredientId: e.ingredientId,
      quantity: e.quantity,
      unit: e.unit,
      createdAt: FieldValue.serverTimestamp(),
    });
  }
  await batch.commit();
}

async function countActivePreparations(recipeId: string) {
  const snap = await preparations()
    .where('recipeId', '==', recipeId)
    .count()
    .get();
  return snap.data().count;
}

export const recipeService = {
  async list(params: RecipeListParams = {}) {
    const { search, isSemiFinished, isActive, page = 1, limit = 50 } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = recipes();
    q = q.where('isActive', '==', isActive ?? true);
    if (isSemiFinished !== undefined) q = q.where('isSemiFinished', '==', isSemiFinished);
    if (search) {
      const lower = search.toLowerCase();
      q = q.where('nameLower', '>=', lower).where('nameLower', '<=', lower + '');
    }

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('nameLower', 'asc').offset(skip).limit(limit).get();
    const counts = await Promise.all(docsSnap.docs.map((d) => countActivePreparations(d.id)));
    return {
      data: docsSnap.docs.map((d, i) => toDto(d.id, d.data() as RecipeDoc, counts[i])),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async getById(id: string) {
    const doc = await recipes().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Recipe not found');
    const count = await countActivePreparations(id);
    return toDto(doc.id, doc.data() as RecipeDoc, count);
  },

  async calculateCost(items: RecipeIngredientInput[]) {
    const { embeds, totalCostCents } = await buildIngredientEmbeds(items);
    return {
      totalCost: fromCents(totalCostCents),
      ingredientCosts: embeds.map((e) => ({
        name: e.ingredientName ?? e.subRecipeName ?? 'Unknown',
        quantity: e.quantity,
        unit: e.unit,
        unitCost: fromCents(e.unitCostCents),
        totalCost: fromCents(e.totalCostCents),
      })),
    };
  },

  async create(input: CreateRecipeInput) {
    if (input.productId && (await findByProduct(input.productId))) {
      throw new AppError(409, 'This product already has a recipe');
    }
    // A recipe is just [product → ingredients], so its name is derived from the
    // linked product unless a caller supplies one (sub-recipes have no product).
    // Uniqueness is only enforced on an explicit name — a derived one is already
    // unique because a product can have at most one recipe.
    const productSnap = await loadProductSnapshot(input.productId);
    const name = (input.name ?? productSnap.name ?? '').trim();
    if (!name) {
      throw new AppError(400, 'A recipe needs either a name or a linked product');
    }
    if (input.name && (await findByName(input.name))) {
      throw new AppError(409, 'Recipe with this name already exists');
    }

    const { embeds, totalCostCents } = await buildIngredientEmbeds(input.ingredients);
    const yieldVal = input.yield ?? 1;
    const costPerPortionCents = yieldVal > 0 ? Math.round(totalCostCents / yieldVal) : totalCostCents;

    const ref = recipes().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      name,
      nameLower: name.toLowerCase(),
      description: input.description ?? null,
      productId: input.productId ?? null,
      productName: productSnap.name,
      productSku: productSnap.sku,
      productSellingPriceCents: productSnap.sellingPriceCents,
      yield: yieldVal,
      yieldUnit: input.yieldUnit ?? 'portion',
      isSemiFinished: input.isSemiFinished ?? false,
      isActive: true,
      ingredients: embeds,
      ingredientCostCents: totalCostCents,
      costPerPortionCents,
      createdAt: now,
      updatedAt: now,
    });
    await syncRecipeIngredientLinks(ref.id, embeds);
    const after = await ref.get();
    return toDto(ref.id, after.data() as RecipeDoc, 0);
  },

  async update(id: string, input: UpdateRecipeInput) {
    const ref = recipes().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Recipe not found');
    const cur = existing.data() as RecipeDoc;

    if (input.name && input.name !== cur.name) {
      if (await findByName(input.name)) {
        throw new AppError(409, 'Recipe with this name already exists');
      }
    }
    if (input.productId && input.productId !== cur.productId) {
      if (await findByProduct(input.productId)) {
        throw new AppError(409, 'This product already has a recipe');
      }
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.description !== undefined) patch.description = input.description ?? null;
    if (input.productId !== undefined) {
      const productSnap = await loadProductSnapshot(input.productId);
      patch.productId = input.productId ?? null;
      patch.productName = productSnap.name;
      patch.productSku = productSnap.sku;
      patch.productSellingPriceCents = productSnap.sellingPriceCents;
      // Name follows the product when the caller doesn't manage it explicitly.
      if (input.name === undefined && productSnap.name) {
        patch.name = productSnap.name;
        patch.nameLower = productSnap.name.toLowerCase();
      }
    }
    if (input.yield !== undefined) patch.yield = input.yield;
    if (input.yieldUnit !== undefined) patch.yieldUnit = input.yieldUnit;
    if (input.isSemiFinished !== undefined) patch.isSemiFinished = input.isSemiFinished;
    if (input.isActive !== undefined) patch.isActive = input.isActive;
    if (input.ingredients !== undefined) {
      const { embeds, totalCostCents } = await buildIngredientEmbeds(input.ingredients);
      const yieldVal = (input.yield ?? cur.yield) as number;
      patch.ingredients = embeds;
      patch.ingredientCostCents = totalCostCents;
      patch.costPerPortionCents =
        yieldVal > 0 ? Math.round(totalCostCents / yieldVal) : totalCostCents;
      await syncRecipeIngredientLinks(id, embeds);
    }

    await ref.update(patch);
    const after = await ref.get();
    const count = await countActivePreparations(id);
    return toDto(ref.id, after.data() as RecipeDoc, count);
  },

  async delete(id: string) {
    const ref = recipes().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Recipe not found');
    await ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
    return { message: 'Recipe deactivated successfully' };
  },

  async duplicate(id: string) {
    const source = await recipes().doc(id).get();
    if (!source.exists) throw new AppError(404, 'Recipe not found');
    const sourceData = source.data() as RecipeDoc;

    let copyName = `${sourceData.name} (Copy)`;
    let suffix = 1;
    while (await findByName(copyName)) {
      suffix++;
      copyName = `${sourceData.name} (Copy ${suffix})`;
    }

    return this.create({
      name: copyName,
      description: sourceData.description ?? undefined,
      productId: undefined,
      yield: sourceData.yield,
      yieldUnit: sourceData.yieldUnit,
      isSemiFinished: sourceData.isSemiFinished,
      ingredients: sourceData.ingredients.map((e) => ({
        ingredientId: e.ingredientId ?? undefined,
        subRecipeId: e.subRecipeId ?? undefined,
        quantity: e.quantity,
        unit: e.unit,
      })),
    });
  },

  async recalculateCost(id: string) {
    const ref = recipes().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Recipe not found');
    const cur = doc.data() as RecipeDoc;

    const { embeds, totalCostCents } = await buildIngredientEmbeds(
      cur.ingredients.map((e) => ({
        ingredientId: e.ingredientId ?? undefined,
        subRecipeId: e.subRecipeId ?? undefined,
        quantity: e.quantity,
        unit: e.unit,
      }))
    );
    const costPerPortionCents =
      cur.yield > 0 ? Math.round(totalCostCents / cur.yield) : totalCostCents;
    await ref.update({
      ingredients: embeds,
      ingredientCostCents: totalCostCents,
      costPerPortionCents,
      updatedAt: FieldValue.serverTimestamp(),
    });
    await syncRecipeIngredientLinks(id, embeds);
    const after = await ref.get();
    return toDto(ref.id, after.data() as RecipeDoc, await countActivePreparations(id));
  },

  /**
   * Re-cost every recipe that uses this ingredient. Recipe lines snapshot the
   * ingredient's cost at write time, so when Inventory changes a cost (edit, or
   * a purchase that re-prices per stock unit) those snapshots — and the
   * food-cost report that reads them — would otherwise silently go stale.
   * Inventory is the source of truth for money; this pushes it into recipes.
   *
   * Best-effort by design: callers must never fail a stock/ingredient write
   * because a downstream re-cost failed.
   */
  async recalculateForIngredient(ingredientId: string) {
    const links = await recipeIngredientsLinks().where('ingredientId', '==', ingredientId).get();
    const recipeIds = Array.from(
      new Set(links.docs.map((d) => (d.data() as { recipeId: string }).recipeId))
    );
    for (const recipeId of recipeIds) {
      try {
        await this.recalculateCost(recipeId);
      } catch (err) {
        console.error(`[recipe] re-cost failed for recipe ${recipeId}:`, err);
      }
    }
    return recipeIds.length;
  },
};
