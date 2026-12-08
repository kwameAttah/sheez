import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { financeCategoryService } from './finance-category.service.js';
import { mediaService } from './media.service.js';
import { smsConfigService } from './sms-config.service.js';
import { AppError } from '../middleware/errorHandler.js';

export interface ReceiptConfigDoc {
  enabled?: boolean;
  paperType?: 'THERMAL_58' | 'THERMAL_80' | 'A4';
  fontScale?: 'SMALL' | 'MEDIUM' | 'LARGE' | 'XLARGE' | 'XXLARGE';
  showItemSku?: boolean;
  sideMarginMm?: number;
  sections?: { key: string; enabled: boolean }[];
}

export type ReceiptTemplatesDoc = Partial<
  Record<'CUSTOMER' | 'CASHIER' | 'KITCHEN', ReceiptConfigDoc>
>;

// ── Public storefront online-ordering config ────────────────────────────────
// How an incoming public order is routed to a branch when multi-branch is on.
//   PICKER   → the storefront shows a location dropdown at checkout (default).
//   PER_LINK → the branch is encoded in the URL (/order/{slug}/{branchCode}); a
//              bare /order/{slug} falls back to the picker.
export type PublicOrderBranchMode = 'PICKER' | 'PER_LINK';

export type PublicOrderFieldKey = 'name' | 'phone' | 'email' | 'address' | 'notes';

export interface PublicOrderFieldConfig {
  enabled: boolean;
  required: boolean;
}

export type PublicOrderFieldsConfig = Record<PublicOrderFieldKey, PublicOrderFieldConfig>;

// Default public-order form config — preserves the historical storefront
// behaviour (name + phone required, address required only for delivery, no
// email) so existing tenants are unaffected until an admin changes it. Email is
// hidden by default. `address.required` means "required even for pickup/dine-in";
// delivery still requires an address while the field is shown (enforced in the
// order handler, not here).
export const DEFAULT_PUBLIC_ORDER_FIELDS: PublicOrderFieldsConfig = {
  name: { enabled: true, required: true },
  phone: { enabled: true, required: true },
  email: { enabled: false, required: false },
  address: { enabled: true, required: false },
  notes: { enabled: true, required: false },
};

export const DEFAULT_PUBLIC_ORDER_BRANCH_MODE: PublicOrderBranchMode = 'PICKER';

// ── Kitchen ingredient deduction ─────────────────────────────────────────────
// How sales consume kitchen inventory.
//   OFF         → sales never touch kitchen batches/ingredients (historical
//                 behaviour; default).
//   PREPARATION → each sold portion is drawn FIFO from the product's ACTIVE
//                 preparation batches (the batch itself deducted raw ingredients
//                 when it was cooked).
//   FRACTIONAL  → each sold portion deducts its recipe's ingredient quantities
//                 (scaled by recipe yield) straight from kitchen_ingredient_stock,
//                 with no cook-a-batch step. The direct "sell a meal → its
//                 ingredients leave stock" model.
export type IngredientDeductionMode = 'OFF' | 'PREPARATION' | 'FRACTIONAL';

/**
 * The fulfilment types the storefront offers. **Always all three** — nothing hides
 * one — so every one of them must independently keep a usable payment method, or a
 * customer picks it and finds no way to check out.
 */
export type StorefrontFulfillment = 'DELIVERY' | 'PICKUP' | 'DINE_IN';
export const STOREFRONT_FULFILLMENTS: StorefrontFulfillment[] = [
  'DELIVERY',
  'PICKUP',
  'DINE_IN',
];

/**
 * Which payment modes one fulfilment type accepts. `payLater` is the cash /
 * mobile-money-on-collection option the checkout labels "Pay on delivery" /
 * "Pay on pickup" / "Pay at the counter" depending on the type.
 */
export interface FulfillmentPaymentRule {
  online: boolean;
  payLater: boolean;
}

/**
 * Per-fulfilment payment modes. Optional on disk: a settings/store doc written before
 * this field existed has no entry, every entry defaults to ENABLED, and the config
 * therefore collapses to the two master switches applied to all three types — exactly
 * the old behaviour. This is what makes the field safe to add without a migration.
 *
 * It exists because one global `payOnDeliveryEnabled` could not express the thing shops
 * actually want: require prepayment for DELIVERY (you can't chase a customer who never
 * opens the door) while still letting a dine-in customer standing at the counter hand
 * over cash.
 */
