import { FieldValue } from 'firebase-admin/firestore';
import { randomBytes } from 'node:crypto';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';

/**
 * How the public storefront LOOKS — the layout a shop picked, whether it takes
 * orders online at all, where the "Menu sections" layout gets its menus, and the
 * Showcase banner + featured row. Only the look changes between layouts: cart,
 * checkout, tracking and pricing are shared, and prices / photos / stock always
 * come from the product records, never from here.
 *
 * Two docs, so the large one is only read when it is actually shown:
 *   settings/storefront_design — layout, takeOrders, menuSource, showcase
 *   settings/storefront_menu   — the shop's own custom menu tree
 *
 * Everything is OPTIONAL on disk and absent means "today's behaviour": a tenant
 * that never opened the design picker resolves to CLASSIC, takes orders, mirrors
 * the POS — byte-identical storefront, no migration, no backfill. Read it through
 * get()/getMenu(), never raw, so a corrupt value can never reach a customer.
 */

/**
 * LIST = one long page: category tabs that jump to a heading, a row per item.
 * It reads the same menu tree "Menu sections" does (POS or custom) and badges
 * the Showcase featured items as "Popular".
 */
export const STOREFRONT_LAYOUTS = ['CLASSIC', 'MENU', 'SHOWCASE', 'LIST'] as const;
export type StorefrontLayout = (typeof STOREFRONT_LAYOUTS)[number];
export type StorefrontMenuSource = 'POS' | 'CUSTOM';
export const STOREFRONT_ITEM_STYLES = ['TILES', 'CARDS'] as const;
export type StorefrontItemStyle = (typeof STOREFRONT_ITEM_STYLES)[number];
export const STOREFRONT_CATEGORY_STYLES = ['CHIPS', 'CARDS'] as const;
export type StorefrontCategoryStyle = (typeof STOREFRONT_CATEGORY_STYLES)[number];

export const SHOWCASE_LIMITS = { headline: 80, subline: 160, featured: 24 } as const;
export const CUSTOM_MENU_LIMITS = { mains: 60, subs: 40, name: 60, items: 300 } as const;

export interface StorefrontShowcase {
  bannerUrl: string | null;
  headline: string | null;
  subline: string | null;
  /** Product ids in display order. Resolved against live products on read. */
  featuredIds: string[];
}

export interface StorefrontDesign {
  layout: StorefrontLayout;
  /** false = browse-only: no cart, no checkout, a "Call to order" bar instead. */
  takeOrders: boolean;
  menuSource: StorefrontMenuSource;
  /** How "Menu sections" lists items: TILES (rows, the original) or CARDS (grid). */
  itemStyle: StorefrontItemStyle;
  /**
   * How "Menu sections" offers a main menu's categories: CHIPS (a chip row over
   * every item, the original) or CARDS (a card per category, tapped before its
   * items — one more step).
   */
  categoryStyle: StorefrontCategoryStyle;
  showcase: StorefrontShowcase;
}

export interface CustomSubMenu {
  id: string;
  name: string;
  productIds: string[];
}

export interface CustomMainMenu {
  id: string;
  name: string;
  imageUrl: string | null;
  /** Items shown ABOVE the sub-menus, with no heading. */
  productIds: string[];
  subs: CustomSubMenu[];
}

export interface DesignInput {
  layout?: string;
  takeOrders?: boolean;
  menuSource?: string;
  itemStyle?: string;
  categoryStyle?: string;
  showcase?: {
    bannerUrl?: string | null;
    headline?: string | null;
    subline?: string | null;
    featuredIds?: string[];
  };
}

function designRef() {
  return getTenantRoot().collection('settings').doc('storefront_design');
}

function menuRef() {
  return getTenantRoot().collection('settings').doc('storefront_menu');
}

/** Unknown / missing / corrupt → CLASSIC. Accepts any case on input. */
export function resolveLayout(v: unknown): StorefrontLayout {
  const s = typeof v === 'string' ? v.trim().toUpperCase() : '';
  return (STOREFRONT_LAYOUTS as readonly string[]).includes(s) ? (s as StorefrontLayout) : 'CLASSIC';
}

/** Anything other than an explicit CUSTOM → POS. */
export function resolveMenuSource(v: unknown): StorefrontMenuSource {
  return typeof v === 'string' && v.trim().toUpperCase() === 'CUSTOM' ? 'CUSTOM' : 'POS';
}

/** Anything other than an explicit CARDS → TILES (how every store looked before). */
export function resolveItemStyle(v: unknown): StorefrontItemStyle {
  return typeof v === 'string' && v.trim().toUpperCase() === 'CARDS' ? 'CARDS' : 'TILES';
}

/** Anything other than an explicit CARDS → CHIPS (how every store looked before). */
export function resolveCategoryStyle(v: unknown): StorefrontCategoryStyle {
  return typeof v === 'string' && v.trim().toUpperCase() === 'CARDS' ? 'CARDS' : 'CHIPS';
}

function cleanText(v: unknown, max: number): string | null {
  if (typeof v !== 'string') return null;
  const t = v.trim();
  return t ? t.slice(0, max) : null;
}

