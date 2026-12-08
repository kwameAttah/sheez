import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { AppError } from '../middleware/errorHandler.js';
import { isPlatformTenantData } from '../lib/platform-tenant.js';
import { tenantStorage } from '../lib/tenant-context.js';
import { listPublicVisibleProducts } from './public-menu.util.js';
import { settingsService } from './settings.service.js';
import { featureService } from './super-admin/feature.service.js';
import { productTracksStock } from './stock-mode.js';
import { dishTagsFor } from '../lib/dish-tags.js';
import { toCents } from '../lib/money.js';

/**
 * WHICH STORES ASETENA MAY SEE — the discoverability gate.
 *
 * Asetena is an AI agent on WhatsApp: a customer says "I want banku", the agent
 * finds a vendor and places an order. We are a *platform* to it — one MCP
 * server (mcp/vendor-mcp.router.ts) speaking for many stores. "Vendor" in
 * Asetena's vocabulary is a STORE (a tenant) in ours.
 *
 * A store is NOT a marketplace listing by default. Being on Sheez means a
 * shop bought a till; it does not mean it agreed to take orders from strangers
 * on WhatsApp, that its menu is priced for delivery, or that its opening hours
 * are real. So discoverability is OPT-IN, per store, set by platform staff in
 * the System Console (Console → Marketplace) — never by the store itself.
 *
 * DEFAULT OFF, WITH NO BACKFILL. The flag lives in a top-level, Admin-SDK-only
 * `tenant_marketplace/{tenantId}` doc, and the gate is
 * `where('isDiscoverable', '==', true)`. Firestore's `==` never matches a
 * document that lacks the field, so every store that predates this feature —
 * and every store created after it — is invisible until someone deliberately
 * switches it on. No migration, no index deploy (single-field, auto-indexed).
 * Do not "helpfully" default the field to true on write; the absence IS the
 * answer.
 *
 * ONE GATE, EVERY EXTERNAL SURFACE. `listDiscoverable()` is the only way to ask
 * "which stores may Asetena see?", and both Asetena-facing surfaces call it:
 * the MCP tools and the older `GET /api/public/tenants` consumer directory. Two
 * places answering that question differently is how a store ends up hidden from
 * search but still orderable by anyone holding its id.
 *
 * BEING DISCOVERABLE IS NOT ENOUGH ON ITS OWN. `listDiscoverable()` also
 * requires the tenant to be a live store: status ACTIVE or TRIAL, and not the
 * platform's own tenant (`isPlatform` — which is never a shop). A suspended
 * store stops taking WhatsApp orders the moment it is suspended, without
 * anybody remembering to flip this flag too.
 *
 * THE SAME QUESTION IS ASKED OF EACH DISH. A store being on the marketplace
 * does not mean its whole menu belongs there: the staff-only tasting plate, the
 * catering tray that needs three days' notice, the drink it is licensed to sell
 * in-house but not to deliver. `hiddenProductIds` / `hiddenCategoryIds` take an
 * item or a whole section back off the marketplace WITHOUT touching the
 * store's own catalogue — it stays on the POS and on the shop's storefront,
 * where it was always fine. Hiding is enforced on the ORDER path too, not just
 * in search: an item you cannot find but can still buy by id is not protected.
 *
 * The rest of the config is the LISTING — what Asetena shows and how it ranks
 * (§3 of the vendor guide). `location` matters most: Asetena ranks and filters
 * by distance, so a vendor without coordinates is shown to everyone, including
 * people it cannot deliver to. Money here is integer PESEWAS, which is the same
 * integer our own money columns use (GHS cents == pesewas), so nothing is
 * converted or rounded on the way out.
 */