export type StorefrontPaymentsConfig = Record<StorefrontFulfillment, FulfillmentPaymentRule>;

/**
 * The shape a CALLER may send. Deliberately looser than the stored one: any entry may be
 * missing and means "enabled" (same default as a legacy doc), and update() normalises it
 * to a full matrix before writing. Being permissive here is also what keeps this
 * assignable from zod's inferred type under this repo's tsconfig.
 */
export type StorefrontPaymentsInput = Partial<
  Record<StorefrontFulfillment, Partial<FulfillmentPaymentRule>>
>;

/**
 * Which fulfilment types the storefront currently OFFERS. A separate concern from
 * StorefrontPaymentsConfig (how each type is paid for): this decides whether a type
 * appears at checkout at all. Optional on disk and absent entry = OFFERED, so a doc
 * written before this field existed offers all three — the historical always-on
 * behaviour — with no migration. At least one must stay on (enforced in update()).
 *
 * Deliberately independent of the payment matrix and saved via a different route
 * (PUT /api/settings, not /api/payment-settings), so turning an order type off never
 * touches the money-path invariant that keeps every OFFERED type payable.
 */
export type StorefrontOrderTypesConfig = Record<StorefrontFulfillment, boolean>;

/** The shape a CALLER may send — any entry may be missing and means "offered". */
export type StorefrontOrderTypesInput = Partial<Record<StorefrontFulfillment, boolean>>;

export interface UpdateSettingsInput {
  name?: string;
  address?: string;
  phone?: string;
  email?: string;
  /** Media URL, or null to clear it. */
  logo?: string | null;
  // Tenant brand colour for the public storefront (hex, e.g. '#EE8420'). Null =
  // fall back to the storefront's default terracotta.
  primaryColor?: string | null;
  // Public URL of a media-library image shown full-bleed (behind a readability
  // scrim) on the storefront + pre-order landing pages. Null = flat default look.
  storefrontBackgroundUrl?: string | null;
  currency?: string;
  currencySymbol?: string;
  taxRate?: number;
  taxEnabled?: boolean;
  receiptHeader?: string;
  receiptFooter?: string;
  wifiName?: string;
  wifiPassword?: string;
  showLogoOnReceipt?: boolean;
  receiptTemplates?: ReceiptTemplatesDoc;
  posShowOrderType?: boolean;
  posDefaultOrderType?: 'DINE_IN' | 'TAKE_AWAY' | 'DELIVERY';
  posShowTableSelect?: boolean;
  posShowKitchenNotes?: boolean;
  posShowCustomer?: boolean;
  posShowPaymentMethod?: boolean;
  posDefaultPayment?: 'CASH' | 'CARD' | 'MOBILE_MONEY';
  posShowSplitPayment?: boolean;
  posShowCoupon?: boolean;
  posShowSmsReceipt?: boolean;
  posPrintReceipt?: boolean;
  offlineModeEnabled?: boolean;
  financeModuleEnabled?: boolean;
  posOnlineOrderSound?: boolean;
  posOnlineOrderSoundName?: string;
  posOnlineOrderAlertStyle?: PosOnlineOrderAlertStyle;
  posOnlineOrderReminders?: boolean;
  posGroupedMenu?: boolean;
  posItemStyle?: PosItemStyle;
  posCategoryStyle?: PosCategoryStyle;
  posTextSize?: PosTextSize;
  posImageSize?: PosImageSize;
  kitchenRecipesEnabled?: boolean;
  modifiersEnabled?: boolean;
  stockTrackingEnabled?: boolean;
  ingredientDeductionMode?: IngredientDeductionMode;
  customerDisplayEnabled?: boolean;
  orderSmsEnabled?: boolean;
  deliveryStatusSmsEnabled?: boolean;
  /**
   * Master switches. DERIVED from `storefrontPayments` when that is supplied (see
   * update()), so the two can never disagree. They stay on the doc because gift orders
   * and the pre-order flow read them, and because legacy clients still send them.
   */
  onlinePayEnabled?: boolean;
  /** Online-payment processing fee (%) added to the customer's charge. 0 = none. */
  onlineProcessingFeePercent?: number;
  /** Accept pay-on-delivery / collection (cash) on the storefront. Default true. */
  payOnDeliveryEnabled?: boolean;
  /** Per-fulfilment payment modes. Absent entries default to enabled; update() fills
   *  them in and writes the full matrix. */
  storefrontPayments?: StorefrontPaymentsInput;
  /** Which fulfilment types the storefront offers. Absent entries default to offered;
   *  update() fills them in and writes the full record. At least one must stay on. */
  storefrontOrderTypes?: StorefrontOrderTypesInput;
  publicShowOrdering?: boolean;
  publicShowFeedback?: boolean;
  publicShowGift?: boolean;
  publicShowBuckets?: boolean;
  publicShowWelcome?: boolean;
  publicOrderBranchMode?: PublicOrderBranchMode;
  publicOrderFields?: PublicOrderFieldsConfig;
  // Force a password reset every N days for all users of the tenant (0 = never).
  passwordExpiryDays?: number;
}

