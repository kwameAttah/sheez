import { Router } from 'express';
import { z } from 'zod';
import {
  settingsService,
  type UpdateSettingsInput,
  POS_ITEM_STYLES,
  POS_CATEGORY_STYLES,
  POS_TEXT_SIZES,
  POS_IMAGE_SIZES,
  POS_ONLINE_ORDER_ALERT_STYLES,
} from '../services/settings.service.js';
import { branchPosSettingsService } from '../services/branch-pos-settings.service.js';
import { BRANCH_POS_KEYS } from '../lib/branch-pos-settings.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { getCustomDomainHost } from '../lib/tenant-context.js';

const router = Router();

const receiptCopySchema = z.object({
  enabled: z.boolean().optional(),
  paperType: z.enum(['THERMAL_58', 'THERMAL_80', 'A4']).optional(),
  // Receipt text size. XLARGE / XXLARGE were added because LARGE (×1.2) still
  // printed too small to read on thermal paper.
  fontScale: z.enum(['SMALL', 'MEDIUM', 'LARGE', 'XLARGE', 'XXLARGE']).optional(),
  showItemSku: z.boolean().optional(),
  // Horizontal inset (mm, per side) the Flutter renderer applies so the price
  // column clears the thermal printer's right edge. Bounds mirror the client clamp.
  sideMarginMm: z.number().min(0).max(15).optional(),
  sections: z.array(z.object({ key: z.string(), enabled: z.boolean() })).optional(),
});

/**
 * Per-fulfilment payment modes. Exported so `payment-settings.routes.ts` validates the
 * identical shape — both routes funnel into the same `settingsService.update()`, and a
 * schema that drifted between them would let one route write a config the other's
 * invariant would have rejected.
 *
 * All three keys are required: a partial matrix is ambiguous (is a missing type
 * "unchanged" or "disabled"?), and the settings page always has all three to hand.
 */
export const storefrontPaymentsSchema = z.object({
  DELIVERY: z.object({ online: z.boolean(), payLater: z.boolean() }),
  PICKUP: z.object({ online: z.boolean(), payLater: z.boolean() }),
  DINE_IN: z.object({ online: z.boolean(), payLater: z.boolean() }),
});

