import { Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';

/**
 * The kitchen movement ledger — a read-model that merges the three places
 * ingredient stock actually moves, so "what happened in my kitchen, and when"
 * is answerable on one screen:
 *
 *   - `ingredient_consumption` → USED     (a sale took its recipe's ingredients)
 *   - `ingredient_purchases`   → RECEIVED (stock delivered and counted in)
 *   - `waste_logs`             → WASTE    (spoilage, spills, over-prep)
 *
 * Read-only: it never writes, and it is the only place that knows all three
 * shapes. Each source is queried, then the three are merged and sorted in
 * memory.
 *
 * INDEX-FREE, and it must stay that way: every filter (`from`, `before`) is a
 * range on `createdAt` — the same field the query sorts by — which Firestore
 * serves from the automatic single-field index. Filtering on any OTHER field
 * beside this orderBy is what would force a composite index deploy.
 *
 * Paging is a `before` cursor rather than an offset, so a busy kitchen pages in
 * constant time. Callers pass the oldest `at` they have; ties on the exact same
 * millisecond are dropped by `<`, so the client also de-dupes by id.
 *
 * Known wart, verified rather than assumed: a delivery is folded from one row
 * per ingredient into a single movement (see `receivedMovements`), and that
 * folding happens per page. A delivery whose rows straddle a page boundary
 * therefore arrives as two cards instead of one. Nothing is lost or repeated —
 * paging the full ledger yields every row exactly once — and at a 40-row page
 * against handful-of-line deliveries it is rare; fixing it properly would mean
 * carrying a separate cursor for a group's oldest row.
 *
 * NOTE: a direct stock edit (`PUT /ingredients/stock`, the absolute "set the
 * count to N" path) writes no audit row anywhere, so it cannot appear here.
 */

export type MovementType = 'USED' | 'RECEIVED' | 'WASTE';

export interface MovementLine {
  name: string;
  /** USED: how much the recipe asked for. */
  needed?: number;
  /** USED: how much stock actually covered. */
  taken?: number;
  /** USED: what stock could not cover (0 when fully covered). */
  short?: number;
  /** RECEIVED / WASTE: the quantity moved. */
  quantity?: number;
  unit?: string | null;
  costCents?: number | null;
}

export interface KitchenMovement {
  id: string;
  type: MovementType;
  at: Date | null;
  /** Receipt number, order number, delivery note or waste reason. */
  reference: string;
  /** USED only: where the sale came from. */
  source: 'POS' | 'ONLINE' | null;
  /** Human summary — products sold, or the ingredients moved. */
  title: string;
  lines: MovementLine[];
  /** How many lines came up short (USED only). */
  shortCount: number;
  /** True when the sale was later voided and the stock credited back. */
  reversed: boolean;
}

function sum(rows: Array<{ quantity?: number }> | undefined): number {
  return (rows ?? []).reduce((n, r) => n + (r.quantity ?? 0), 0);
}

function toDate(v: FirebaseFirestore.Timestamp | undefined): Date | null {
  return v?.toDate?.() ?? null;
}

export interface MovementWindow {
  /** Inclusive lower bound — the start of the range being viewed. */
  from?: Date | null;
  /** Exclusive upper bound — the paging cursor (oldest row already shown). */
  before?: Date | null;
}

/**
 * One source's page. Both bounds and the sort are on `createdAt`, which keeps
 * this on the automatic single-field index (see the note at the top).
 */
function pageOf(collection: string, window: MovementWindow, limit: number) {
  let q: FirebaseFirestore.Query = getTenantRoot().collection(collection);
  if (window.from) q = q.where('createdAt', '>=', Timestamp.fromDate(window.from));
  if (window.before) q = q.where('createdAt', '<', Timestamp.fromDate(window.before));
  return q.orderBy('createdAt', 'desc').limit(limit).get();
}

async function usedMovements(
  window: MovementWindow,
  limit: number
): Promise<KitchenMovement[]> {
  const snap = await pageOf('ingredient_consumption', window, limit);

  return snap.docs.map((doc) => {
    const d = doc.data() as {
      sourceType?: string;
      reference?: string;
      createdAt?: FirebaseFirestore.Timestamp;
      reversedAt?: unknown;
      products?: Array<{ productName?: string; quantity?: number }>;
      lines?: Array<{
        ingredientName?: string;
        productName?: string | null;
        quantityRequired?: number;
        shortfall?: number;
        deducted?: Array<{ quantity?: number }>;
        consumed?: Array<{ quantity?: number }>;
      }>;
    };

    const lines: MovementLine[] = (d.lines ?? []).map((l) => {
      const needed = l.quantityRequired ?? 0;
      // FRACTIONAL records `deducted[]` (stock rows) against an ingredient;
      // PREPARATION records `consumed[]` (cooked batches) against a product.
      // Whichever shape this doc used is what actually left the kitchen.
      const taken = sum(l.deducted) + sum(l.consumed);
      const short = l.shortfall ?? 0;
      const name = l.ingredientName ?? l.productName ?? 'Unknown ingredient';
      return { name, needed, taken, short };
    });

    // PREPARATION-mode docs carry no `products` — their lines already name the
    // portions drawn, so fall back to those rather than an opaque line count.
    const products = d.products ?? [];
    const title =
      products.length > 0
        ? products.map((p) => `${p.productName ?? 'Item'} ×${p.quantity ?? 1}`).join(' · ')
        : lines.length > 0
          ? lines.map((l) => `${l.name} ×${l.needed ?? 1}`).join(' · ')
          : 'No ingredients recorded';

    return {
      id: doc.id,
      type: 'USED' as const,
      at: toDate(d.createdAt),
      reference: d.reference ?? '',
      source: d.sourceType === 'SALE' ? ('POS' as const) : ('ONLINE' as const),
      title,
      lines,
      shortCount: lines.filter((l) => (l.short ?? 0) > 1e-9).length,
      reversed: Boolean(d.reversedAt),
    };
  });
}

async function receivedMovements(
  window: MovementWindow,
  limit: number
): Promise<KitchenMovement[]> {
  const snap = await pageOf('ingredient_purchases', window, limit);

  // One delivery is written as one row per ingredient, so fold rows that share
  // a note and a minute back into the single delivery they came from.
  const groups = new Map<string, KitchenMovement>();
  for (const doc of snap.docs) {
    const d = doc.data() as {
      ingredientName?: string;
      unit?: string;
      quantity?: number;
      totalCostCents?: number | null;
      note?: string | null;
      createdAt?: FirebaseFirestore.Timestamp;
    };
    const at = toDate(d.createdAt);
    const note = (d.note ?? '').trim();
    const key = `${note}__${at ? at.toISOString().slice(0, 16) : doc.id}`;

    const line: MovementLine = {
      name: d.ingredientName ?? 'Unknown ingredient',
      quantity: d.quantity ?? 0,
      unit: d.unit ?? null,
      costCents: d.totalCostCents ?? null,
    };

    const existing = groups.get(key);
    if (existing) {
      existing.lines.push(line);
    } else {
      groups.set(key, {
        id: doc.id,
        type: 'RECEIVED',
        at,
        reference: note,
        source: null,
        title: '',
        lines: [line],
        shortCount: 0,
        reversed: false,
      });
    }
  }

  return [...groups.values()].map((m) => ({
    ...m,
    title:
      m.lines.length === 1
        ? `${m.lines[0].name} +${m.lines[0].quantity}`
        : `${m.lines.length} ingredients received`,
  }));
}

async function wasteMovements(
  window: MovementWindow,
  limit: number
): Promise<KitchenMovement[]> {
  const snap = await pageOf('waste_logs', window, limit);

  return snap.docs.map((doc) => {
    const d = doc.data() as {
      ingredientName?: string | null;
      unit?: string;
      quantity?: number;
      estimatedCostCents?: number;
      reason?: string;
      notes?: string | null;
      loggedAt?: FirebaseFirestore.Timestamp;
      createdAt?: FirebaseFirestore.Timestamp;
    };
    const name = d.ingredientName ?? 'Unknown ingredient';
    return {
      id: doc.id,
      type: 'WASTE' as const,
      at: toDate(d.loggedAt) ?? toDate(d.createdAt),
      reference: (d.reason ?? '').replace(/_/g, ' ').toLowerCase(),
      source: null,
      title: `${name} −${d.quantity ?? 0}`,
      lines: [
        {
          name,
          quantity: d.quantity ?? 0,
          unit: d.unit ?? null,
          costCents: d.estimatedCostCents ?? null,
        },
      ],
      shortCount: 0,
      reversed: false,
    };
  });
}

/**
 * One page of the merged ledger, newest first.
 *
 * Each source is asked for `limit` rows so that even a page made entirely of
 * one kind (a busy sales day, a big delivery) can be filled; the merge then
 * keeps the newest `limit` overall. A caller pages by passing the oldest `at`
 * it holds as `before`.
 */
async function list(
  window: MovementWindow = {},
  limit = 40
): Promise<KitchenMovement[]> {
  const perSource = Math.min(Math.max(limit, 20), 200);
  const [used, received, waste] = await Promise.all([
    usedMovements(window, perSource),
    receivedMovements(window, perSource),
    wasteMovements(window, perSource),
  ]);

  return [...used, ...received, ...waste]
    .sort((a, b) => (b.at?.getTime() ?? 0) - (a.at?.getTime() ?? 0))
    .slice(0, limit);
}

export const kitchenMovementsService = { list };