export interface MarketplaceConfig {
  tenantId: string;
  /** THE gate. Absent/false = Asetena cannot see this store at all. */
  isDiscoverable: boolean;
  /** Neighbourhood shown to customers, e.g. "Osu". */
  area: string | null;
  city: string | null;
  /** administrative_area_level_1, e.g. "Greater Accra". */
  region: string | null;
  /** Decimal degrees. Both or neither — a half-coordinate is not a location. */
  lat: number | null;
  lng: number | null;
  /** Bounds the distance filter. Null = Asetena's platform-wide default. */
  deliveryRadiusKm: number | null;
  /** Overrides distance where the shop knows better than the geometry. */
  serviceAreas: string[];
  prepTimeMins: number | null;
  /** Integer pesewas (GHS 20.00 = 2000). */
  deliveryFeePesewas: number | null;
  minOrderPesewas: number | null;
  /** 0–5, shown next to the vendor. Null = we have no rating to show. */
  rating: number | null;
  /** Menu items kept OFF the marketplace — unsearchable AND unorderable. */
  hiddenProductIds: string[];
  /** Whole sections kept off, so a shop hides "Catering" once, not item by item. */
  hiddenCategoryIds: string[];
  updatedAt: Date | null;
  updatedBy: string | null;
}

/** A store as Asetena needs it — §3 of the vendor guide. */
export interface VendorSummary {
  id: string;
  name: string;
  area: string | null;
  city: string | null;
  region: string | null;
  location: { lat: number; lng: number } | null;
  deliveryRadiusKm?: number;
  serviceAreas?: string[];
  isActive: boolean;
  rating?: number;
  prepTimeMins: number | null;
  deliveryFeePesewas: number;
  minOrderPesewas: number;
}

/** Every field a console editor may write. `isDiscoverable` is the gate. */
export interface MarketplaceConfigInput {
  isDiscoverable?: boolean;
  area?: string | null;
  city?: string | null;
  region?: string | null;
  lat?: number | null;
  lng?: number | null;
  deliveryRadiusKm?: number | null;
  serviceAreas?: string[];
  prepTimeMins?: number | null;
  deliveryFeePesewas?: number | null;
  minOrderPesewas?: number | null;
  rating?: number | null;
  hiddenProductIds?: string[];
  hiddenCategoryIds?: string[];
}

/** Statuses that mean "a shop that is trading today". */
const LIVE_TENANT_STATUSES = new Set(['ACTIVE', 'TRIAL']);

/**
 * The separator in a marketplace item id, `{tenantId}:{productId}`.
 *
 * Asetena's order payload (§7) carries `menuItemId` but no vendor, so an item
 * id has to say which store it belongs to or an order cannot be routed. Both
 * halves are Firestore auto-ids — URL-safe, stable forever, and never
 * containing a colon.
 */
const ITEM_ID_SEP = ':';

export function marketplaceItemId(tenantId: string, productId: string): string {
  return `${tenantId}${ITEM_ID_SEP}${productId}`;
}

/** Split `{tenantId}:{productId}`, or null when it isn't one of ours. */
export function parseMarketplaceItemId(
  itemId: string,
): { tenantId: string; productId: string } | null {
  const idx = itemId.indexOf(ITEM_ID_SEP);
  if (idx <= 0 || idx === itemId.length - 1) return null;
  return { tenantId: itemId.slice(0, idx), productId: itemId.slice(idx + 1) };
}

/** One dish, in the shape §5 of the vendor guide asks for. Small and flat. */
export interface VendorMenuItem {
  id: string;
  name: string;
  description?: string;
  pricePesewas: number;
  isAvailable: boolean;
  dishTags: string[];
  imageUrl?: string;
  categoryName?: string;
}

function configs() {
  return appDb().collection('tenant_marketplace');
}

interface TenantFacts {
  id: string;
  name: string;
  slug: string;
  status: string;
}

function num(v: unknown): number | null {
  return typeof v === 'number' && Number.isFinite(v) ? v : null;
}

/**
 * A GHS amount as integer pesewas.
 *
 * There is no conversion to get wrong: our money columns are already integer
 * GHS cents, and a cent of a cedi IS a pesewa. `toCents` is used rather than
 * `* 100` because it parses the decimal as a string — `12.34 * 100` is
 * 1233.9999999999998 in JavaScript, and a price that rounds down by a pesewa on
 * every item is a bug nobody would look for.
 */
