import { FieldValue } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { settingsService } from './settings.service.js';

/**
 * Sale-driven kitchen consumption. Dispatches on `ingredientDeductionMode`:
 *
 *  - PREPARATION: every sold portion is drawn FIFO (oldest batch first) from that
 *    product's ACTIVE preparation batches — the batch itself already deducted the
 *    raw ingredients (e.g. the bag of rice) when it was cooked. Chain: receive
 *    bags → cook a batch (bag deducted, 25 portions created) → sales drain the
 *    batch → "bags left" and "portions left" stay true.
 *  - FRACTIONAL: every sold portion deducts its recipe's ingredient quantities
 *    (scaled by recipe yield) straight from kitchen_ingredient_stock — the direct
 *    "sell a meal → its ingredients leave stock" model, no cook step.
 *
 * Invariants:
 *  - NEVER blocks or fails the money path: callers use `consumeSafe` (unawaited,
 *    all errors swallowed + logged) after their sale tx has committed — the same
 *    fire-and-forget pattern as tier re-evaluation in pos.service.
 *  - Idempotent per source: the consumption record has a deterministic doc id
 *    (`SALE__{saleId}` / `ORDER__{orderId}`) written in the SAME transaction as
 *    the batch decrements, so a retry or a second closure path is a no-op. Both
 *    online-order closure paths (POS settle, delivered-stock apply) share the
 *    ORDER key, so an order can never consume twice.
 *  - Shortfalls never throw: if batches run dry we deduct what exists and record
 *    the shortfall on the consumption doc for reporting.
 */

export type ConsumptionSource =
  | { type: 'SALE'; id: string; reference: string } // POS sale — id = saleId
  | { type: 'ORDER'; id: string; reference: string }; // online order — id = deliveryOrderId

export interface ConsumptionItem {
  productId: string;
  quantity: number;
}

interface PrepBatchDoc {
  productId: string | null;
  batchNumber: string;
  kitchenId: string;
  quantityLeft: number;
  status: string;
  productName?: string | null;
}

function preparations() {
  return getTenantRoot().collection('preparations');
}

function recipes() {
  return getTenantRoot().collection('recipes');
}

function kitchenStock() {
  return getTenantRoot().collection('kitchen_ingredient_stock');
}

function consumptionLogs() {
  return getTenantRoot().collection('ingredient_consumption');
}

async function consume(
  source: ConsumptionSource,
  items: ConsumptionItem[],
  userId: string
): Promise<void> {
  const mode = await settingsService.getIngredientDeductionMode();
  if (mode === 'OFF') return;

  // Aggregate quantities per product (a cart can repeat a product line).
  const perProduct = new Map<string, number>();
  for (const item of items) {
    if (!item.productId || !(item.quantity > 0)) continue;
    perProduct.set(item.productId, (perProduct.get(item.productId) ?? 0) + item.quantity);
  }
  if (perProduct.size === 0) return;

  if (mode === 'FRACTIONAL') {
    await consumeFractional(source, perProduct, userId);
  } else {
    await consumePreparation(source, perProduct, userId);
  }
}

/**
 * PREPARATION mode: draw each sold portion FIFO from the product's ACTIVE
 * preparation batches (the batch already deducted raw ingredients when cooked).
 */