/** De-duplicated non-empty string ids, order kept, capped. */
function cleanIds(v: unknown, cap: number): string[] {
  if (!Array.isArray(v)) return [];
  const seen = new Set<string>();
  const out: string[] = [];
  for (const raw of v) {
    if (typeof raw !== 'string') continue;
    const id = raw.trim();
    if (!id || seen.has(id)) continue;
    seen.add(id);
    out.push(id);
    if (out.length >= cap) break;
  }
  return out;
}

function newId() {
  return randomBytes(4).toString('hex');
}

/** Resolve a stored design doc (possibly empty / legacy / corrupt) to the full shape. */
export function resolveDesign(stored: Record<string, any> | undefined): StorefrontDesign {
  const s = stored ?? {};
  const sc = (s.showcase ?? {}) as Record<string, unknown>;
  return {
    layout: resolveLayout(s.layout),
    takeOrders: s.takeOrders !== false,
    menuSource: resolveMenuSource(s.menuSource),
    itemStyle: resolveItemStyle(s.itemStyle),
    categoryStyle: resolveCategoryStyle(s.categoryStyle),
    showcase: {
      bannerUrl: cleanText(sc.bannerUrl, 2048),
      headline: cleanText(sc.headline, SHOWCASE_LIMITS.headline),
      subline: cleanText(sc.subline, SHOWCASE_LIMITS.subline),
      featuredIds: cleanIds(sc.featuredIds, SHOWCASE_LIMITS.featured),
    },
  };
}

/**
 * Validate + normalise a custom menu as a CALLER sent it. Strict on shape (a bad
 * save is a 400 the editor can show) but lenient on ids: a missing id is minted,
 * a duplicate one re-minted, so the client never has to.
 */
export function normalizeCustomMenu(input: unknown): CustomMainMenu[] {
  if (!Array.isArray(input)) throw new AppError(400, 'The menu must be a list of main menus.');
  if (input.length > CUSTOM_MENU_LIMITS.mains) {
    throw new AppError(400, `A menu can have at most ${CUSTOM_MENU_LIMITS.mains} main menus.`);
  }
  const ids = new Set<string>();
  const uniqueId = (v: unknown) => {
    let id = typeof v === 'string' && /^[A-Za-z0-9_-]{1,40}$/.test(v) ? v : newId();
    while (ids.has(id)) id = newId();
    ids.add(id);
    return id;
  };
  const name = (v: unknown, what: string) => {
    const t = typeof v === 'string' ? v.trim() : '';
    if (!t) throw new AppError(400, `Every ${what} needs a name.`);
    if (t.length > CUSTOM_MENU_LIMITS.name) {
      throw new AppError(400, `"${t.slice(0, 20)}…" is too long — names can be ${CUSTOM_MENU_LIMITS.name} characters.`);
    }
    return t;
  };
  return input.map((raw: any) => {
    const subsIn = Array.isArray(raw?.subs) ? raw.subs : [];
    const mainName = name(raw?.name, 'main menu');
    if (subsIn.length > CUSTOM_MENU_LIMITS.subs) {
      throw new AppError(400, `"${mainName}" can have at most ${CUSTOM_MENU_LIMITS.subs} sub-menus.`);
    }
    return {
      id: uniqueId(raw?.id),
      name: mainName,
      imageUrl: cleanText(raw?.imageUrl, 2048),
      productIds: cleanIds(raw?.productIds, CUSTOM_MENU_LIMITS.items),
      subs: subsIn.map((s: any) => ({
        id: uniqueId(s?.id),
        name: name(s?.name, 'sub-menu'),
        productIds: cleanIds(s?.productIds, CUSTOM_MENU_LIMITS.items),
      })),
    };
  });
}

/**
 * The custom menu with every product id resolved against what is actually on
 * sale, dead ids dropped, and menus/sub-menus left empty by that dropped — so a
 * visitor never sees a dead entry. May come back EMPTY: the storefront then falls
 * back to the POS tree, so a half-finished setup never shows a blank store.
 */
export function filterCustomMenu(mains: CustomMainMenu[], sellable: Set<string>): CustomMainMenu[] {
  return mains
    .map((m) => ({
      ...m,
      productIds: m.productIds.filter((id) => sellable.has(id)),
      subs: m.subs
        .map((s) => ({ ...s, productIds: s.productIds.filter((id) => sellable.has(id)) }))
        .filter((s) => s.productIds.length > 0),
    }))
    .filter((m) => m.productIds.length > 0 || m.subs.length > 0);
}