function toPesewas(sellingPrice: number): number {
  return toCents(sellingPrice);
}

/**
 * Is this dish orderable right now?
 *
 * `false` does NOT hide the item — the guide wants the model to be able to say
 * "they've run out of tilapia" rather than silently pretend the dish never
 * existed. An untracked product is always available, which is the same rule the
 * POS applies when it refuses to block a sale at zero.
 */
function isInStock(p: { trackStock?: boolean; quantity?: number }, stockTrackingEnabled: boolean) {
  if (!productTracksStock(stockTrackingEnabled, p)) return true;
  return (p.quantity ?? 0) > 0;
}

function str(v: unknown): string | null {
  return typeof v === 'string' && v.trim() ? v.trim() : null;
}

function strList(v: unknown): string[] {
  return Array.isArray(v)
    ? (v as unknown[]).filter((s): s is string => typeof s === 'string' && !!s.trim())
    : [];
}

/**
 * Defaults live HERE, on read — never as a backfill.
 *
 * A store with no doc at all resolves to the same "off, nothing configured"
 * shape as one whose doc exists but predates a field, so the console renders
 * both identically and the gate treats both as hidden.
 */
export function toConfig(tenantId: string, d: Record<string, unknown> | undefined): MarketplaceConfig {
  const data = d ?? {};
  const lat = num(data.lat);
  const lng = num(data.lng);
  return {
    tenantId,
    isDiscoverable: data.isDiscoverable === true,
    area: str(data.area),
    city: str(data.city),
    region: str(data.region),
    // A lone coordinate is not a location — drop the half rather than pin the
    // vendor to the equator.
    lat: lat !== null && lng !== null ? lat : null,
    lng: lat !== null && lng !== null ? lng : null,
    deliveryRadiusKm: num(data.deliveryRadiusKm),
    serviceAreas: Array.isArray(data.serviceAreas)
      ? (data.serviceAreas as unknown[]).filter((s): s is string => typeof s === 'string' && !!s.trim())
      : [],
    prepTimeMins: num(data.prepTimeMins),
    deliveryFeePesewas: num(data.deliveryFeePesewas),
    minOrderPesewas: num(data.minOrderPesewas),
    rating: num(data.rating),
    hiddenProductIds: strList(data.hiddenProductIds),
    hiddenCategoryIds: strList(data.hiddenCategoryIds),
    updatedAt: (data.updatedAt as Timestamp | undefined)?.toDate?.() ?? null,
    updatedBy: str(data.updatedBy),
  };
}