async function consumePreparation(
  source: ConsumptionSource,
  perProduct: Map<string, number>,
  userId: string
): Promise<void> {
  // Pre-tx: find candidate ACTIVE batches per product, FIFO oldest-first across
  // all kitchens. Products with no batch AND no recipe are not kitchen-tracked
  // (sodas etc.) — drop them silently so they never spam shortfalls.
  const candidates = new Map<string, FirebaseFirestore.QueryDocumentSnapshot[]>();
  const tracked = new Map<string, number>();
  for (const [productId, qty] of perProduct) {
    const batchSnap = await preparations()
      .where('productId', '==', productId)
      .where('status', '==', 'ACTIVE')
      .orderBy('preparedAt', 'asc')
      .limit(20)
      .get();
    if (!batchSnap.empty) {
      candidates.set(productId, batchSnap.docs);
      tracked.set(productId, qty);
      continue;
    }
    const recipeSnap = await recipes().where('productId', '==', productId).limit(1).get();
    if (!recipeSnap.empty) {
      // Kitchen-tracked (has a recipe) but nothing cooked — full shortfall line.
      candidates.set(productId, []);
      tracked.set(productId, qty);
    }
  }
  if (tracked.size === 0) return;

  const markerRef = consumptionLogs().doc(`${source.type}__${source.id}`);

  await markerRef.firestore.runTransaction(async (t) => {
    // Idempotency: one consumption per source, ever.
    const marker = await t.get(markerRef);
    if (marker.exists) return;

    // Re-read batches inside the tx (all reads before writes).
    const freshByProduct = new Map<
      string,
      Array<{ ref: FirebaseFirestore.DocumentReference; data: PrepBatchDoc }>
    >();
    for (const [productId, docs] of candidates) {
      const fresh = await Promise.all(docs.map((d) => t.get(d.ref)));
      freshByProduct.set(
        productId,
        fresh
          .filter((s) => s.exists)
          .map((s) => ({ ref: s.ref, data: s.data() as PrepBatchDoc }))
          .filter((b) => b.data.status === 'ACTIVE' && b.data.quantityLeft > 0)
      );
    }

    let hasShortfall = false;
    const lines: Array<Record<string, unknown>> = [];

    for (const [productId, required] of tracked) {
      const batches = freshByProduct.get(productId) ?? [];
      let remaining = required;
      const consumed: Array<Record<string, unknown>> = [];

      for (const batch of batches) {
        if (remaining <= 0) break;
        const take = Math.min(remaining, batch.data.quantityLeft);
        if (take <= 0) continue;
        const newLeft = batch.data.quantityLeft - take;
        t.update(batch.ref, {
          quantityLeft: newLeft,
          status: newLeft <= 0 ? 'DEPLETED' : 'ACTIVE',
          updatedAt: FieldValue.serverTimestamp(),
        });
        consumed.push({
          preparationId: batch.ref.id,
          batchNumber: batch.data.batchNumber,
          kitchenId: batch.data.kitchenId,
          quantity: take,
        });
        remaining -= take;
      }

      if (remaining > 0) hasShortfall = true;
      lines.push({
        productId,
        productName: batches[0]?.data.productName ?? null,
        quantityRequired: required,
        consumed,
        shortfall: remaining,
      });
    }

    // The consumption doc is both the audit record and the idempotency marker,
    // committed atomically with the batch decrements.
    t.set(markerRef, {
      sourceType: source.type,
      sourceId: source.id,
      reference: source.reference,
      mode: 'PREPARATION',
      lines,
      hasShortfall,
      userId,
      createdAt: FieldValue.serverTimestamp(),
    });
  });
}

/**
 * FRACTIONAL mode: deduct each sold product's recipe ingredients straight from
 * kitchen_ingredient_stock — no cook-a-batch step. Recipe lines describe ONE
 * BATCH of `yield` portions (same convention as preparation/food-cost), so one
 * sold portion consumes `line.quantity / yield` of each ingredient.
 *
 * Kitchen: a recipe isn't tied to a kitchen, so we deduct from the ingredient's
 * stock rows across kitchens (single-kitchen tenants have exactly one; others
 * drain FIFO by row). Stock is capped at 0 — a shortfall is recorded, never a
 * negative balance, and never blocks the sale.
 */