interface SettingsDoc {
  name: string;
  address: string | null;
  phone: string | null;
  email: string | null;
  logo: string | null;
  primaryColor: string | null;
  storefrontBackgroundUrl: string | null;
  currency: string;
  currencySymbol: string;
  taxRate: number; // percentage with 2 decimals — stored as a number for compat with existing routes
  taxEnabled: boolean;
  receiptHeader: string | null;
  receiptFooter: string | null;
  wifiName: string | null;
  wifiPassword: string | null;
  showLogoOnReceipt: boolean;
  receiptTemplates: ReceiptTemplatesDoc | null;
  posShowOrderType: boolean;
  posDefaultOrderType: 'DINE_IN' | 'TAKE_AWAY' | 'DELIVERY';
  posShowTableSelect: boolean;
  posShowKitchenNotes: boolean;
  posShowCustomer: boolean;
  posShowPaymentMethod: boolean;
  posDefaultPayment: 'CASH' | 'CARD' | 'MOBILE_MONEY';
  posShowSplitPayment: boolean;
  posShowSmsReceipt: boolean;
  posPrintReceipt: boolean;
  posShowSalesTotal: boolean;
  // Show money totals on the register open/close sheets. Default true; when off,
  // the close sheet hides opening cash, sales this session, and expected/variance.
  posShowSessionCloseTotal: boolean;
  // Admin master switch: POS + Sales keep working offline (cached data + queued
  // sales/voids that auto-sync on reconnect). Default off.
  offlineModeEnabled: boolean;
  // Admin master switch for the Expenses (finance) module. Menu-visibility only:
  // the finance endpoints stay mounted and permission-gated regardless. First
  // enable seeds the starter finance categories. Default off.
  financeModuleEnabled: boolean;
  // Loud looping alert in the POS when a new online order arrives.
  posOnlineOrderSound: boolean;
  // Bundled alert tone key (see the Flutter sound catalog).
  posOnlineOrderSoundName: string;
  // How the POS shows a new online order: a BANNER across the top (what every
  // till did before this existed) or a POPUP that covers the screen until a
  // cashier answers it. Optional and NOT in DEFAULTS: absent means BANNER.
  posOnlineOrderAlertStyle?: PosOnlineOrderAlertStyle;
  // Keep ringing (every 2 min) while an order nobody has accepted is waiting.
  // Optional and NOT in DEFAULTS: absent means ON (the app's default) — an
  // order that was missed once must not stay missed.
  posOnlineOrderReminders?: boolean;
  // When true (and the tenant assigns category groups), the POS shows a
  // drill-down "main menu" of groups instead of a single flat category list.
  posGroupedMenu: boolean;
  // How the till's selling screen LOOKS (Settings → POS design). All four are
  // optional on disk and deliberately NOT in DEFAULTS: absent means the till
  // looks exactly as it always did (photo cards, category chips, normal text,
  // normal photos), so no store needs a backfill. Only the look changes — cart,
  // checkout, prices and stock never read these.
  posItemStyle?: PosItemStyle;
  posCategoryStyle?: PosCategoryStyle;
  posTextSize?: PosTextSize;
  posImageSize?: PosImageSize;
  kitchenRecipesEnabled: boolean;
  modifiersEnabled: boolean;
  // Master switch for inventory tracking. When false, sales/settle/delivery never
  // change product stock, low-stock alerts are suppressed, and the POS never blocks
  // selling at 0. Per-product `trackStock` can opt individual items out while this is
  // on. Default true (existing behaviour).
  stockTrackingEnabled: boolean;
  // How sales consume kitchen batches/ingredients (see IngredientDeductionMode).
  // Default OFF — kitchen inventory stays a manual tool until an admin opts in.
  ingredientDeductionMode: IngredientDeductionMode;
  // Customer-facing secondary display on dual-screen POS terminals (native build).
  customerDisplayEnabled: boolean;
  orderSmsEnabled: boolean;
  // Notify the customer by SMS when their delivery is dispatched / delivered.
  deliveryStatusSmsEnabled: boolean;
  onlinePayEnabled: boolean;
  onlineProcessingFeePercent: number;
  // Accept pay-on-delivery / collection (cash / mobile money paid on collection) on
  // the public storefront. Default true — the historical always-on behaviour. At
  // least one of this and `onlinePayEnabled` must stay on (enforced in update()).
  payOnDeliveryEnabled: boolean;
  // Per-fulfilment refinement of the two switches above. OPTIONAL on disk: a doc
  // written before this existed has no entry, every entry defaults to enabled, and the
  // config collapses to the masters applied to all three types — the old behaviour.
  // Read it through getStorefrontPayments(), never raw.
  storefrontPayments?: StorefrontPaymentsConfig;
  // Which fulfilment types the storefront offers. OPTIONAL on disk: a doc written before
  // this existed has no entry, every type defaults to offered, and the storefront shows
  // all three — the old behaviour. Read it through getStorefrontOrderTypes(), never raw.
  storefrontOrderTypes?: StorefrontOrderTypesConfig;
  publicShowOrdering: boolean;
  publicShowFeedback: boolean;
  publicShowGift: boolean;
  // Show the "buckets" menu section on the public storefront. Gated additionally
  // by the soup_buckets platform entitlement (see public.routes /menu). Opt-in.
  publicShowBuckets: boolean;
  // The storefront's welcome screen. Absent = shown (every store had one before
  // this existed); false = the store opens straight on its menu. Read `!== false`.
  publicShowWelcome?: boolean;
  // Public storefront online-ordering config (optional on disk: tenants whose
  // settings/store doc predates these keys read defaults via getStorefrontConfig).
  publicOrderBranchMode?: PublicOrderBranchMode;
  publicOrderFields?: PublicOrderFieldsConfig;
  // Password lifetime in days: once a user's password is older than this, every
  // request is blocked (403 PASSWORD_EXPIRED) until they reset it. 0 = disabled.
  // Optional on disk — tenants whose settings/store doc predates the key read 0
  // via getPasswordExpiryDays().
  passwordExpiryDays?: number;
  updatedAt: Timestamp;
}