export const storefrontDesignService = {
  async get(): Promise<StorefrontDesign> {
    const snap = await designRef().get();
    return resolveDesign(snap.exists ? snap.data() : undefined);
  },

  async update(input: DesignInput): Promise<StorefrontDesign> {
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.layout !== undefined) {
      const l = typeof input.layout === 'string' ? input.layout.trim().toUpperCase() : '';
      if (!(STOREFRONT_LAYOUTS as readonly string[]).includes(l)) {
        throw new AppError(400, 'Pick one of the storefront designs.');
      }
      patch.layout = l;
    }
    if (input.takeOrders !== undefined) patch.takeOrders = input.takeOrders === true;
    if (input.menuSource !== undefined) patch.menuSource = resolveMenuSource(input.menuSource);
    if (input.itemStyle !== undefined) {
      const st = typeof input.itemStyle === 'string' ? input.itemStyle.trim().toUpperCase() : '';
      if (!(STOREFRONT_ITEM_STYLES as readonly string[]).includes(st)) {
        throw new AppError(400, 'Show items as tiles or cards.');
      }
      patch.itemStyle = st;
    }
    if (input.categoryStyle !== undefined) {
      const st = typeof input.categoryStyle === 'string' ? input.categoryStyle.trim().toUpperCase() : '';
      if (!(STOREFRONT_CATEGORY_STYLES as readonly string[]).includes(st)) {
        throw new AppError(400, 'Show categories as chips or cards.');
      }
      patch.categoryStyle = st;
    }
    const sc = input.showcase;
    if (sc) {
      if (sc.headline != null && sc.headline.trim().length > SHOWCASE_LIMITS.headline) {
        throw new AppError(400, `The headline can be at most ${SHOWCASE_LIMITS.headline} characters.`);
      }
      if (sc.subline != null && sc.subline.trim().length > SHOWCASE_LIMITS.subline) {
        throw new AppError(400, `The line under the headline can be at most ${SHOWCASE_LIMITS.subline} characters.`);
      }
      if (sc.featuredIds && sc.featuredIds.length > SHOWCASE_LIMITS.featured) {
        throw new AppError(400, `You can feature at most ${SHOWCASE_LIMITS.featured} products.`);
      }
      // Dotted paths so saving the banner never wipes the featured list, and vice versa.
      if (sc.bannerUrl !== undefined) patch['showcase.bannerUrl'] = cleanText(sc.bannerUrl, 2048);
      if (sc.headline !== undefined) patch['showcase.headline'] = cleanText(sc.headline, SHOWCASE_LIMITS.headline);
      if (sc.subline !== undefined) patch['showcase.subline'] = cleanText(sc.subline, SHOWCASE_LIMITS.subline);
      if (sc.featuredIds !== undefined) {
        patch['showcase.featuredIds'] = cleanIds(sc.featuredIds, SHOWCASE_LIMITS.featured);
      }
    }
    const ref = designRef();
    // update() needs the doc to exist for dotted paths; set() with merge would
    // write the literal key "showcase.bannerUrl". Create it empty first.
    if (!(await ref.get()).exists) await ref.set({ createdAt: FieldValue.serverTimestamp() });
    await ref.update(patch);
    return this.get();
  },

  /** The stored custom menu, unfiltered (the admin editor needs the raw ids). */
  async getMenu(): Promise<CustomMainMenu[]> {
    const snap = await menuRef().get();
    const mains = snap.exists ? (snap.data() as any)?.mains : undefined;
    if (!Array.isArray(mains)) return [];
    try {
      return normalizeCustomMenu(mains);
    } catch {
      // A doc that no longer passes validation must never break the storefront.
      return [];
    }
  },

  async saveMenu(mains: unknown): Promise<CustomMainMenu[]> {
    const clean = normalizeCustomMenu(mains);
    await menuRef().set({ mains: clean, updatedAt: FieldValue.serverTimestamp() });
    return clean;
  },

  /**
   * Put ONE product at the end of a main menu's own items or of one of its
   * sub-menus — the product form's "Add to my online menu". A transaction, so it
   * cannot undo an edit the Custom menu editor saves at the same moment, which a
   * read-modify-saveMenu from the client would. Already in that list = no change.
   */
  async addMenuItem(input: { productId?: string; mainId?: string; subId?: string | null }): Promise<CustomMainMenu[]> {
    const productId = (input.productId ?? '').trim();
    if (!productId || !input.mainId) throw new AppError(400, 'Pick a place on your online menu.');
    const product = await getTenantRoot().collection('products').doc(productId).get();
    if (!product.exists) throw new AppError(404, 'That product no longer exists.');
    const ref = menuRef();
    return ref.firestore.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      const raw = snap.exists ? (snap.data() as any)?.mains : undefined;
      let mains: CustomMainMenu[] = [];
      try {
        mains = Array.isArray(raw) ? normalizeCustomMenu(raw) : [];
      } catch {
        // A corrupt doc reads as no menu (as in getMenu), so the place is "gone".
      }
      const main = mains.find((m) => m.id === input.mainId);
      const list = input.subId ? main?.subs.find((s) => s.id === input.subId) : main;
      if (!main || !list) {
        throw new AppError(404, 'That place is no longer on your online menu. Open the product again and pick another.');
      }
      if (!list.productIds.includes(productId)) {
        if (list.productIds.length >= CUSTOM_MENU_LIMITS.items) {
          throw new AppError(400, `"${list.name}" is full: a list can hold ${CUSTOM_MENU_LIMITS.items} items.`);
        }
        list.productIds.push(productId);
        tx.set(ref, { mains, updatedAt: FieldValue.serverTimestamp() });
      }
      return mains;
    });
  },
};