async function consumeFractional(
  source: ConsumptionSource,
  perProduct: Map<string, number>,
  userId: string
): Promise<void> {
  // Resolve each sold product → its recipe (unique per productId) and sum, per
  // ingredient, the stock-unit quantity to deduct across every sold line.
  // Products with no recipe aren't kitchen-tracked (sodas etc.) — skip silently.
  const perIngredient = new Map<string, { quantity: number; name: string | null }>();
  const products: Array<{ productId: string; productName: string | null; quantity: number }> = [];

  for (const [productId, soldQty] of perProduct) {
    const recipeSnap = await recipes().where('productId', '==', productId).limit(1).get();
    if (recipeSnap.empty) continue;
    const recipe = recipeSnap.docs[0].data() as {
      productName?: string | null;
      yield: number;
      ingredients: Array<{
        ingredientId: string | null;
        ingredientName: string | null;
        quantity: number;
      }>;
    };
    const yieldVal = recipe.yield > 0 ? recipe.yield : 1;
    products.push({ productId, productName: recipe.productName ?? null, quantity: soldQty });
    for (const line of recipe.ingredients ?? []) {
      if (!line.ingredientId) continue;
      const deduct = (line.quantity / yieldVal) * soldQty;
      if (!(deduct > 0)) continue;
      const cur = perIngredient.get(line.ingredientId);
      perIngredient.set(line.ingredientId, {
        quantity: (cur?.quantity ?? 0) + deduct,
        name: cur?.name ?? line.ingredientName ?? null,
      });
    }
  }
  if (perIngredient.size === 0) return; // nothing kitchen-tracked was sold

  // Pre-tx: gather each ingredient's stock rows (refs re-read inside the tx).
  const stockRefsByIngredient = new Map<string, FirebaseFirestore.DocumentReference[]>();
  for (const ingredientId of perIngredient.keys()) {
    const snap = await kitchenStock().where('ingredientId', '==', ingredientId).get();
    stockRefsByIngredient.set(
      ingredientId,
      snap.docs.map((d) => d.ref)
    );
  }

  const markerRef = consumptionLogs().doc(`${source.type}__${source.id}`);

  await markerRef.firestore.runTransaction(async (t) => {
    // Idempotency: one consumption per source, ever.
    const marker = await t.get(markerRef);
    if (marker.exists) return;

    // Re-read all stock rows inside the tx (all reads before writes).
    const freshByIngredient = new Map<
      string,
      Array<{ ref: FirebaseFirestore.DocumentReference; currentStock: number }>
    >();
    for (const [ingredientId, refs] of stockRefsByIngredient) {
      const snaps = await Promise.all(refs.map((r) => t.get(r)));
      freshByIngredient.set(
        ingredientId,
        snaps
          .filter((s) => s.exists)
          .map((s) => ({
            ref: s.ref,
            currentStock: (s.data() as { currentStock?: number }).currentStock ?? 0,
          }))
      );
    }

    let hasShortfall = false;
    const lines: Array<Record<string, unknown>> = [];

    for (const [ingredientId, { quantity: required, name }] of perIngredient) {
      const rows = freshByIngredient.get(ingredientId) ?? [];
      let remaining = required;
      const deducted: Array<Record<string, unknown>> = [];
      for (const row of rows) {
        if (remaining <= 0) break;
        // Cap at what's on hand — never drive a stock row negative.
        const take = Math.min(remaining, row.currentStock);
        if (take <= 0) continue;
        t.update(row.ref, {
          currentStock: FieldValue.increment(-take),
          totalConsumed: FieldValue.increment(take),
          updatedAt: FieldValue.serverTimestamp(),
        });
        deducted.push({ stockId: row.ref.id, quantity: take });
        remaining -= take;
      }
      if (remaining > 1e-9) hasShortfall = true;
      lines.push({
        ingredientId,
        ingredientName: name,
        quantityRequired: required,
        deducted,
        shortfall: remaining > 1e-9 ? remaining : 0,
      });
    }

    // The consumption doc is both the audit record and the idempotency marker,
    // committed atomically with the stock decrements.
    t.set(markerRef, {
      sourceType: source.type,
      sourceId: source.id,
      reference: source.reference,
      mode: 'FRACTIONAL',
      products,
      lines,
      hasShortfall,
      userId,
      createdAt: FieldValue.serverTimestamp(),
    });
  });
}