const DEFAULTS: Omit<SettingsDoc, 'updatedAt'> = {
  name: 'My Food Store',
  address: null,
  phone: null,
  email: null,
  logo: null,
  primaryColor: null,
  storefrontBackgroundUrl: null,
  currency: 'KES',
  currencySymbol: 'KSh',
  taxRate: 0,
  taxEnabled: false,
  receiptHeader: null,
  receiptFooter: null,
  wifiName: null,
  wifiPassword: null,
  showLogoOnReceipt: true,
  receiptTemplates: null,
  posShowOrderType: true,
  posDefaultOrderType: 'DINE_IN',
  posShowTableSelect: true,
  posShowKitchenNotes: true,
  posShowCustomer: true,
  posShowPaymentMethod: true,
  posDefaultPayment: 'CASH',
  posShowSplitPayment: true,
  posShowSmsReceipt: true,
  posPrintReceipt: true,
  posShowSalesTotal: true,
  posShowSessionCloseTotal: true,
  offlineModeEnabled: false,
  financeModuleEnabled: false,
  posOnlineOrderSound: true,
  posOnlineOrderSoundName: 'classic',
  posGroupedMenu: false,
  kitchenRecipesEnabled: true,
  modifiersEnabled: false,
  stockTrackingEnabled: true,
  ingredientDeductionMode: 'OFF',
  customerDisplayEnabled: false,
  orderSmsEnabled: false,
  deliveryStatusSmsEnabled: false,
  onlinePayEnabled: false,
  onlineProcessingFeePercent: 0,
  payOnDeliveryEnabled: true,
  storefrontOrderTypes: { DELIVERY: true, PICKUP: true, DINE_IN: true },
  publicShowOrdering: true,
  // Feedback + gift packages are opt-in: a tenant must turn them on in the
  // storefront options before customers see them.
  publicShowFeedback: false,
  publicShowGift: false,
  publicShowBuckets: false,
  publicOrderBranchMode: DEFAULT_PUBLIC_ORDER_BRANCH_MODE,
  publicOrderFields: DEFAULT_PUBLIC_ORDER_FIELDS,
  passwordExpiryDays: 0,
};