/** Sanitize + clamp one editor patch. Only keys actually sent are touched. */
function buildPatch(input: MarketplaceConfigInput): Record<string, unknown> {
  const patch: Record<string, unknown> = {};
  const setStr = (key: keyof MarketplaceConfigInput, max: number) => {
    if (input[key] === undefined) return;
    const v = input[key];
    patch[key] = typeof v === 'string' && v.trim() ? v.trim().slice(0, max) : null;
  };
  const setNum = (
    key: keyof MarketplaceConfigInput,
    min: number,
    max: number,
    integer = true,
  ) => {
    if (input[key] === undefined) return;
    const v = input[key];
    if (v === null || v === '') {
      patch[key] = null;
      return;
    }
    if (typeof v !== 'number' || !Number.isFinite(v)) {
      throw new AppError(400, `${String(key)} must be a number`);
    }
    if (v < min || v > max) {
      throw new AppError(400, `${String(key)} must be between ${min} and ${max}`);
    }
    patch[key] = integer ? Math.round(v) : v;
  };

  if (input.isDiscoverable !== undefined) patch.isDiscoverable = input.isDiscoverable === true;
  setStr('area', 80);
  setStr('city', 80);
  setStr('region', 80);
  // Coordinates move together: sending one without the other would leave the
  // stored pair half-updated and put the vendor somewhere it is not.
  if (input.lat !== undefined || input.lng !== undefined) {
    const lat = input.lat ?? null;
    const lng = input.lng ?? null;
    if ((lat === null) !== (lng === null)) {
      throw new AppError(400, 'Give both a latitude and a longitude, or neither');
    }
    setNum('lat', -90, 90, false);
    setNum('lng', -180, 180, false);
  }
  setNum('deliveryRadiusKm', 0, 500, false);
  setNum('prepTimeMins', 0, 600);
  setNum('deliveryFeePesewas', 0, 10_000_00);
  setNum('minOrderPesewas', 0, 10_000_00);
  setNum('rating', 0, 5, false);
  if (input.serviceAreas !== undefined) {
    patch.serviceAreas = (input.serviceAreas ?? [])
      .filter((s) => typeof s === 'string' && s.trim())
      .map((s) => s.trim().toLowerCase().slice(0, 60))
      .slice(0, 40);
  }
  // The editor always sends the FULL list, so a shorter list is how something is
  // un-hidden and an omitted key leaves the hidden set alone — the same contract
  // as device-evidence photos, and the reason "show this again" needs no second
  // endpoint. Capped so one store's exclusions can never approach the 1MiB doc
  // limit; a store hiding 2000 items should not be on the marketplace at all.
  for (const key of ['hiddenProductIds', 'hiddenCategoryIds'] as const) {
    if (input[key] === undefined) continue;
    patch[key] = Array.from(
      new Set((input[key] ?? []).filter((s) => typeof s === 'string' && s.trim()).map((s) => s.trim())),
    ).slice(0, 2000);
  }
  return patch;
}

/** Tenant docs for a set of ids, minus anything that isn't a live store. */
async function liveTenantFacts(ids: string[]): Promise<Map<string, TenantFacts>> {
  const out = new Map<string, TenantFacts>();
  if (!ids.length) return out;
  // getAll has no documented cap but the request body does; chunk to stay well
  // inside it when the marketplace grows.
  for (let i = 0; i < ids.length; i += 200) {
    const chunk = ids.slice(i, i + 200);
    const docs = await appDb().getAll(...chunk.map((id) => appDb().collection('tenants').doc(id)));
    for (const doc of docs) {
      if (!doc.exists) continue;
      const data = doc.data() as Record<string, unknown>;
      if (isPlatformTenantData(data)) continue;
      const status = String(data.status ?? '');
      if (!LIVE_TENANT_STATUSES.has(status)) continue;
      out.set(doc.id, {
        id: doc.id,
        name: String(data.name ?? doc.id),
        slug: String(data.slug ?? doc.id),
        status,
      });
    }
  }
  return out;
}