/**
 * Undo a consumption — credit back exactly what was taken. Used when a sale is
 * voided/refunded: without this, kitchen stock is lost permanently while the
 * product-stock ledger is restored.
 *
 * Both modes already record their withdrawals precisely enough to reverse:
 * FRACTIONAL keeps `line.deducted[] = {stockId, quantity}` and PREPARATION keeps
 * `line.consumed[] = {preparationId, quantity}`. Shortfalls were never deducted,
 * so they're simply not credited back.
 *
 * Idempotent: the whole reversal (credits + the `reversedAt` stamp) commits in
 * ONE transaction, and a marker that is missing or already reversed is a no-op —
 * so voiding twice can never double-credit.
 */
async function reverse(source: ConsumptionSource, userId: string): Promise<void> {
  const markerRef = consumptionLogs().doc(`${source.type}__${source.id}`);

  await markerRef.firestore.runTransaction(async (t) => {
    const marker = await t.get(markerRef);
    if (!marker.exists) return; // nothing was ever consumed (mode OFF, no recipe)
    const data = marker.data() as {
      mode?: string;
      reversedAt?: unknown;
      lines?: Array<Record<string, unknown>>;
    };
    if (data.reversedAt) return; // already reversed

    const lines = data.lines ?? [];

    if (data.mode === 'FRACTIONAL') {
      // Credit each kitchen_ingredient_stock row the exact amount taken from it.
      for (const line of lines) {
        const deducted = (line.deducted ?? []) as Array<{ stockId: string; quantity: number }>;
        for (const d of deducted) {
          if (!d?.stockId || !(d.quantity > 0)) continue;
          t.update(kitchenStock().doc(d.stockId), {
            currentStock: FieldValue.increment(d.quantity),
            totalConsumed: FieldValue.increment(-d.quantity),
            updatedAt: FieldValue.serverTimestamp(),
          });
        }
      }
    } else {
      // PREPARATION: give the portions back to the batches they came from, and
      // revive any batch this sale had emptied.
      const refs: FirebaseFirestore.DocumentReference[] = [];
      const credits: Array<{ ref: FirebaseFirestore.DocumentReference; quantity: number }> = [];
      for (const line of lines) {
        const consumed = (line.consumed ?? []) as Array<{
          preparationId: string;
          quantity: number;
        }>;
        for (const c of consumed) {
          if (!c?.preparationId || !(c.quantity > 0)) continue;
          const ref = preparations().doc(c.preparationId);
          refs.push(ref);
          credits.push({ ref, quantity: c.quantity });
        }
      }
      // All reads before writes.
      const snaps = refs.length ? await t.getAll(...refs) : [];
      const leftById = new Map<string, number>();
      snaps.forEach((s) => {
        if (s.exists) leftById.set(s.id, (s.data() as PrepBatchDoc).quantityLeft ?? 0);
      });
      for (const c of credits) {
        if (!leftById.has(c.ref.id)) continue; // batch was deleted — nothing to restore
        const newLeft = (leftById.get(c.ref.id) ?? 0) + c.quantity;
        leftById.set(c.ref.id, newLeft);
        t.update(c.ref, {
          quantityLeft: newLeft,
          status: newLeft > 0 ? 'ACTIVE' : 'DEPLETED',
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
    }

    t.update(markerRef, {
      reversedAt: FieldValue.serverTimestamp(),
      reversedBy: userId,
    });
  });
}

export interface IngredientShortfall {
  ingredientId: string;
  ingredientName: string;
  /** Total quantity sales could not take, in the ingredient's stock unit. */
  totalShortfall: number;
  /** How many sales hit this ingredient empty. */
  occurrences: number;
  lastAt: Date | null;
}

/**
 * Ingredients that ran out during sales **and are still empty**.
 *
 * Deduction deliberately caps at zero and records the gap rather than failing
 * the sale (see the invariants above), which makes running dry completely
 * silent; this is what surfaces it to kitchen staff.
 *
 * The "still empty" half is load-bearing. This drives a banner that tells the
 * kitchen "Receive stock to fix the counts" — so it has to describe a problem
 * that RECEIVING STOCK RESOLVES. It used to report the raw 7-day history of
 * shortfall events, which no amount of restocking could clear: one kitchen
 * refilled all 12 flagged ingredients (Chicken back to 50, stickers to 126) and
 * the banner sat there for the rest of the week telling them to do the thing
 * they had already done. Nothing is lost by dropping them — the full history
 * lives in the Movements ledger, needed/taken/short per line, which is where
 * you go to ask "what did we run out of last week?".
 *
 * Index-free by design: a single `orderBy('createdAt')` on one collection uses
 * the automatic single-field index. Adding a `where` alongside it would require
 * a composite index deploy — filter in memory instead, as we do for `days`.
 */
async function listRecentShortfalls(days = 7, scanLimit = 100): Promise<IngredientShortfall[]> {
  const snap = await consumptionLogs().orderBy('createdAt', 'desc').limit(scanLimit).get();
  const cutoff = Date.now() - days * 24 * 60 * 60 * 1000;

  const byIngredient = new Map<string, IngredientShortfall>();
  for (const doc of snap.docs) {
    const data = doc.data() as {
      createdAt?: FirebaseFirestore.Timestamp;
      reversedAt?: unknown;
      lines?: Array<{ ingredientId?: string; ingredientName?: string; shortfall?: number }>;
    };
    // A voided sale's shortfall is history, not a kitchen problem.
    if (data.reversedAt) continue;
    const at = data.createdAt?.toDate() ?? null;
    if (at && at.getTime() < cutoff) continue;

    for (const line of data.lines ?? []) {
      const short = line.shortfall ?? 0;
      if (!line.ingredientId || short <= 1e-9) continue;
      const acc = byIngredient.get(line.ingredientId);
      if (acc) {
        acc.totalShortfall += short;
        acc.occurrences += 1;
        if (at && (!acc.lastAt || at > acc.lastAt)) acc.lastAt = at;
      } else {
        byIngredient.set(line.ingredientId, {
          ingredientId: line.ingredientId,
          ingredientName: line.ingredientName ?? 'Unknown ingredient',
          totalShortfall: short,
          occurrences: 1,
          lastAt: at,
        });
      }
    }
  }

  if (byIngredient.size === 0) return [];

  // Drop everything that has been restocked since. One extra read, and only
  // when something actually ran short.
  //
  // Summed across kitchens: stock anywhere means the kitchen can cook it, so
  // the alert is stale. (A shortfall row doesn't say which kitchen ran dry, and
  // for a single-kitchen tenant — nearly all of them — the two are the same.)
  const stockSnap = await kitchenStock().get();
  const onHand = new Map<string, number>();
  for (const d of stockSnap.docs) {
    const s = d.data() as { ingredientId?: string; currentStock?: number };
    if (!s.ingredientId) continue;
    onHand.set(s.ingredientId, (onHand.get(s.ingredientId) ?? 0) + (s.currentStock ?? 0));
  }

  return [...byIngredient.values()]
    .filter((r) => (onHand.get(r.ingredientId) ?? 0) <= 1e-9)
    .sort((a, b) => b.totalShortfall - a.totalShortfall);
}

export const ingredientConsumptionService = {
  /** Raw engine — throws on infra errors. For tests / manual replay. */
  consume,

  /** Recent "sale could not take its ingredients" events, newest window first. */
  listRecentShortfalls,

  /** Raw reversal — throws on infra errors. For tests / manual replay. */
  reverse,

  /**
   * The entry point sale paths use. Fire-and-forget: never throws, never meant
   * to be awaited — call it AFTER the sale/settle transaction has committed.
   */
  consumeSafe(source: ConsumptionSource, items: ConsumptionItem[], userId: string): void {
    consume(source, items, userId).catch((err) =>
      console.error(
        `[ingredient-consumption] failed for ${source.type} ${source.reference}:`,
        err
      )
    );
  },

  /**
   * The entry point void/refund paths use. Same fire-and-forget contract as
   * `consumeSafe`: a failed kitchen credit must never fail the void.
   */
  reverseSafe(source: ConsumptionSource, userId: string): void {
    reverse(source, userId).catch((err) =>
      console.error(
        `[ingredient-consumption] reversal failed for ${source.type} ${source.reference}:`,
        err
      )
    );
  },
};