// POS design (the look of the till's selling screen). The first value of each
// list is what a store with nothing saved gets.
export const POS_ITEM_STYLES = ['CARDS', 'TILES'] as const;
export type PosItemStyle = (typeof POS_ITEM_STYLES)[number];
export const POS_CATEGORY_STYLES = ['CHIPS', 'CARDS'] as const;
export type PosCategoryStyle = (typeof POS_CATEGORY_STYLES)[number];
export const POS_TEXT_SIZES = ['NORMAL', 'SMALL', 'LARGE', 'XLARGE'] as const;
export type PosTextSize = (typeof POS_TEXT_SIZES)[number];
export const POS_IMAGE_SIZES = ['NORMAL', 'SMALL', 'NONE'] as const;
export type PosImageSize = (typeof POS_IMAGE_SIZES)[number];
// How the till shows a new online order. The first value is the default.
export const POS_ONLINE_ORDER_ALERT_STYLES = ['BANNER', 'POPUP'] as const;
export type PosOnlineOrderAlertStyle = (typeof POS_ONLINE_ORDER_ALERT_STYLES)[number];

function settingsRef() {
  return getTenantRoot().collection('settings').doc('store');
}

function toDto(data: SettingsDoc) {
  return {
    id: 'store',
    ...data,
    updatedAt: data.updatedAt.toDate(),
  };
}

/**
 * Fill a possibly-partial matrix into a complete one. Every absent entry means ENABLED —
 * the same default a legacy doc gets — so what lands on disk always says exactly what it
 * means, and nothing downstream has to re-guess a missing key.
 */
export function normalizeStorefrontPayments(
  per: StorefrontPaymentsInput | undefined
): StorefrontPaymentsConfig {
  const rule = (t: StorefrontFulfillment): FulfillmentPaymentRule => ({
    online: per?.[t]?.online ?? true,
    payLater: per?.[t]?.payLater ?? true,
  });
  return { DELIVERY: rule('DELIVERY'), PICKUP: rule('PICKUP'), DINE_IN: rule('DINE_IN') };
}

/**
 * Fill a possibly-partial order-types record into a complete one. Every absent entry means
 * OFFERED — the same default a legacy doc gets — so what lands on disk always says exactly
 * what it means. Doubles as the resolver on read: a raw stored value (partial, or absent
 * entirely) becomes the full {DELIVERY,PICKUP,DINE_IN} record with the right defaults.
 */
export function normalizeStorefrontOrderTypes(
  per: StorefrontOrderTypesInput | undefined
): StorefrontOrderTypesConfig {
  const on = (t: StorefrontFulfillment): boolean => per?.[t] ?? true;
  return { DELIVERY: on('DELIVERY'), PICKUP: on('PICKUP'), DINE_IN: on('DINE_IN') };
}

/**
 * Fold the master switches into the per-type matrix to get what a customer can ACTUALLY
 * pay with. A type is payable by a method only if both the master and its own entry allow
 * it, so a master switched off still kills that method everywhere — which is exactly what
 * makes a settings/store doc with no `storefrontPayments` behave as it always did.
 *
 * Shared by getStorefrontPayments() (reads the stored doc) and update() (evaluates the
 * config a save is ABOUT to produce) — one function, so the check and the behaviour can
 * never drift apart.
 */
function resolveStorefrontPayments(
  onlinePayEnabled: boolean | undefined,
  payOnDeliveryEnabled: boolean | undefined,
  per: StorefrontPaymentsInput | undefined
): StorefrontPaymentsConfig {
  const masterOnline = onlinePayEnabled === true;
  // `!== false` on purpose: legacy docs have no key and must read as ENABLED.
  const masterPayLater = payOnDeliveryEnabled !== false;
  const matrix = normalizeStorefrontPayments(per);
  const rule = (t: StorefrontFulfillment): FulfillmentPaymentRule => ({
    online: masterOnline && matrix[t].online,
    payLater: masterPayLater && matrix[t].payLater,
  });
  return { DELIVERY: rule('DELIVERY'), PICKUP: rule('PICKUP'), DINE_IN: rule('DINE_IN') };
}

/** Customer-facing name for a fulfilment type, for error copy. */
const FULFILLMENT_LABEL: Record<StorefrontFulfillment, string> = {
  DELIVERY: 'Delivery',
  PICKUP: 'Pickup',
  DINE_IN: 'Dine-in',
};