export const marketplaceService = {
  /** One store's config. Never throws for "not configured" — that is OFF. */
  async getConfig(tenantId: string): Promise<MarketplaceConfig> {
    const doc = await configs().doc(tenantId).get();
    return toConfig(tenantId, doc.data() as Record<string, unknown> | undefined);
  },

  /** Configs for a page of stores, keyed by tenant id (missing = defaults). */
  async getConfigs(tenantIds: string[]): Promise<Map<string, MarketplaceConfig>> {
    const out = new Map<string, MarketplaceConfig>();
    for (const id of tenantIds) out.set(id, toConfig(id, undefined));
    if (!tenantIds.length) return out;
    for (let i = 0; i < tenantIds.length; i += 200) {
      const chunk = tenantIds.slice(i, i + 200);
      const docs = await appDb().getAll(...chunk.map((id) => configs().doc(id)));
      for (const doc of docs) {
        if (!doc.exists) continue;
        out.set(doc.id, toConfig(doc.id, doc.data() as Record<string, unknown>));
      }
    }
    return out;
  },

  /**
   * Write one store's listing. Merge-writes only the keys sent, so the console
   * can flip the toggle without resending — or clobbering — the listing fields.
   */
  async setConfig(
    tenantId: string,
    input: MarketplaceConfigInput,
    staffId: string,
  ): Promise<MarketplaceConfig> {
    const tenantDoc = await appDb().collection('tenants').doc(tenantId).get();
    if (!tenantDoc.exists) throw new AppError(404, 'Store not found');
    if (isPlatformTenantData(tenantDoc.data())) {
      // The platform's own tenant is not a shop and can never be a vendor.
      throw new AppError(404, 'Store not found');
    }
    const patch = buildPatch(input);
    if (!Object.keys(patch).length) return this.getConfig(tenantId);
    await configs()
      .doc(tenantId)
      .set(
        { ...patch, tenantId, updatedAt: FieldValue.serverTimestamp(), updatedBy: staffId },
        { merge: true },
      );
    return this.getConfig(tenantId);
  },

  /**
   * Every store, with its publish state — the console's Marketplace list.
   *
   * Deliberately lists ALL live stores, not just published ones: the section
   * exists to answer "who is NOT on the marketplace and should be?", which a
   * list of the published ones cannot. Suspended stores are left out because
   * the gate would reject them anyway; showing them would offer a toggle that
   * does nothing.
   */
  async listForConsole(): Promise<{
    stores: Array<{
      tenantId: string;
      name: string;
      slug: string;
      status: string;
      config: MarketplaceConfig;
      /** A published store with no coordinates is shown to everyone, including
       *  people it cannot deliver to — worth flagging in the list itself. */
      needsLocation: boolean;
    }>;
    publishedCount: number;
    storeCount: number;
  }> {
    const snap = await appDb().collection('tenants').get();
    const live = snap.docs.filter((d) => {
      const data = d.data() as Record<string, unknown>;
      return !isPlatformTenantData(data) && LIVE_TENANT_STATUSES.has(String(data.status ?? ''));
    });
    const cfgs = await this.getConfigs(live.map((d) => d.id));
    const stores = live
      .map((doc) => {
        const data = doc.data() as Record<string, unknown>;
        const config = cfgs.get(doc.id)!;
        return {
          tenantId: doc.id,
          name: String(data.name ?? doc.id),
          slug: String(data.slug ?? doc.id),
          status: String(data.status ?? ''),
          config,
          needsLocation: config.isDiscoverable && (config.lat === null || config.lng === null),
        };
      })
      .sort(
        (a, b) =>
          Number(b.config.isDiscoverable) - Number(a.config.isDiscoverable) ||
          a.name.localeCompare(b.name),
      );
    return {
      stores,
      publishedCount: stores.filter((s) => s.config.isDiscoverable).length,
      storeCount: stores.length,
    };
  },

  /** One store's listing plus the menu the per-item editor renders. */
  async consoleDetail(tenantId: string) {
    const tenantDoc = await appDb().collection('tenants').doc(tenantId).get();
    if (!tenantDoc.exists) throw new AppError(404, 'Store not found');
    const data = tenantDoc.data() as Record<string, unknown>;
    if (isPlatformTenantData(data)) throw new AppError(404, 'Store not found');

    const config = await this.getConfig(tenantId);
    const slug = String(data.slug ?? tenantId);
    const menu = await this.menuEditorForVendor(tenantId, slug, config);
    return {
      tenantId,
      name: String(data.name ?? tenantId),
      slug,
      status: String(data.status ?? ''),
      config,
      items: menu.items,
      categories: menu.categories,
    };
  },

  /** Flip the gate on many stores at once (the console's bulk action). */
  async bulkSetDiscoverable(
    tenantIds: string[],
    isDiscoverable: boolean,
    staffId: string,
  ): Promise<{ updated: number }> {
    const unique = Array.from(new Set(tenantIds.filter((id) => !!id)));
    if (!unique.length) return { updated: 0 };
    // Only real stores — a bulk action must not quietly mint a config doc for
    // the platform tenant or for an id that no longer exists.
    const facts = await liveTenantFacts(unique);
    const targets = unique.filter((id) => facts.has(id));
    for (let i = 0; i < targets.length; i += 400) {
      const batch = appDb().batch();
      for (const id of targets.slice(i, i + 400)) {
        batch.set(
          configs().doc(id),
          {
            tenantId: id,
            isDiscoverable,
            updatedAt: FieldValue.serverTimestamp(),
            updatedBy: staffId,
          },
          { merge: true },
        );
      }
      await batch.commit();
    }
    return { updated: targets.length };
  },

  /**
   * THE GATE. Every store Asetena may see right now, with its listing.
   *
   * Two conditions, both required: the staff flag is on AND the tenant is a
   * live store (ACTIVE/TRIAL, not the platform tenant). Suspending a store
   * therefore removes it from WhatsApp immediately, with no second switch to
   * remember.
   */
  async listDiscoverable(): Promise<Array<{ tenant: TenantFacts; config: MarketplaceConfig }>> {
    const snap = await configs().where('isDiscoverable', '==', true).get();
    if (snap.empty) return [];
    const ids = snap.docs.map((d) => d.id);
    const facts = await liveTenantFacts(ids);
    const out: Array<{ tenant: TenantFacts; config: MarketplaceConfig }> = [];
    for (const doc of snap.docs) {
      const tenant = facts.get(doc.id);
      if (!tenant) continue;
      out.push({ tenant, config: toConfig(doc.id, doc.data() as Record<string, unknown>) });
    }
    out.sort((a, b) => a.tenant.name.localeCompare(b.tenant.name));
    return out;
  },

  /**
   * One discoverable store, or null. Same two conditions as `listDiscoverable`,
   * but two document reads instead of a collection query — the vendor-scoped
   * tools know which store they want and must not pay for the whole marketplace
   * to find out, with an 8-second budget and a customer waiting.
   */
  async getDiscoverableVendor(
    vendorId: string,
  ): Promise<{ tenant: TenantFacts; config: MarketplaceConfig } | null> {
    let tenantId = vendorId;
    let tenantDoc = await appDb().collection('tenants').doc(vendorId).get();

    // ACCEPT THE SLUG AS WELL AS THE DOC ID.
    //
    // We publish `id` and `slug` side by side (list_vendors, and the older
    // /api/public/tenants directory), the ids are ours to choose, and a partner
    // that keyed on the readable one is being reasonable. Refusing it produces
    // "that vendor is not taking orders right now" for a vendor that plainly
    // IS — a dead end that costs a real customer their dinner. Doc id first, so
    // a slug can never shadow an id.
    if (!tenantDoc.exists) {
      const bySlug = await appDb()
        .collection('tenants')
        .where('slug', '==', vendorId)
        .limit(1)
        .get();
      if (bySlug.empty) return null;
      tenantDoc = bySlug.docs[0];
      tenantId = tenantDoc.id;
    }

    const data = tenantDoc.data() as Record<string, unknown>;
    if (isPlatformTenantData(data)) return null;
    const status = String(data.status ?? '');
    if (!LIVE_TENANT_STATUSES.has(status)) return null;

    const cfgDoc = await configs().doc(tenantId).get();
    const config = toConfig(tenantId, cfgDoc.data() as Record<string, unknown> | undefined);
    if (!config.isDiscoverable) return null;

    return {
      tenant: {
        id: tenantId,
        name: String(data.name ?? tenantId),
        slug: String(data.slug ?? tenantId),
        status,
      },
      config,
    };
  },

  /** Just the ids — for callers that only need to filter a list they hold. */
  async listDiscoverableIds(): Promise<Set<string>> {
    const rows = await this.listDiscoverable();
    return new Set(rows.map((r) => r.tenant.id));
  },

  /**
   * Can Asetena act on THIS store? Asked on every vendor-scoped tool call, so
   * a store switched off mid-conversation stops taking orders at once rather
   * than at the next `list_vendors`.
   */
  async isDiscoverable(tenantId: string): Promise<boolean> {
    return (await this.getDiscoverableVendor(tenantId)) !== null;
  },

  /**
   * One store's marketplace menu.
   *
   * Built from `listPublicVisibleProducts` — the SAME predicate the storefront
   * menu uses — so an item the shop has already made invisible to the public
   * (inactive, gift-only, private-only, an un-entitled buckets category) can
   * never reach WhatsApp. The marketplace's own `hiddenProductIds` /
   * `hiddenCategoryIds` are then subtracted on top, and that subtraction is the
   * one every other path defers to (`resolveOrderableItems` below), so hiding
   * an item removes it from search AND from ordering in a single place.
   *
   * Runs inside `tenantStorage.run` because everything it calls resolves the
   * tenant from AsyncLocalStorage; the MCP has no request-scoped tenant of its
   * own. `getBranchId()` falls back to 'main', which is what the public
   * storefront does too.
   */
  async menuForVendor(
    tenantId: string,
    tenantSlug: string,
    opts: { config?: MarketplaceConfig; limit?: number } = {},
  ): Promise<{ items: VendorMenuItem[]; truncated: boolean }> {
    const all = await this.menuEditorForVendor(tenantId, tenantSlug, opts.config);
    const limit = opts.limit ?? 100;
    const orderable = all.items.filter((i) => !i.isHidden);
    return {
      items: orderable.slice(0, limit).map(({ isHidden, categoryId, ...item }) => item),
      truncated: orderable.length > limit,
    };
  },

  /**
   * The same menu with the hidden items still IN it, each flagged.
   *
   * This is what the console's per-item editor renders: staff need to see what
   * they have taken off the marketplace in order to put it back, and they need
   * it in the same order and with the same names Asetena would show. Everything
   * customer-facing goes through `menuForVendor` above, which drops the flagged
   * rows — the two can never disagree because there is one query.
   */
  async menuEditorForVendor(
    tenantId: string,
    tenantSlug: string,
    knownConfig?: MarketplaceConfig,
  ): Promise<{
    items: Array<VendorMenuItem & { isHidden: boolean; categoryId: string | null }>;
    categories: Array<{ id: string; name: string; isHidden: boolean; itemCount: number }>;
  }> {
    const config = knownConfig ?? (await this.getConfig(tenantId));

    return tenantStorage.run({ tenantId, tenantSlug }, async () => {
      const settings = (await settingsService.get()) as {
        publicShowBuckets?: boolean;
        stockTrackingEnabled?: boolean;
      };
      const stockTrackingEnabled = settings.stockTrackingEnabled !== false;
      const features = await featureService.resolveFeaturesForTenant(tenantId);
      const includeBuckets =
        (features['soup_buckets'] ?? false) && settings.publicShowBuckets === true;

      const { categories, products } = await listPublicVisibleProducts({ includeBuckets });
      const categoryNameById = new Map(categories.map((c) => [c.id, c.name]));
      const hiddenProducts = new Set(config.hiddenProductIds);
      const hiddenCategories = new Set(config.hiddenCategoryIds);

      const items = products.map((p) => {
        const categoryName = p.categoryId ? categoryNameById.get(p.categoryId) ?? null : null;
        return {
          id: marketplaceItemId(tenantId, p.id),
          name: p.name,
          ...(p.description ? { description: p.description.slice(0, 300) } : {}),
          // GHS cents ARE pesewas — the integer is already correct, so nothing
          // is multiplied, divided or rounded on the way out.
          pricePesewas: toPesewas(p.sellingPrice),
          isAvailable: isInStock(p, stockTrackingEnabled),
          dishTags: dishTagsFor(p.name, categoryName, p.description),
          // Only a publicly reachable URL is worth sending: Asetena and WhatsApp
          // both fetch it server-side, so a signed/expiring link is no image at
          // all. Omit the field rather than send a placeholder.
          ...(p.image && /^https?:\/\//i.test(p.image) ? { imageUrl: p.image } : {}),
          ...(categoryName ? { categoryName } : {}),
          // Hiding a CATEGORY hides its items — the row shows as hidden even
          // when it was never named individually, because that is what Asetena
          // will actually do with it.
          isHidden:
            hiddenProducts.has(p.id) || !!(p.categoryId && hiddenCategories.has(p.categoryId)),
          categoryId: p.categoryId ?? null,
        };
      });

      const itemCountByCategory = new Map<string, number>();
      for (const p of products) {
        if (!p.categoryId) continue;
        itemCountByCategory.set(p.categoryId, (itemCountByCategory.get(p.categoryId) ?? 0) + 1);
      }

      return {
        items,
        // Only categories that actually carry a marketplace-visible item: an
        // empty one is not something to make a decision about.
        categories: categories
          .filter((c) => (itemCountByCategory.get(c.id) ?? 0) > 0)
          .map((c) => ({
            id: c.id,
            name: c.name,
            isHidden: hiddenCategories.has(c.id),
            itemCount: itemCountByCategory.get(c.id) ?? 0,
          })),
      };
    });
  },

  /**
   * Resolve the items of an incoming order to real, orderable products.
   *
   * The gate that makes per-item protection mean something: a hidden — or
   * inactive, or private-only — item is rejected here even when the caller
   * quotes its id directly. Returns the product ids for the order, plus a
   * customer-facing sentence naming what could not be sold (null when all is
   * well). Deliberately NOT a discriminated union: this repo compiles with
   * `strictNullChecks: false`, where narrowing on an `ok` flag silently does
   * nothing and every field access has to be cast.
   */
  async resolveOrderableItems(
    tenantId: string,
    tenantSlug: string,
    itemIds: string[],
  ): Promise<{ error: string | null; productIds: Map<string, string> }> {
    const menu = await this.menuForVendor(tenantId, tenantSlug, { limit: 5000 });
    const byId = new Map(menu.items.map((i) => [i.id, i]));
    const productIds = new Map<string, string>();
    const missing: string[] = [];
    for (const raw of itemIds) {
      // Every shape a caller might reasonably send for the same dish:
      //   {tenantId}:{productId}  — what we publish
      //   {slug}:{productId}      — same, keyed on the readable vendor id
      //   {productId}             — the bare half, echoed back
      // An order is too expensive to lose to a formatting preference.
      const bare = parseMarketplaceItemId(raw)?.productId ?? raw;
      const candidate = [raw, marketplaceItemId(tenantId, raw), marketplaceItemId(tenantId, bare)].find(
        (c) => byId.has(c),
      );
      if (!candidate) {
        missing.push(raw);
        continue;
      }
      const parsed = parseMarketplaceItemId(candidate);
      if (parsed) productIds.set(raw, parsed.productId);
    }
    if (missing.length) {
      return {
        productIds,
        error:
          `This vendor is not selling ${missing.length === 1 ? 'one of those items' : 'some of those items'} ` +
          `right now (${missing.slice(0, 3).join(', ')}). Fetch the menu again and re-check what is available.`,
      };
    }
    return { productIds, error: null };
  },

  /** The §3 `vendors` projection for one discoverable store. */
  toVendorSummary(tenant: TenantFacts, config: MarketplaceConfig, displayName?: string): VendorSummary {
    return {
      id: tenant.id,
      name: displayName || tenant.name,
      area: config.area,
      city: config.city,
      region: config.region,
      location: config.lat !== null && config.lng !== null ? { lat: config.lat, lng: config.lng } : null,
      ...(config.deliveryRadiusKm !== null ? { deliveryRadiusKm: config.deliveryRadiusKm } : {}),
      ...(config.serviceAreas.length ? { serviceAreas: config.serviceAreas } : {}),
      // Everything this call returns is discoverable by construction; the flag
      // exists because Asetena's schema has it, and it is the vendor's own
      // "taking orders" state, not our staff toggle.
      isActive: true,
      ...(config.rating !== null ? { rating: config.rating } : {}),
      prepTimeMins: config.prepTimeMins,
      // Money is an integer number of pesewas, never null: Asetena adds these to
      // an order total, and `null + 13000` is not a number a customer should see.
      deliveryFeePesewas: config.deliveryFeePesewas ?? 0,
      minOrderPesewas: config.minOrderPesewas ?? 0,
    };
  },
};

export type { TenantFacts };