export const updateSettingsSchema = z.object({
  name: z.string().min(1).optional(),
  address: z.string().optional(),
  phone: z.string().optional(),
  email: z.string().email().optional(),
  currency: z.string().optional(),
  currencySymbol: z.string().optional(),
  // Storefront brand colour (hex like '#EE8420'); null clears back to default.
  primaryColor: z
    .string()
    .regex(/^#[0-9a-fA-F]{6}$/, 'Must be a 6-digit hex colour like #EE8420')
    .nullable()
    .optional(),
  // Storefront/pre-order landing background image (media-library URL); null
  // clears back to the flat default look.
  storefrontBackgroundUrl: z.string().url().max(2048).nullable().optional(),
  // A media-library URL (or null to clear). Uploading a NEW logo file goes
  // through POST /settings/logo, which stores the image and returns its URL.
  logo: z.string().url().max(2048).nullable().optional(),
  taxRate: z.number().min(0).max(100).optional(),
  taxEnabled: z.boolean().optional(),
  receiptHeader: z.string().optional(),
  receiptFooter: z.string().optional(),
  // Customer Wi-Fi shown on the receipt (when the Wi-Fi block is enabled in a
  // copy's layout). Both optional; the renderer hides the block when empty.
  wifiName: z.string().max(64).optional(),
  wifiPassword: z.string().max(128).optional(),
  showLogoOnReceipt: z.boolean().optional(),
  // Per-copy receipt content + layout config (Customer / Cashier / Kitchen),
  // each: printer/paper type, font size, and the ordered/toggleable blocks.
  // Honored by the Flutter receipt renderer.
  receiptTemplates: z
    .object({
      CUSTOMER: receiptCopySchema.optional(),
      CASHIER: receiptCopySchema.optional(),
      KITCHEN: receiptCopySchema.optional(),
    })
    .optional(),
  posShowOrderType: z.boolean().optional(),
  posDefaultOrderType: z.enum(['DINE_IN', 'TAKE_AWAY', 'DELIVERY']).optional(),
  posShowTableSelect: z.boolean().optional(),
  posShowKitchenNotes: z.boolean().optional(),
  posShowCustomer: z.boolean().optional(),
  posShowPaymentMethod: z.boolean().optional(),
  posDefaultPayment: z.enum(['CASH', 'CARD', 'MOBILE_MONEY']).optional(),
  posShowSplitPayment: z.boolean().optional(),
  // Was missing until 2026-11-26, so the switch never saved: zod drops a key
  // it does not know, and the till reads absent as on.
  posShowCoupon: z.boolean().optional(),
  posShowSmsReceipt: z.boolean().optional(),
  posPrintReceipt: z.boolean().optional(),
  posShowSalesTotal: z.boolean().optional(),
  // Tenant toggle: show money totals on the register open/close sheets. Default
  // true; when off, cashiers closing the till see no accumulated takings.
  posShowSessionCloseTotal: z.boolean().optional(),
  // Admin master switch for offline mode (POS + Sales work without internet).
  offlineModeEnabled: z.boolean().optional(),
  // Admin master switch for the Expenses (finance) module (menu visibility only).
  financeModuleEnabled: z.boolean().optional(),
  // Play a looping alert sound in the POS when a new online order arrives.
  posOnlineOrderSound: z.boolean().optional(),
  // Which bundled alert tone to play (a key from the app's sound catalog).
  posOnlineOrderSoundName: z.string().max(64).optional(),
  // Banner across the top, or a pop-up that covers the till until answered.
  posOnlineOrderAlertStyle: z.enum(POS_ONLINE_ORDER_ALERT_STYLES).optional(),
  // Ring again every 2 min while an order nobody has accepted is waiting.
  posOnlineOrderReminders: z.boolean().optional(),
  posGroupedMenu: z.boolean().optional(),
  // POS design — the look of the till's selling screen. Absent = unchanged.
  posItemStyle: z.enum(POS_ITEM_STYLES).optional(),
  posCategoryStyle: z.enum(POS_CATEGORY_STYLES).optional(),
  posTextSize: z.enum(POS_TEXT_SIZES).optional(),
  posImageSize: z.enum(POS_IMAGE_SIZES).optional(),
  kitchenRecipesEnabled: z.boolean().optional(),
  modifiersEnabled: z.boolean().optional(),
  stockTrackingEnabled: z.boolean().optional(),
  // How sales consume kitchen batches/ingredients. OFF (default) = manual only.
  ingredientDeductionMode: z.enum(['OFF', 'PREPARATION', 'FRACTIONAL']).optional(),
  // Customer-facing secondary display on dual-screen POS terminals (native build).
  customerDisplayEnabled: z.boolean().optional(),
  orderSmsEnabled: z.boolean().optional(),
  deliveryStatusSmsEnabled: z.boolean().optional(),
  onlinePayEnabled: z.boolean().optional(),
  // Accept pay-on-delivery / collection (cash) on the storefront. Default true.
  // settingsService.update() rejects turning this off while online pay is also off.
  payOnDeliveryEnabled: z.boolean().optional(),
  // Per-fulfilment refinement of the two above. When present, update() DERIVES the two
  // masters from it, so a client can send either shape.
  storefrontPayments: storefrontPaymentsSchema.optional(),
  // Which fulfilment types the storefront offers (Delivery / Pickup / Dine-in). All three
  // required when present — same reason as storefrontPayments (a partial record is
  // ambiguous, and the settings page always has all three). update() enforces ≥1 on.
  storefrontOrderTypes: z
    .object({ DELIVERY: z.boolean(), PICKUP: z.boolean(), DINE_IN: z.boolean() })
    .optional(),
  // Storefront landing options — which action cards the public order page shows.
  // Gated additionally by platform entitlement for feedback/gift (see public.routes).
  publicShowOrdering: z.boolean().optional(),
  publicShowFeedback: z.boolean().optional(),
  publicShowGift: z.boolean().optional(),
  publicShowBuckets: z.boolean().optional(),
  // false = the store opens straight on its menu, with no welcome screen at all.
  publicShowWelcome: z.boolean().optional(),
  // Public online-ordering config: branch routing mode + per-field show/required.
  publicOrderBranchMode: z.enum(['PICKER', 'PER_LINK']).optional(),
  publicOrderFields: z
    .object({
      name: z.object({ enabled: z.boolean(), required: z.boolean() }),
      phone: z.object({ enabled: z.boolean(), required: z.boolean() }),
      email: z.object({ enabled: z.boolean(), required: z.boolean() }),
      address: z.object({ enabled: z.boolean(), required: z.boolean() }),
      notes: z.object({ enabled: z.boolean(), required: z.boolean() }),
    })
    .optional(),
  // Force a password reset every N days (0 = never). Max ~10 years.
  passwordExpiryDays: z.number().int().min(0).max(3650).optional(),
});

// The keys a branch may set for itself, with the same rules as store-wide.
const branchPosSchema = updateSettingsSchema.pick(
  Object.fromEntries(BRANCH_POS_KEYS.map((k) => [k, true])) as { [K in (typeof BRANCH_POS_KEYS)[number]]: true },
);

// The image itself, as a data URL or bare base64. It is stored in the media
// bucket; only the resulting URL lands in settings (see settingsService).
const uploadLogoSchema = z.object({
  logo: z.string().min(16).max(8 * 1024 * 1024),
});

// GET /api/settings
router.get(
  '/',
  authenticate,
  asyncHandler(async (_req, res) => {
    // A multi-branch store's branch may hold its own POS settings; they are
    // laid over the store's here (lib/branch-pos-settings.ts).
    const settings = await branchPosSettingsService.forActiveBranch(await settingsService.get());
    // The tenant's active custom-domain host (from the request's tenant context,
    // stashed by resolveTenant — no extra read). Lets the admin app build QR /
    // share links on the tenant's branded host. Absent/undefined when the tenant
    // has no active custom domain, so links fall back to the shared site.
    res.json({
      success: true,
      data: { ...settings, customDomainHost: getCustomDomainHost() ?? null },
    });
  })
);

// PUT /api/settings
router.put(
  '/',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    // Cast: this repo's zod/TS pairing drops `| null` from nullable optionals
    // (same artefact as the other routes); the schema guarantees the shape.
    const input = updateSettingsSchema.parse(req.body) as UpdateSettingsInput;
    const settings = await settingsService.update(input);
    res.json({ success: true, data: settings });
  })
);

// POST /api/settings/logo
// PUT /api/settings/branch-pos — POS settings for the ACTIVE branch only.
// The store's own values are untouched; the branch keeps what differs.
router.put(
  '/branch-pos',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = branchPosSchema.parse(req.body);
    const settings = await branchPosSettingsService.update(input, req.user!.id);
    res.json({ success: true, data: { ...settings, customDomainHost: getCustomDomainHost() ?? null } });
  })
);

// POST /api/settings/branch-pos/reset — the active branch follows the store again.
router.post(
  '/branch-pos/reset',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const settings = await branchPosSettingsService.reset(req.user!.id);
    res.json({ success: true, data: { ...settings, customDomainHost: getCustomDomainHost() ?? null } });
  })
);

router.post(
  '/logo',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = uploadLogoSchema.parse(req.body);
    const settings = await settingsService.uploadLogo(input.logo!, req.user!.id);
    res.json({ success: true, data: settings });
  })
);

export default router;