export const settingsService = {
  async get() {
    const ref = settingsRef();
    const snap = await ref.get();
    if (!snap.exists) {
      const seed = { ...DEFAULTS, updatedAt: FieldValue.serverTimestamp() };
      await ref.set(seed);
      const created = await ref.get();
      return toDto(created.data() as SettingsDoc);
    }
    return toDto(snap.data() as SettingsDoc);
  },

  /**
   * The tenant-wide stock-tracking master switch. Defaults to `true` for tenants
   * whose settings/store doc predates the field, so behaviour is unchanged until a
   * tenant explicitly turns tracking off. Read this in stock paths that don't
   * already load the full settings doc.
   */
  async isStockTrackingEnabled(): Promise<boolean> {
    const s = (await this.get()) as unknown as { stockTrackingEnabled?: boolean };
    return s.stockTrackingEnabled !== false;
  },

  /**
   * How sales consume kitchen inventory. Defaults to 'OFF' for tenants whose
   * settings/store doc predates the field — kitchen batches are untouched by
   * sales until an admin explicitly opts in. Read by the consumption engine on
   * every sale, so it must never throw for a legacy doc.
   */
  async getIngredientDeductionMode(): Promise<IngredientDeductionMode> {
    const s = (await this.get()) as unknown as {
      ingredientDeductionMode?: IngredientDeductionMode;
    };
    const m = s.ingredientDeductionMode;
    return m === 'PREPARATION' || m === 'FRACTIONAL' ? m : 'OFF';
  },

  /**
   * The effective public-order form config, with defaults filled in for tenants
   * whose settings/store doc predates these fields. Use this everywhere the
   * storefront form config is needed (public config endpoint + order validation)
   * so a missing/partial doc never drops a field or the branch mode.
   */
  async getStorefrontConfig(): Promise<{
    branchMode: PublicOrderBranchMode;
    fields: PublicOrderFieldsConfig;
  }> {
    const s = (await this.get()) as unknown as {
      publicOrderBranchMode?: PublicOrderBranchMode;
      publicOrderFields?: Partial<PublicOrderFieldsConfig>;
    };
    const stored = s.publicOrderFields ?? {};
    const fields = {} as PublicOrderFieldsConfig;
    for (const key of Object.keys(DEFAULT_PUBLIC_ORDER_FIELDS) as PublicOrderFieldKey[]) {
      fields[key] = { ...DEFAULT_PUBLIC_ORDER_FIELDS[key], ...(stored[key] ?? {}) };
    }
    return {
      branchMode: s.publicOrderBranchMode ?? DEFAULT_PUBLIC_ORDER_BRANCH_MODE,
      fields,
    };
  },

  /**
   * The tenant-wide password lifetime in days (0 = expiry disabled). Defaults to
   * 0 for tenants whose settings/store doc predates the field, so no user is ever
   * locked out until an admin opts in. Read on every authenticated request by the
   * password-expiry guard, so it must never throw for a legacy doc.
   */
  async getPasswordExpiryDays(): Promise<number> {
    const s = (await this.get()) as unknown as { passwordExpiryDays?: number };
    const n = Number(s.passwordExpiryDays);
    return Number.isFinite(n) && n > 0 ? Math.floor(n) : 0;
  },

  /**
   * Which payment modes each fulfilment type accepts, with the master switches folded
   * in. The ONLY correct way to read this — never touch `storefrontPayments` raw, or a
   * legacy doc resolves to "nothing enabled" instead of "everything enabled".
   *
   * Deliberately does NOT consider whether Paystack keys resolve. This answers "what
   * does the shop intend", not "can the gateway take money right now" — a caller that
   * needs the latter (e.g. /branding) must AND in `getOrderPaystackKeys().ready`.
   * Keeping the two separate is what lets update() tell a shop its online-only config
   * would take no payments at all, rather than silently reporting cash as unavailable.
   */
  async getStorefrontPayments(): Promise<StorefrontPaymentsConfig> {
    const s = (await this.get()) as unknown as {
      onlinePayEnabled?: boolean;
      payOnDeliveryEnabled?: boolean;
      storefrontPayments?: Partial<StorefrontPaymentsConfig>;
    };
    return resolveStorefrontPayments(
      s.onlinePayEnabled,
      s.payOnDeliveryEnabled,
      s.storefrontPayments
    );
  },

  /**
   * Which fulfilment types the storefront offers, with every absent type defaulted to ON.
   * The ONLY correct way to read this — never touch `storefrontOrderTypes` raw, or a legacy
   * doc resolves to "nothing offered" instead of "all three offered". Independent of
   * getStorefrontPayments(): a type can be offered but require prepayment, or be paid many
   * ways but not offered at all.
   */
  async getStorefrontOrderTypes(): Promise<StorefrontOrderTypesConfig> {
    const s = (await this.get()) as unknown as {
      storefrontOrderTypes?: StorefrontOrderTypesInput;
    };
    return normalizeStorefrontOrderTypes(s.storefrontOrderTypes);
  },

  /**
   * The online-payment processing fee (%) added to a customer's online charge.
   * Defaults to 0 for tenants whose settings/store doc predates the field, so
   * existing checkouts are unchanged. Read on the public payment paths, so it
   * must never throw for a legacy doc.
   */
  async getOnlineProcessingFeePercent(): Promise<number> {
    const s = (await this.get()) as unknown as { onlineProcessingFeePercent?: number };
    const n = Number(s.onlineProcessingFeePercent);
    return Number.isFinite(n) && n > 0 ? Math.min(n, 100) : 0;
  },

  async update(input: UpdateSettingsInput) {
    const current = await this.get(); // ensure document exists + read current

    if (input.onlineProcessingFeePercent !== undefined) {
      const n = Number(input.onlineProcessingFeePercent);
      if (!Number.isFinite(n) || n < 0 || n > 100) {
        throw new AppError(400, 'Online processing fee must be between 0 and 100');
      }
    }

    // The per-type matrix is the source of truth; the master switches are DERIVED from
    // it so the two can never disagree. The masters are still written, because gift
    // orders and the pre-order flow read them (and legacy clients still send them on
    // their own, which this leaves working).
    //
    // Normalise first: a caller may omit entries, and a half-filled matrix would derive
    // the wrong masters ("absent" reads as enabled everywhere else, so it must here too).
    // Must run BEFORE the invariant below, which evaluates the derived masters.
    if (input.storefrontPayments !== undefined) {
      const matrix = normalizeStorefrontPayments(input.storefrontPayments);
      input.storefrontPayments = matrix;
      input.onlinePayEnabled = STOREFRONT_FULFILLMENTS.some((t) => matrix[t].online);
      input.payOnDeliveryEnabled = STOREFRONT_FULFILLMENTS.some((t) => matrix[t].payLater);
    }

    // Which fulfilment types the storefront offers. Normalise a possibly-partial input to a
    // full record (absent = offered, the legacy default) and enforce the one invariant:
    // at least one type must stay on, or the storefront can place no order at all. This is
    // orthogonal to the payment invariant below — turning a type OFF only removes a choice,
    // it can never strand a customer, so it does not touch the money path.
    if (input.storefrontOrderTypes !== undefined) {
      const offered = normalizeStorefrontOrderTypes(input.storefrontOrderTypes);
      input.storefrontOrderTypes = offered;
      if (!STOREFRONT_FULFILLMENTS.some((t) => offered[t])) {
        throw new AppError(
          400,
          'Keep at least one order type on — delivery, pickup, or dine-in.'
        );
      }
    }

    // Keep EVERY fulfilment type able to take money. Enforced here — the single write
    // choke point shared by PUT /api/settings and PUT /api/payment-settings — so neither
    // route can leave a customer staring at a checkout with no way to pay.
    //
    // This generalises the old store-wide check. All three fulfilment types are always
    // offered (nothing hides one), so each must independently keep a usable method: it
    // is now possible to break DELIVERY alone while pickup and dine-in look fine.
    if (
      input.onlinePayEnabled !== undefined ||
      input.payOnDeliveryEnabled !== undefined ||
      input.storefrontPayments !== undefined
    ) {
      const cur = current as unknown as {
        onlinePayEnabled?: boolean;
        payOnDeliveryEnabled?: boolean;
        storefrontPayments?: Partial<StorefrontPaymentsConfig>;
      };
      const effective = resolveStorefrontPayments(
        input.onlinePayEnabled ?? cur.onlinePayEnabled,
        input.payOnDeliveryEnabled ?? cur.payOnDeliveryEnabled,
        input.storefrontPayments ?? cur.storefrontPayments
      );

      const dead = STOREFRONT_FULFILLMENTS.filter(
        (t) => !effective[t].online && !effective[t].payLater
      );
      if (dead.length > 0) {
        throw new AppError(
          400,
          `${dead.map((t) => FULFILLMENT_LABEL[t]).join(', ')} would have no way to pay. ` +
            'Keep at least one payment method on for every order type.'
        );
      }

      // ...and make sure a type left on ONLINE-ONLY can ACTUALLY take money. Checking
      // the toggles alone is not enough: smoovie sat with onlinePayEnabled:true and
      // payOnDeliveryEnabled:false while Paystack resolved to nothing, so the invariant
      // "passed" while the storefront could take no payment at all (2026-07-11 outage).
      // Per-type toggles MULTIPLY that failure mode — the same outage can now be
      // inflicted on delivery customers alone, while the shop's own test order (pickup)
      // sails through. Hence: check every type that is being left online-only.
      //
      // Only enforced for a type left online-only — turning pay-later back ON is always
      // allowed, so a store already in a broken state can always dig itself out.
      const onlineOnly = STOREFRONT_FULFILLMENTS.filter(
        (t) => effective[t].online && !effective[t].payLater
      );
      if (onlineOnly.length > 0) {
        const keys = await smsConfigService.getOrderPaystackKeys();
        if (!keys.ready) {
          throw new AppError(
            400,
            `Online payment is the only method left for ` +
              `${onlineOnly.map((t) => FULFILLMENT_LABEL[t]).join(', ')}, but it cannot take ` +
              'payments yet (no usable Paystack keys resolve for this store). Keep pay on ' +
              'delivery / collection on for those, or fix the payment account first.'
          );
        }
      }
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    for (const [key, value] of Object.entries(input)) {
      if (value === undefined) continue;
      patch[key] = value;
    }

    await settingsRef().update(patch);

    // Enabling the Expenses module seeds the starter category set so the tenant
    // doesn't hit a first-run dead end (the transaction form requires a
    // category). No-op unless finance_categories is completely empty. The
    // settings patch above has already committed, so a seeding failure must not
    // turn a successful save into a 500 — categories can be created manually.
    if (input.financeModuleEnabled === true) {
      try {
        await financeCategoryService.seedDefaultsIfEmpty();
      } catch (err) {
        console.error('Starter finance-category seeding failed:', err);
      }
    }

    const after = await settingsRef().get();
    return toDto(after.data() as SettingsDoc);
  },

  /**
   * Store a newly uploaded logo and point settings at it.
   *
   * The image goes to the media bucket and only its URL is saved. It used to
   * write the raw base64 straight into settings/store, which is a trap: a
   * Firestore doc caps at 1 MB (a modest PNG blows it), and settings is read
   * on every app bootstrap, so every client would download the logo bytes as
   * part of its config. Going through mediaService also means the logo obeys
   * the store's media quota, appears on its Media page, and — because
   * settings.logo is one of the cascade targets — clears itself if the image
   * is ever deleted there.
   *
   * Accepts a data URL (`data:image/png;base64,…`) or bare base64.
   */
  async uploadLogo(logo: string, userId: string) {
    await this.get();

    const raw = logo.trim();
    const match = /^data:([^;,]+);base64,(.*)$/s.exec(raw);
    const mimetype = (match ? match[1] : 'image/png').toLowerCase();
    const base64 = match ? match[2] : raw;
    if (!mimetype.startsWith('image/')) {
      throw new AppError(400, 'The logo must be an image file');
    }
    const buffer = Buffer.from(base64, 'base64');
    if (!buffer.length) {
      throw new AppError(400, 'That logo image could not be read — try another file');
    }
    if (buffer.length > 5 * 1024 * 1024) {
      throw new AppError(400, 'The logo must be smaller than 5MB');
    }

    const ext = (mimetype.split('/')[1] ?? 'png').split('+')[0];
    const media = await mediaService.upload(
      {
        fieldname: 'file',
        originalname: `store-logo.${ext}`,
        encoding: '7bit',
        mimetype,
        buffer,
        size: buffer.length,
      } as unknown as Express.Multer.File,
      userId,
      { folder: 'branding', alt: 'Store logo' },
    );

    await settingsRef().update({
      logo: media.url,
      updatedAt: FieldValue.serverTimestamp(),
    });
    const after = await settingsRef().get();
    return toDto(after.data() as SettingsDoc);
  },
};

// `toCents`/`fromCents` are imported here so future settings additions that
// involve money (e.g. minimum order amount) have a single conversion path.
void toCents;
void fromCents;
