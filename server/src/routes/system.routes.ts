import { Router, type NextFunction, type Request, type Response } from 'express';
import multer from 'multer';
import { z } from 'zod';
import { emailConfigService } from '../services/email-config.service.js';
import { smsConfigService } from '../services/sms-config.service.js';
import { smsWalletService } from '../services/sms-wallet.service.js';
import {
  tenantSubscriptionService,
  type SetSubscriptionInput,
} from '../services/subscription.service.js';
import { subscriptionReceiptService } from '../services/subscription-receipt.service.js';
import {
  MANUAL_CHANNELS,
  subscriptionPaymentsAdminService,
  type RecordManualPaymentInput,
} from '../services/subscription-payments-admin.service.js';
import { subscriptionReportsService } from '../services/subscription-reports.service.js';
import { graceReminderService } from '../services/grace-reminder.service.js';
import { renewalLinkService } from '../services/renewal-link.service.js';
import { platformConfigService } from '../services/super-admin/platform-config.service.js';
import { payoutConfigService } from '../services/payout-config.service.js';
import { paystackService } from '../services/paystack.service.js';
import { TRANSFER_FEE_CENTS } from '../services/payout.service.js';
import { requireRole } from '../middleware/roleGuard.js';
import { AppError, asyncHandler } from '../middleware/errorHandler.js';
import { UserRole, AuditCategory } from '../constants/enums.js';
import { tenantService } from '../services/super-admin/tenant.service.js';
import {
  DEVICE_CONDITIONS,
  DEVICE_STATUSES,
  DEVICE_TYPES,
  MAX_DEVICE_PHOTOS,
  deviceManagementService,
  type DeviceInput,
} from '../services/super-admin/device-management.service.js';
import { uploadPublicObject } from '../services/media.service.js';
import { marketplaceService } from '../services/marketplace.service.js';
import { auditService } from '../services/super-admin/audit.service.js';
import { apiKeyService } from '../services/super-admin/api-key.service.js';
import { supportSessionService } from '../services/support-session.service.js';
import { logSystemEventFromReq } from '../lib/system-audit.js';
import {
  deriveBillingState,
  monthsToClear,
  type TenantBillingFields,
} from '../lib/billing-state.js';
import { mediaQuotaService, normalizeQuota } from '../services/media-quota.service.js';
import { appDb } from '../lib/firestore.js';
import { isPlatformTenantData } from '../lib/platform-tenant.js';
import systemOnboardingRoutes from './system-onboarding.routes.js';
import systemImageLibraryRoutes from './system-image-library.routes.js';
import systemStaffRoutes from './system-staff.routes.js';
import { staffGrantsGate } from '../middleware/staffGrants.js';

// /api/system — the SYSTEM_ADMIN-only console surface. One explicit namespace
// for platform-staff-in-tenant operations (feature-flag management lives under
// /api/feature-flags/manage for locality with /resolve; new console endpoints
// belong here). Role-gated, not permission-gated: hasPermission() passes
// unconditionally for legacy tenant-side ADMIN, which must not reach this.

const router = Router();

router.use(requireRole(UserRole.SYSTEM_ADMIN));
// Atomic staff RBAC (read/edit/delete per console section). Legacy operators
// without a platform_staff doc pass in full; managed staff are checked per
// request (method → action, path → section — see middleware/staffGrants.ts).
router.use(staffGrantsGate);

// ---------------------------------------------------------------------------
// Tenant directory — powers the console's cross-tenant picker. Reuses the
// (battle-tested) super-admin listing service verbatim; this router is already
// SYSTEM_ADMIN-only, which is the same trust level as the retired portal.
// ---------------------------------------------------------------------------

/**
 * What a store on an extension owes right now: the whole months from when its
 * unpaid time began to past today, at its monthly price. Null when it owes
 * nothing yet or has no price set.
 */
function owedCentsOf(
  billing: TenantBillingFields | null,
  state: ReturnType<typeof deriveBillingState>,
  nowMs: number,
): number | null {
  if (!state.onExtension || state.owedFromMs == null || state.owedFromMs > nowMs) return null;
  const price = billing?.monthlyPriceCents;
  if (price == null || price <= 0) return null;
  return price * monthsToClear(state.owedFromMs, nowMs);
}

// GET /api/system/tenants?search=&status=&page=&limit=
//
// Each row is enriched with the tenant's billing STATE, derived by the same
// pure `deriveBillingState` the enforcement guard uses — so the Stores list's
// chips (Unconfigured / Renewal due / In grace / Blocked / Active) can never
// disagree with what the tenant actually experiences.
router.get(
  '/tenants',
  asyncHandler(async (req, res) => {
    const q = req.query;
    const data = await tenantService.list({
      page: q.page ? Number(q.page) : undefined,
      limit: q.limit ? Number(q.limit) : undefined,
      search: typeof q.search === 'string' && q.search ? q.search : undefined,
      status: typeof q.status === 'string' && q.status ? q.status : undefined,
      sortBy: typeof q.sortBy === 'string' && q.sortBy ? q.sortBy : 'name',
      sortOrder: q.sortOrder === 'desc' ? 'desc' : 'asc',
    });

    // Batch-read the page's tenant docs for their denormalized `.billing` maps
    // (the shared listing service predates billing and stays untouched), plus
    // cheap per-store size signals for the list: product and branch counts.
    const ids = data.tenants.map((t: { id: string }) => t.id);
    const billingById = new Map<string, TenantBillingFields | null>();
    const mediaQuotaById = new Map<string, { maxImages: number; maxBytes: number }>();
    const mediaUsageById = new Map<string, { images: number; bytes: number }>();
    const productCountById = new Map<string, number>();
    const branchCountById = new Map<string, number>();
    const userCountById = new Map<string, { total: number; active: number }>();
    const payoutById = new Map<string, { pendingCents: number; lifetimePaidCents: number }>();
    const smsWalletById = new Map<
      string,
      { balanceCents: number; totalSpentCents: number; totalMessages: number }
    >();
    // How much of OUR hardware each store is holding — one chunked query for
    // the whole page, not a per-store aggregation.
    const deviceCounts = await deviceManagementService.countsByTenant(ids);
    if (ids.length) {
      const [docs, ...counts] = await Promise.all([
        appDb().getAll(
          ...ids.map((id: string) => appDb().collection('tenants').doc(id)),
        ),
        ...ids.map(async (id: string) => {
          const root = appDb().collection('tenants').doc(id);
          const [products, branches, users, payout, wallet, media] = await Promise.all([
            root.collection('products').count().get(),
            root.collection('branches').count().get(),
            // The store's REAL staff, which the shared listing service got
            // wrong twice over: it derives `userCount` from
            // `tenant_email_lookups` (only the tenant PROVISIONING path writes
            // there, so a store that added staff in the app afterwards read as
            // "1 user" forever), and it would count OUR platform accounts as
            // the shop's employees. A projected read of a handful of docs
            // settles both exactly — cheaper than the aggregation pairs the
            // role+active split would otherwise need.
            root.collection('users').select('role', 'isActive').get(),
            root.collection('payout_ledger').doc('balance').get(),
            root.collection('sms_wallet').doc('wallet').get(),
            // One aggregate per store: images held + bytes occupied, so the
            // list can show each store against its media quota.
            mediaQuotaService.getUsage(id),
          ]);
          const p = payout.exists
            ? (payout.data() as { pendingCents?: number; lifetimePaidCents?: number })
            : {};
          const w = wallet.exists
            ? (wallet.data() as {
                balanceCents?: number;
                totalSpentCents?: number;
                totalMessages?: number;
              })
            : {};
          const staff = users.docs
            .map((d) => d.data() as { role?: string; isActive?: boolean })
            .filter((u) => u.role !== UserRole.SYSTEM_ADMIN);
          return {
            id,
            products: products.data().count,
            branches: branches.data().count,
            users: {
              total: staff.length,
              // `!== false`, not `=== true`: users predating the field are
              // active, which is what the app itself shows them as.
              active: staff.filter((u) => u.isActive !== false).length,
            },
            payout: {
              pendingCents: p.pendingCents ?? 0,
              lifetimePaidCents: p.lifetimePaidCents ?? 0,
            },
            smsWallet: {
              balanceCents: w.balanceCents ?? 0,
              totalSpentCents: w.totalSpentCents ?? 0,
              totalMessages: w.totalMessages ?? 0,
            },
            media,
          };
        }),
      ]);
      for (const d of docs) {
        billingById.set(
          d.id,
          d.exists ? ((d.data() as { billing?: TenantBillingFields }).billing ?? null) : null,
        );
        // Limits ride the tenant doc we already batch-read — free to show.
        mediaQuotaById.set(
          d.id,
          normalizeQuota(d.exists ? (d.data() as { mediaQuota?: unknown }).mediaQuota : null),
        );
      }
      for (const c of counts) {
        productCountById.set(c.id, c.products);
        branchCountById.set(c.id, c.branches);
        userCountById.set(c.id, c.users);
        payoutById.set(c.id, c.payout);
        smsWalletById.set(c.id, c.smsWallet);
        mediaUsageById.set(c.id, c.media);
      }
    }
    const nowMs = Date.now();
    const tenants = data.tenants.map((t: { id: string }) => {
      const billing = billingById.get(t.id) ?? null;
      const state = deriveBillingState(billing, nowMs);
      const payout = payoutById.get(t.id) ?? { pendingCents: 0, lifetimePaidCents: 0 };
      const smsWallet = smsWalletById.get(t.id) ?? {
        balanceCents: 0,
        totalSpentCents: 0,
        totalMessages: 0,
      };
      const dev = deviceCounts.get(t.id) ?? { total: 0, assigned: 0 };
      const usr = userCountById.get(t.id) ?? { total: 0, active: 0 };
      return {
        ...t,
        // Overrides the listing service's email-lookup-derived userCount, which
        // misses every user the store added after provisioning.
        userCount: usr.total,
        activeUserCount: usr.active,
        productCount: productCountById.get(t.id) ?? 0,
        branchCount: branchCountById.get(t.id) ?? 0,
        payout,
        smsWallet,
        devices: { total: dev.total, assigned: dev.assigned },
        media: {
          ...(mediaUsageById.get(t.id) ?? { images: 0, bytes: 0 }),
          ...(mediaQuotaById.get(t.id) ?? normalizeQuota(null)),
        },
        billing: {
          configured: state.configured,
          warningActive: state.warningActive,
          inGrace: state.inGrace,
          blocked: state.blocked,
          daysLeft: state.daysLeft,
          mode: billing?.mode ?? null,
          expiresAt: billing?.expiresAt ? new Date(billing.expiresAt.toMillis()) : null,
          monthlyPriceCents: billing?.monthlyPriceCents ?? null,
          minMonths: billing?.minMonths ?? null,
          // More time to pay, agreed by staff: still unpaid, so the list says so.
          onExtension: state.onExtension,
          extensionUntil: state.extensionUntilMs != null ? new Date(state.extensionUntilMs) : null,
          owedFrom: state.owedFromMs != null ? new Date(state.owedFromMs) : null,
          owedCents: owedCentsOf(billing, state, nowMs),
        },
      };
    });

    res.json({ success: true, data: { ...data, tenants } });
  })
);

// GET /api/system/stats — platform-wide aggregates for the console's list-page
// stat cards (subscription mix, payout totals, SMS-wallet totals). Scans every
// tenant + its wallet/payout docs; fine for an operator dashboard viewed
// occasionally (revisit with a rollup if the tenant count grows large).
router.get(
  '/stats',
  asyncHandler(async (_req, res) => {
    const [tenantsSnap, deviceSummary] = await Promise.all([
      appDb().collection('tenants').get(),
      deviceManagementService.summary(),
    ]);
    // Stores only — the platform's own tenant is not a customer.
    const storeDocs = tenantsSnap.docs.filter((d) => !isPlatformTenantData(d.data()));
    const nowMs = Date.now();

    let onSubscription = 0;
    let onTrial = 0;
    let needsAttention = 0;
    let unconfigured = 0;
    let onExtension = 0;
    let owedCents = 0;
    let monthlyValueCents = 0;
    let pendingCents = 0;
    let lifetimePaidCents = 0;
    let storesWithPending = 0;
    let balanceCents = 0;
    let spentCents = 0;
    let messages = 0;
    let fundedStores = 0;

    await Promise.all(
      storeDocs.map(async (d) => {
        const billing = (d.data() as { billing?: TenantBillingFields }).billing ?? null;
        const state = deriveBillingState(billing, nowMs);
        if (!state.configured) unconfigured++;
        if (billing?.mode === 'SUBSCRIPTION') onSubscription++;
        if (billing?.mode === 'TRIAL') onTrial++;
        if (state.configured && (state.warningActive || state.inGrace || state.blocked)) {
          needsAttention++;
        }
        if (state.onExtension) {
          onExtension++;
          owedCents += owedCentsOf(billing, state, nowMs) ?? 0;
        }
        if (billing?.monthlyPriceCents) monthlyValueCents += billing.monthlyPriceCents;

        const [payout, wallet] = await Promise.all([
          d.ref.collection('payout_ledger').doc('balance').get(),
          d.ref.collection('sms_wallet').doc('wallet').get(),
        ]);
        if (payout.exists) {
          const p = payout.data() as { pendingCents?: number; lifetimePaidCents?: number };
          pendingCents += p.pendingCents ?? 0;
          lifetimePaidCents += p.lifetimePaidCents ?? 0;
          if ((p.pendingCents ?? 0) > 0) storesWithPending++;
        }
        if (wallet.exists) {
          const w = wallet.data() as {
            balanceCents?: number;
            totalSpentCents?: number;
            totalMessages?: number;
            totalTopUpsCents?: number;
          };
          balanceCents += w.balanceCents ?? 0;
          spentCents += w.totalSpentCents ?? 0;
          messages += w.totalMessages ?? 0;
          if ((w.totalTopUpsCents ?? 0) > 0) fundedStores++;
        }
      }),
    );

    res.json({
      success: true,
      data: {
        storeCount: storeDocs.length,
        subscription: {
          onSubscription,
          onTrial,
          needsAttention,
          unconfigured,
          onExtension,
          owedCents,
          monthlyValueCents,
        },
        payouts: { pendingCents, lifetimePaidCents, storesWithPending },
        sms: { balanceCents, spentCents, messages, fundedStores },
        devices: deviceSummary,
      },
    });
  })
);

// ---------------------------------------------------------------------------
// Device assignments — which of OUR hardware (laptops, printers, …) a store is
// holding. The device REGISTER (procurement/asset records) is managed
// elsewhere; these endpoints only record and close out assignments, so a row
// answers "who has this unit, since when, is it still out?".
//
// SYSTEM_ADMIN-only like the rest of this router — a store never sees, and can
// never edit, what it has been lent.
// ---------------------------------------------------------------------------

// Evidence photos are IMAGES ONLY — a device record is a photographic record
// of a handover, so a PDF or a doc dropped in here would be a different thing
// wearing the same slot. Rejected at the boundary rather than on display.
const DEVICE_PHOTO_MIME = [
  'image/jpeg',
  'image/png',
  'image/webp',
  'image/gif',
  'image/heic',
  'image/heif',
];
const devicePhotoUpload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 10 * 1024 * 1024, files: 1 },
  fileFilter: (_req, file, cb) => {
    if (DEVICE_PHOTO_MIME.includes(file.mimetype.toLowerCase())) {
      cb(null, true);
    } else {
      cb(new Error('Images only — JPEG, PNG, WebP, GIF or HEIC'));
    }
  },
});

/**
 * Multer rejects (wrong type, too big) reach the global handler as plain
 * Errors, which it answers with an opaque 500 in production — so the operator
 * would see "Internal server error" for picking a PDF. Translate to a 400 the
 * upload sheet can actually show.
 */
const devicePhotoUploadErrors = (
  err: Error,
  _req: Request,
  _res: Response,
  next: NextFunction,
) => {
  if (!err) return next();
  const tooBig = err instanceof multer.MulterError && err.code === 'LIMIT_FILE_SIZE';
  next(new AppError(400, tooBig ? 'That image is larger than 10MB' : err.message));
};

const deviceBodySchema = z.object({
  type: z.enum(DEVICE_TYPES),
  brand: z.string().trim().min(1).max(100),
  model: z.string().trim().max(100).optional().nullable(),
  color: z.string().trim().max(50).optional().nullable(),
  serialNumber: z.string().trim().max(100).optional().nullable(),
  assetTag: z.string().trim().max(100).optional().nullable(),
  status: z.enum(DEVICE_STATUSES).optional(),
  condition: z.enum(DEVICE_CONDITIONS).optional().nullable(),
  assignedAt: z.string().optional().nullable(),
  returnedAt: z.string().optional().nullable(),
  assignedToName: z.string().trim().max(120).optional().nullable(),
  assignedToPhone: z.string().trim().max(30).optional().nullable(),
  location: z.string().trim().max(160).optional().nullable(),
  datePurchased: z.string().optional().nullable(),
  amount: z.number().min(0).optional().nullable(),
  otherSpecs: z.string().max(1000).optional().nullable(),
  photoUrls: z.array(z.string().url().max(500)).max(MAX_DEVICE_PHOTOS).optional().nullable(),
  note: z.string().max(1000).optional().nullable(),
});
const deviceUpdateSchema = deviceBodySchema.partial();
const deviceIdParamSchema = z.object({ id: z.string().min(1).max(64) });
const deviceTenantParamSchema = z.object({ tenantId: z.string().min(1).max(64) });
const marketplaceTenantParamSchema = z.object({ tenantId: z.string().min(1).max(64) });

// POST /api/system/devices/photo — one handover-evidence image (multipart
// `file`, optional `tenantId` for foldering). Returns { url } for the caller
// to put in `photoUrls`.
//
// Deliberately NOT the tenant media library: evidence lands under a
// platform-owned `platform/device-evidence/…` path with no tenant media doc,
// so it never shows on a store's Media page and a store admin cannot delete
// the proof of what they were given.
router.post(
  '/devices/photo',
  devicePhotoUpload.single('file'),
  devicePhotoUploadErrors,
  asyncHandler(async (req, res) => {
    if (!req.file) throw new AppError(400, 'No image uploaded');
    const tenantId =
      typeof req.body?.tenantId === 'string' && req.body.tenantId.trim()
        ? req.body.tenantId.trim().replace(/[^a-zA-Z0-9._-]/g, '_')
        : 'unassigned';
    const safeName = req.file.originalname.replace(/[^a-zA-Z0-9._-]/g, '_');
    const url = await uploadPublicObject(
      req.file,
      `platform/device-evidence/${tenantId}/${Date.now()}-${safeName}`,
    );
    res.status(201).json({ success: true, data: { url } });
  })
);

// GET /api/system/devices?search=&status= — the whole fleet, every row joined
// to its store. Answers "which store has serial X?" without picking a store.
router.get(
  '/devices',
  asyncHandler(async (req, res) => {
    const q = req.query;
    const data = await deviceManagementService.listAll({
      search: typeof q.search === 'string' ? q.search : undefined,
      status: typeof q.status === 'string' ? q.status : undefined,
    });
    res.json({ success: true, data });
  })
);

// GET /api/system/tenants/:tenantId/devices — one store's assignments.
router.get(
  '/tenants/:tenantId/devices',
  asyncHandler(async (req, res) => {
    const { tenantId } = deviceTenantParamSchema.parse(req.params);
    const data = await deviceManagementService.list(tenantId);
    res.json({ success: true, data });
  })
);

// POST /api/system/tenants/:tenantId/devices — record a handover.
router.post(
  '/tenants/:tenantId/devices',
  asyncHandler(async (req, res) => {
    const { tenantId } = deviceTenantParamSchema.parse(req.params);
    // The cast is the repo-wide workaround for zod inference widening every
    // field to optional; `type`/`brand` are required by the schema at runtime.
    const input = deviceBodySchema.parse(req.body) as DeviceInput;
    const data = await deviceManagementService.create(tenantId, input);
    logSystemEventFromReq(req, {
      category: AuditCategory.TENANT,
      action: 'DEVICE_ASSIGN',
      tenantId,
      newValue: {
        deviceId: data.id,
        type: data.type,
        brand: data.brand,
        serialNumber: data.serialNumber,
      },
    });
    res.status(201).json({ success: true, data });
  })
);

// PATCH /api/system/devices/:id — edit an assignment, or close it out
// (status RETURNED/LOST/DAMAGED stamps the return date in the service).
router.patch(
  '/devices/:id',
  asyncHandler(async (req, res) => {
    const { id } = deviceIdParamSchema.parse(req.params);
    const input = deviceUpdateSchema.parse(req.body);
    const data = await deviceManagementService.update(id, input);
    logSystemEventFromReq(req, {
      category: AuditCategory.TENANT,
      action: 'DEVICE_UPDATE',
      tenantId: data.tenantId,
      newValue: {
        deviceId: data.id,
        type: data.type,
        brand: data.brand,
        status: data.status,
      },
    });
    res.json({ success: true, data });
  })
);

// DELETE /api/system/devices/:id — remove a row recorded in error. Closing an
// assignment is a status change, not a delete, so the history survives.
router.delete(
  '/devices/:id',
  asyncHandler(async (req, res) => {
    const { id } = deviceIdParamSchema.parse(req.params);
    const removed = await deviceManagementService.delete(id);
    logSystemEventFromReq(req, {
      category: AuditCategory.TENANT,
      action: 'DEVICE_DELETE',
      tenantId: removed.tenantId,
      previousValue: { deviceId: id, type: removed.type, brand: removed.brand },
    });
    res.json({ success: true });
  })
);

// ---------------------------------------------------------------------------
// Marketplace — which stores Asetena (the WhatsApp ordering agent) may see, and
// what each one is published as.
//
// The single most important thing about this section: a store is NOT on the
// marketplace until someone here says so. Being a Sheez customer means a
// shop bought a till, not that it agreed to take orders from strangers on
// WhatsApp. Publishing is a decision with the shop, and it is ours to record —
// which is why this is platform-staff-only and why the flag has its own RBAC
// section rather than riding along with `stores`.
// ---------------------------------------------------------------------------

const marketplaceConfigSchema = z.object({
  isDiscoverable: z.boolean().optional(),
  area: z.string().max(80).nullable().optional(),
  city: z.string().max(80).nullable().optional(),
  region: z.string().max(80).nullable().optional(),
  lat: z.number().nullable().optional(),
  lng: z.number().nullable().optional(),
  deliveryRadiusKm: z.number().nullable().optional(),
  serviceAreas: z.array(z.string().max(60)).max(40).optional(),
  prepTimeMins: z.number().nullable().optional(),
  deliveryFeePesewas: z.number().nullable().optional(),
  minOrderPesewas: z.number().nullable().optional(),
  rating: z.number().nullable().optional(),
  hiddenProductIds: z.array(z.string().max(120)).max(2000).optional(),
  hiddenCategoryIds: z.array(z.string().max(120)).max(2000).optional(),
});

// GET /api/system/marketplace — every store with its publish state, so the
// section can be scanned in one screen rather than store by store.
router.get(
  '/marketplace',
  asyncHandler(async (_req, res) => {
    const data = await marketplaceService.listForConsole();
    res.json({ success: true, data });
  })
);

// GET /api/system/tenants/:tenantId/marketplace — one store's listing, plus the
// menu exactly as Asetena would see it (hidden rows included and flagged, so
// staff can put something back).
router.get(
  '/tenants/:tenantId/marketplace',
  asyncHandler(async (req, res) => {
    const { tenantId } = marketplaceTenantParamSchema.parse(req.params);
    const data = await marketplaceService.consoleDetail(tenantId);
    res.json({ success: true, data });
  })
);

// PUT /api/system/tenants/:tenantId/marketplace — publish/unpublish, edit the
// listing, or change which dishes are held back. Only the keys sent are written.
router.put(
  '/tenants/:tenantId/marketplace',
  asyncHandler(async (req, res) => {
    const { tenantId } = marketplaceTenantParamSchema.parse(req.params);
    const input = marketplaceConfigSchema.parse(req.body);
    const before = await marketplaceService.getConfig(tenantId);
    const data = await marketplaceService.setConfig(
      tenantId,
      input,
      req.jwtPayload?.userId ?? 'system',
    );
    logSystemEventFromReq(req, {
      category: AuditCategory.TENANT,
      // Publishing is the decision worth finding in an audit trail later; the
      // listing fields are recorded under a quieter action so the two are
      // distinguishable at a glance.
      action:
        input.isDiscoverable !== undefined && input.isDiscoverable !== before.isDiscoverable
          ? input.isDiscoverable
            ? 'MARKETPLACE_PUBLISH'
            : 'MARKETPLACE_UNPUBLISH'
          : 'MARKETPLACE_UPDATE',
      tenantId,
      previousValue: {
        isDiscoverable: before.isDiscoverable,
        hiddenItems: before.hiddenProductIds.length,
        hiddenCategories: before.hiddenCategoryIds.length,
      },
      newValue: {
        isDiscoverable: data.isDiscoverable,
        hiddenItems: data.hiddenProductIds.length,
        hiddenCategories: data.hiddenCategoryIds.length,
        keys: Object.keys(input),
      },
    });
    res.json({ success: true, data });
  })
);

// POST /api/system/marketplace/bulk — publish or unpublish many stores at once.
router.post(
  '/marketplace/bulk',
  asyncHandler(async (req, res) => {
    const input = z
      .object({
        tenantIds: z.array(z.string().min(1).max(64)).min(1).max(200),
        isDiscoverable: z.boolean(),
      })
      .parse(req.body);
    const data = await marketplaceService.bulkSetDiscoverable(
      input.tenantIds,
      input.isDiscoverable,
      req.jwtPayload?.userId ?? 'system',
    );
    logSystemEventFromReq(req, {
      category: AuditCategory.TENANT,
      action: input.isDiscoverable ? 'MARKETPLACE_PUBLISH' : 'MARKETPLACE_UNPUBLISH',
      newValue: { tenantIds: input.tenantIds, updated: data.updated },
    });
    res.json({ success: true, data });
  })
);

// ---------------------------------------------------------------------------
// Store lifecycle actions — reuse the battle-tested legacy service (which
// validates the transitions); audit lands via logSystemEventFromReq so the
// actor is the in-app operator, not a legacy portal id.
//   suspend    ACTIVE/TRIAL → SUSPENDED (staff can't sign in; requires a reason)
//   reactivate SUSPENDED → ACTIVE
//   activate   TRIAL → ACTIVE (ends the trial status)
// ---------------------------------------------------------------------------

const tenantIdParamSchema = z.object({ id: z.string().min(1).max(64) });
const suspendTenantSchema = z.object({ reason: z.string().trim().min(3).max(300) });

// POST /api/system/tenants/:id/suspend
router.post(
  '/tenants/:id/suspend',
  asyncHandler(async (req, res) => {
    const { id } = tenantIdParamSchema.parse(req.params);
    const { reason } = suspendTenantSchema.parse(req.body);
    const tenant = await tenantService.suspend(id, reason);
    logSystemEventFromReq(req, {
      category: AuditCategory.TENANT,
      action: 'SUSPEND',
      tenantId: id,
      newValue: { reason },
    });
    res.json({ success: true, data: tenant });
  })
);

// POST /api/system/tenants/:id/reactivate
router.post(
  '/tenants/:id/reactivate',
  asyncHandler(async (req, res) => {
    const { id } = tenantIdParamSchema.parse(req.params);
    const tenant = await tenantService.reactivate(id);
    logSystemEventFromReq(req, {
      category: AuditCategory.TENANT,
      action: 'REACTIVATE',
      tenantId: id,
    });
    res.json({ success: true, data: tenant });
  })
);

// POST /api/system/tenants/:id/activate — end a trial early (TRIAL → ACTIVE)
router.post(
  '/tenants/:id/activate',
  asyncHandler(async (req, res) => {
    const { id } = tenantIdParamSchema.parse(req.params);
    const tenant = await tenantService.activate(id);
    logSystemEventFromReq(req, {
      category: AuditCategory.TENANT,
      action: 'ACTIVATE',
      tenantId: id,
    });
    res.json({ success: true, data: tenant });
  })
);

// ---------------------------------------------------------------------------
// Support sessions ("act as a tenant"). The ENFORCEMENT is the x-acting-tenant
// header (resolveActingTenant, SYSTEM_ADMIN-only); these endpoints are the
// bookkeeping half: a reason, a platform-audit trail, and a status the client
// can restore from. Actor is always req.jwtPayload — the REAL operator — so
// they work identically mid-session (the Exit control must never lock out).
// ---------------------------------------------------------------------------

const startSupportSchema = z.object({
  tenantId: z.string().regex(/^[A-Za-z0-9_-]{1,64}$/),
  reason: z.string().trim().min(3).max(300),
  mode: z.enum(['SUPPORT', 'CONSOLE']).default('SUPPORT'),
});

// POST /api/system/support/start
router.post(
  '/support/start',
  asyncHandler(async (req, res) => {
    const { tenantId, reason, mode } = startSupportSchema.parse(req.body);
    const jwt = req.jwtPayload!;
    const session = await supportSessionService.start(
      { uid: jwt.userId, email: jwt.email },
      tenantId,
      reason,
      mode,
      req.ip,
    );
    res.json({ success: true, data: session });
  })
);

// POST /api/system/support/stop — idempotent (no active session → null)
router.post(
  '/support/stop',
  asyncHandler(async (req, res) => {
    const jwt = req.jwtPayload!;
    const session = await supportSessionService.stop({ uid: jwt.userId, email: jwt.email }, req.ip);
    res.json({ success: true, data: session });
  })
);

// GET /api/system/support/status — the operator's active session, or null
router.get(
  '/support/status',
  asyncHandler(async (req, res) => {
    const session = await supportSessionService.status(req.jwtPayload!.userId);
    res.json({ success: true, data: session });
  })
);

// ---------------------------------------------------------------------------
// Platform audit viewer — the same top-level platform_audit_logs the retired
// hirobase portal wrote, now filterable in-app. Rows from BOTH eras render:
// legacy ones carry superAdminId, in-app ones actorId/actorEmail.
// ---------------------------------------------------------------------------

// GET /api/system/audit?category=&tenantId=&actor=&action=&startDate=&endDate=&page=&limit=
router.get(
  '/audit',
  asyncHandler(async (req, res) => {
    const q = req.query;
    const str = (v: unknown) => (typeof v === 'string' && v ? v : undefined);
    const data = await auditService.list({
      page: q.page ? Number(q.page) : undefined,
      limit: q.limit ? Number(q.limit) : undefined,
      category: str(q.category),
      tenantId: str(q.tenantId),
      actor: str(q.actor),
      action: str(q.action),
      startDate: str(q.startDate),
      endDate: str(q.endDate),
    });
    res.json({ success: true, data });
  })
);

// ---------------------------------------------------------------------------
// Platform API keys — hashed bearer credentials for external services calling
// the platform admin API (accepted by /api/super-admin/* alongside the legacy
// portal JWT). Only sha256(raw) is stored; the raw key is shown ONCE at
// creation/rotation. Audit rows carry the display fingerprint, never the key.
// ---------------------------------------------------------------------------

// GET /api/system/api-keys — active keys (fingerprint + status + last-used)
router.get(
  '/api-keys',
  asyncHandler(async (_req, res) => {
    const data = await apiKeyService.list();
    res.json({ success: true, data });
  })
);

// POST /api/system/api-keys — create; the response's `raw` appears exactly once
const createApiKeySchema = z.object({ name: z.string().trim().min(2).max(60) });
router.post(
  '/api-keys',
  asyncHandler(async (req, res) => {
    const { name } = createApiKeySchema.parse(req.body);
    const jwt = req.jwtPayload!;
    const key = await apiKeyService.create(name, { uid: jwt.userId, email: jwt.email });
    logSystemEventFromReq(req, {
      category: AuditCategory.API_KEY,
      action: 'CREATE',
      newValue: { id: key.id, name: key.name, fingerprint: key.fingerprint },
    });
    res.json({ success: true, data: key });
  })
);

const apiKeyIdSchema = z.object({ id: z.string().min(1).max(64) });

// POST /api/system/api-keys/:id/revoke — idempotent tombstone
router.post(
  '/api-keys/:id/revoke',
  asyncHandler(async (req, res) => {
    const { id } = apiKeyIdSchema.parse(req.params);
    const jwt = req.jwtPayload!;
    const key = await apiKeyService.revoke(id, {
      uid: jwt.userId,
      email: jwt.email,
    });
    logSystemEventFromReq(req, {
      category: AuditCategory.API_KEY,
      action: 'REVOKE',
      newValue: { id: key.id, name: key.name, fingerprint: key.fingerprint },
    });
    res.json({ success: true, data: key });
  })
);

// POST /api/system/api-keys/:id/rotate — revoke + reissue same name; new raw once
router.post(
  '/api-keys/:id/rotate',
  asyncHandler(async (req, res) => {
    const { id } = apiKeyIdSchema.parse(req.params);
    const jwt = req.jwtPayload!;
    const key = await apiKeyService.rotate(id, {
      uid: jwt.userId,
      email: jwt.email,
    });
    logSystemEventFromReq(req, {
      category: AuditCategory.API_KEY,
      action: 'ROTATE',
      newValue: { rotatedId: id, newId: key.id, name: key.name, fingerprint: key.fingerprint },
    });
    res.json({ success: true, data: key });
  })
);

// GET /api/system/email-config — masked email-provider credentials
router.get(
  '/email-config',
  asyncHandler(async (_req, res) => {
    const config = await emailConfigService.get();
    res.json({ success: true, data: config });
  })
);

// PUT /api/system/email-config — upsert (absent = keep, empty string = clear)
const updateEmailConfigSchema = z.object({
  provider: z.string().max(40).optional(),
  apiKey: z.string().max(500).optional(),
  fromEmail: z.string().email().or(z.literal('')).optional(),
  fromName: z.string().max(80).optional(),
  emailCost: z.number().min(0).optional(),
});

router.put(
  '/email-config',
  asyncHandler(async (req, res) => {
    const input = updateEmailConfigSchema.parse(req.body);
    const before = await emailConfigService.get(); // masked — safe to log
    const config = await emailConfigService.update(input);
    logSystemEventFromReq(req, {
      category: AuditCategory.PLATFORM_CONFIG,
      action: 'EMAIL_CONFIG_UPDATE',
      previousValue: before,
      newValue: config, // masked read-shape; raw apiKey never logged
    });
    res.json({ success: true, data: config });
  })
);

// POST /api/system/email-config/test — send a REAL test email to `to` through
// the stored provider credentials (Resend today). Returns { ok, message }.
const testEmailSchema = z.object({ to: z.string().email() });
router.post(
  '/email-config/test',
  asyncHandler(async (req, res) => {
    const { to } = testEmailSchema.parse(req.body);
    const result = await emailConfigService.testEmail(to);
    res.json({ success: true, data: result });
  })
);

// ---------------------------------------------------------------------------
// The PLATFORM (central) SMS gateway — platform_config/singleton.smsGatewayKeys.
//
// The account every store sends through unless it has set its own keys, and
// where the platform-wide ACTIVE PROVIDER (Hubtel or BMS) is chosen. It had no
// in-app surface before (only the hirobase-admin super-admin portal), so a
// SYSTEM_ADMIN could neither set the central keys nor switch providers when
// Hubtel lagged from the app. That is what this fixes.
// ---------------------------------------------------------------------------

// GET /api/system/sms-gateway — masked central SMS credentials + per-provider
// "has credentials" flags. Raw keys are never returned.
router.get(
  '/sms-gateway',
  asyncHandler(async (_req, res) => {
    const config = await platformConfigService.getSmsConfig();
    res.json({ success: true, data: config });
  })
);

// PUT /api/system/sms-gateway — upsert (absent = keep, empty string = clear).
// `provider` is the platform-wide active-provider switch. Leaving the gateway
// enabled on a provider with no credentials 409s in the service. Also carries
// the central SMS pricing (base cost, resell price, min top-up).
const updateSmsGatewaySchema = z.object({
  provider: z.enum(['HUBTEL', 'BMS']).optional(),
  isEnabled: z.boolean().optional(),
  hubtelClientId: z.string().max(200).optional(),
  hubtelClientSecret: z.string().max(200).optional(),
  hubtelSenderId: z.string().max(11).optional(),
  bmsApiKey: z.string().max(200).optional(),
  bmsSenderId: z.string().max(11).optional(),
  gatewayBaseCost: z.number().min(0).optional(),
  resellPrice: z.number().min(0).optional(),
  minTopUpAmount: z.number().min(0).optional(),
});

router.put(
  '/sms-gateway',
  asyncHandler(async (req, res) => {
    const input = updateSmsGatewaySchema.parse(req.body);
    const config = await platformConfigService.updateSmsConfig(input, req.user!.id);
    logSystemEventFromReq(req, {
      category: AuditCategory.PLATFORM_CONFIG,
      action: 'SMS_GATEWAY_UPDATE',
      newValue: { fields: Object.keys(input) }, // never log the raw keys
    });
    res.json({ success: true, data: config });
  })
);

// POST /api/system/sms-gateway/test — send a REAL test SMS through the active
// provider's central credentials. Normalised to { ok, message } like the
// Paystack test card expects; config errors surface as ok:false, not a 4xx.
const testSmsGatewaySchema = z.object({ to: z.string().trim().min(6) });
router.post(
  '/sms-gateway/test',
  asyncHandler(async (req, res) => {
    const { to } = testSmsGatewaySchema.parse(req.body);
    try {
      const result = await platformConfigService.testSms(to, req.user!.id);
      res.json({
        success: true,
        data: {
          ok: result.success === true,
          message: result.success
            ? `The active provider accepted the test SMS to ${to}. Confirm the handset received it.`
            : result.errorMessage || 'The provider rejected the test SMS.',
        },
      });
    } catch (e) {
      res.json({ success: true, data: { ok: false, message: (e as Error).message } });
    }
  })
);

// POST /api/system/sms-wallet/manual-topup — credit the CURRENT tenant's SMS
// wallet for an OFFLINE payment (bank transfer, momo, cash). Platform staff only,
// no Paystack; an optional note and proof-of-payment image URL record why.
const manualTopUpSchema = z.object({
  amount: z.number().positive(),
  note: z.string().max(500).optional(),
  proofUrl: z.string().url().max(1000).optional(),
  // Which wallet to credit — only meaningful (and only allowed) in separate mode.
  walletKey: z.enum(['wallet', 'email', 'ai']).optional(),
});
router.post(
  '/sms-wallet/manual-topup',
  asyncHandler(async (req, res) => {
    const input = manualTopUpSchema.parse(req.body);
    if (input.walletKey && input.walletKey !== 'wallet') {
      const mode = await smsConfigService.getWalletMode();
      if (mode !== 'separate') {
        res.status(400).json({
          success: false,
          message: 'Per-service wallets are not enabled (wallet mode is unified)',
        });
        return;
      }
    }
    const result = await smsWalletService.manualTopUp(input, req.user!.id, req.ip);
    logSystemEventFromReq(req, {
      category: AuditCategory.WALLET,
      action: 'MANUAL_TOPUP',
      newValue: {
        amount: input.amount,
        note: input.note,
        proofUrl: input.proofUrl,
        walletKey: input.walletKey ?? 'wallet',
      },
    });
    res.json({ success: true, data: result });
  })
);

// ---------------------------------------------------------------------------
// The PLATFORM (central) Paystack gateway — platform_config/singleton.
//
// This is the account Sheez collects into when a store is set to "Use
// Sheez's account", and the account Automatic Payouts sweeps OUT of. It is
// PLATFORM-WIDE, not per-tenant — quite different from the "Payments — Paystack"
// card, which holds a single store's OWN keys.
//
// It previously had no in-app surface at all (only the separate hirobase-admin
// super-admin portal), so nobody could set it from here — which meant the guard
// that (correctly) refuses to switch a store to CENTRAL with no central keys was
// impossible to clear. That is what this exists to fix.
// ---------------------------------------------------------------------------

// GET /api/system/paystack-gateway — masked central gateway credentials.
//
// Also reports `isTestMode`. Paystack TEST keys pass every "are these usable?"
// check — GET /balance succeeds, the Test button goes green — but a store
// collecting through them cannot take a real payment. Surfacing it lets the UI
// disable "Use Sheez's account" up front instead of letting someone discover
// it after their customers stop being able to pay. Derived from the raw keys; the
// raw values themselves are NEVER returned.
router.get(
  '/paystack-gateway',
  asyncHandler(async (_req, res) => {
    const [masked, raw] = await Promise.all([
      platformConfigService.getPaystackConfig(),
      platformConfigService.getPaystackConfigRaw(),
    ]);
    const isTestMode = !!(
      raw.publicKey?.startsWith('pk_test_') || raw.secretKey?.startsWith('sk_test_')
    );
    res.json({ success: true, data: { ...masked, isTestMode } });
  })
);

// PUT /api/system/paystack-gateway — upsert (absent = keep, empty string = clear)
const updatePaystackGatewaySchema = z.object({
  isEnabled: z.boolean().optional(),
  publicKey: z.string().max(200).optional(),
  secretKey: z.string().max(200).optional(),
  webhookSecret: z.string().max(200).optional(),
});

router.put(
  '/paystack-gateway',
  asyncHandler(async (req, res) => {
    const input = updatePaystackGatewaySchema.parse(req.body);
    const config = await platformConfigService.updatePaystackConfig(input, req.user!.id);
    res.json({ success: true, data: config });
  })
);

// POST /api/system/paystack-gateway/test — side-effect-free GET /balance against
// the stored central secret key. Proves the key is live before any store is
// pointed at it.
//
// platformConfigService.testPaystack() answers `{ success, message }` (the shape
// the super-admin portal consumes), but every System Console test card parses
// `{ ok, message }`. Left unmapped, `ok` is absent → false → a PASSING test renders
// red with an error icon. Normalise here rather than changing the shared service,
// which hirobase-admin also calls.
router.post(
  '/paystack-gateway/test',
  asyncHandler(async (req, res) => {
    const result = await platformConfigService.testPaystack(req.user!.id);
    res.json({
      success: true,
      data: { ok: result.success === true, message: result.message },
    });
  })
);

// POST /api/system/paystack-gateway/transfer-check
//
// "Can this account actually PAY OUT?" — a different question from "are the keys
// valid". Paystack only lets a business initiate third-party transfers once it has
// been approved for Transfers, and that approval is invisible to the API until you
// try. GET /balance succeeds either way.
//
// Proves it WITHOUT MOVING MONEY: attempt a transfer for far MORE than the account
// holds. If Transfers is not approved, Paystack rejects on permission. If it is,
// Paystack rejects on insufficient balance. Either way the transfer cannot go
// through, and the rejection reason is the answer.
//
// What it cannot prove: whether transfer OTP is disabled. That only shows up on a
// real transfer (Paystack answers `status: 'otp'`), so it is called out in the
// message rather than silently assumed.
//
// AND THE COROLLARY THAT BIT US (2026-07-13): an insufficient-balance rejection
// answers the PERMISSION question and nothing else — it is also the exact state in
// which no payout can ever succeed. Paystack Ghana auto-settles collections to the
// bank unless the business is on "Manual payouts", so the balance sits at zero, this
// probe reports a cheerful green, and every sweep fails. Hence `funded`/`severity`:
// `ok` still answers "are Transfers permitted", but an empty balance is a WARNING,
// never a bare pass.
const TRANSFERS_DISABLED_RE =
  /third party payout|not allowed to (perform|initiate) transfer|transfer.*not (available|enabled)|starter business|cannot initiate/i;
const INSUFFICIENT_RE =
  /insufficient|balance is not enough|not enough balance|exceeds your balance/i;

// Paystack caps a single transfer (GHS 50,000 at time of writing). Hitting that cap
// is itself PROOF that transfers are permitted — an account that is not approved is
// refused on permission long before the amount is ever considered. The first version
// of this probe overshot the balance by GHS 100,000, which tripped the cap instead of
// the balance check and reported "inconclusive". The probe now overshoots by the
// smallest possible margin, but the cap is still recognised as a pass in case an
// account's balance is itself near the limit.
const MAX_TRANSFER_RE =
  /maximum you may send|single transfer at this time|exceeds the maximum|transfer limit/i;

router.post(
  '/paystack-gateway/transfer-check',
  asyncHandler(async (_req, res) => {
    const central = await platformConfigService.getPaystackConfigRaw();
    if (!central.secretKey) {
      res.json({
        success: true,
        data: {
          ok: false,
          severity: 'error',
          funded: false,
          message: 'No secret key on file for the platform gateway.',
        },
      });
      return;
    }

    const payout = await payoutConfigService.get();
    const recipientCode = payout.momo?.recipientCode;
    if (!recipientCode) {
      res.json({
        success: true,
        data: {
          ok: false,
          severity: 'error',
          funded: false,
          message:
            'Add the payout mobile-money number first — a Paystack recipient is needed to test a transfer.',
        },
      });
      return;
    }

    // Current balance, so we can deliberately overshoot it — and so we can say
    // whether the account can fund anything at all.
    const bal = await paystackService.getBalance(central.secretKey);
    if (!bal.success) {
      res.json({
        success: true,
        data: {
          ok: false,
          severity: 'error',
          funded: false,
          message: `Could not read the Paystack balance: ${bal.errorMessage}`,
        },
      });
      return;
    }
    const availableCents = bal.availableCents ?? 0;
    const currency = bal.currency ?? 'GHS';

    // A transfer costs `amount + TRANSFER_FEE_CENTS`, so a balance at or below the
    // fee cannot send even one pesewa. This is the funded/unfunded line.
    const funded = availableCents > TRANSFER_FEE_CENTS;
    const unfundedNote =
      `BUT the Paystack balance is ${currency} ${(availableCents / 100).toFixed(2)}, so every payout will fail: ` +
      `a transfer needs balance ≥ amount + ${currency} ${(TRANSFER_FEE_CENTS / 100).toFixed(2)} fee. ` +
      'Paystack Ghana auto-settles collections to your bank (T+1) by default, so the Paystack balance stays empty. ' +
      'Ask support@paystack.com to switch this business to "Manual payouts" so GHS collections settle into the ' +
      'Paystack balance, or keep a manual top-up float.';

    // Overshoot the balance by the SMALLEST possible margin (1 pesewa), so the only
    // thing that can reject it is insufficient balance. Overshooting by a large
    // amount trips Paystack's per-transfer cap (GHS 50,000) first, which answers a
    // different question and made this probe report "inconclusive".
    //
    // Floor at GHS 1, because Paystack rejects sub-minimum amounts and on a zero
    // balance (the normal case before any order lands) 1 pesewa would be refused for
    // being too SMALL rather than too much — a different answer to the one we want.
    //
    // The floor must never let the probe actually succeed: if the balance is at least
    // GHS 1, `balance + 1` clears the minimum on its own and the floor is not used,
    // so the amount always exceeds the balance. Asserted below rather than reasoned
    // about — this check advertises that it moves NO money, so a bug here would move
    // real money.
    const probeCents = Math.max(availableCents + 1, 100);
    if (probeCents <= availableCents) {
      res.json({
        success: true,
        data: {
          ok: false,
          severity: 'error',
          funded,
          availableCents,
          currency,
          message:
            'Safety check failed: the probe amount would not exceed the balance, so it could ' +
            'actually send money. Refusing to run.',
        },
      });
      return;
    }
    try {
      const r = await fetch('https://api.paystack.co/transfer', {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${central.secretKey}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          source: 'balance',
          amount: probeCents,
          recipient: recipientCode,
          currency,
          reason: 'sheez payout readiness check',
          reference: `transfer-check-${Date.now()}`,
        }),
      });
      const body: any = await r.json().catch(() => ({}));

      if (r.ok && body?.status) {
        // Should be impossible — we asked for more than the balance. If Paystack
        // accepted it anyway, transfers plainly work, but say so loudly: a real
        // transfer may now be queued, which this check promised would not happen.
        const st = body?.data?.status;
        res.json({
          success: true,
          data: {
            ok: true,
            severity: 'warning',
            funded,
            availableCents,
            currency,
            message:
              `Transfers work — but Paystack ACCEPTED the probe (status "${st}") even though it ` +
              `exceeded the balance. A real transfer may be queued: check the Paystack dashboard.`,
          },
        });
        return;
      }

      const msg: string = body?.message || `HTTP ${r.status}`;
      if (TRANSFERS_DISABLED_RE.test(msg)) {
        res.json({
          success: true,
          data: {
            ok: false,
            severity: 'error',
            funded,
            availableCents,
            currency,
            message:
              `Transfers are NOT enabled on this Paystack account — payouts cannot run. ` +
              `Enable Transfers in the Paystack dashboard. (Paystack said: "${msg}")`,
          },
        });
        return;
      }
      // Hitting the per-transfer cap PROVES transfers are permitted: an unapproved
      // account is refused on permission long before the amount is considered.
      if (MAX_TRANSFER_RE.test(msg)) {
        res.json({
          success: true,
          data: {
            ok: true,
            severity: funded ? 'ok' : 'warning',
            funded,
            availableCents,
            currency,
            message:
              `Transfers ARE enabled — Paystack rejected the test on its per-transfer limit, not on ` +
              `permission, and no money moved. (Paystack said: "${msg}") ` +
              (funded ? '' : `${unfundedNote} `) +
              `Note: this cannot prove transfer OTP is switched off — if it is still on, the first ` +
              `real payout will sit unconfirmed.`,
          },
        });
        return;
      }
      if (INSUFFICIENT_RE.test(msg)) {
        // The PERMISSION answer is yes. But this is also, word for word, what a
        // completely empty account says — so an unfunded balance is a WARNING here,
        // never the bare green tick it used to be.
        res.json({
          success: true,
          data: {
            ok: true,
            severity: funded ? 'ok' : 'warning',
            funded,
            availableCents,
            currency,
            message:
              `Transfers ARE enabled — Paystack rejected the test on balance, not on permission, and no money moved. ` +
              (funded
                ? `Available: ${currency} ${(availableCents / 100).toFixed(2)}. `
                : `${unfundedNote} `) +
              `Note: this cannot prove transfer OTP is switched off — if it is still on, the first real sweep will sit unconfirmed.`,
          },
        });
        return;
      }
      res.json({
        success: true,
        data: {
          ok: false,
          severity: 'error',
          funded,
          availableCents,
          currency,
          message: `Inconclusive — Paystack rejected the test for an unrecognised reason: "${msg}"`,
        },
      });
    } catch (e: any) {
      res.json({
        success: true,
        data: {
          ok: false,
          severity: 'error',
          funded,
          availableCents,
          currency,
          message: `Transfer check failed: ${e?.message}`,
        },
      });
    }
  })
);

// Compose the full costs payload: SMS (byte-identical block), email, WhatsApp,
// AI — each with central price, per-tenant override and the effective charge.
async function messageCostsPayload() {
  const [sms, email, channel, ai] = await Promise.all([
    smsConfigService.getCostConfig(),
    emailConfigService.get(),
    smsConfigService.getChannelCostConfig(),
    platformConfigService.getAiProviderConfig(),
  ]);
  return {
    sms,
    email: { cost: email.emailCost },
    whatsapp: channel.whatsapp,
    ai: {
      sellPrice: ai.sellPrice,
      baseCost: ai.baseCost,
      override: channel.aiCostOverride,
      effective: channel.aiCostOverride ?? ai.sellPrice,
    },
  };
}

// GET /api/system/message-costs — per-tenant SMS/email/WhatsApp/AI wallet costs
router.get(
  '/message-costs',
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await messageCostsPayload() });
  })
);

// PUT /api/system/message-costs — set the per-tenant overrides + email cost.
// Nullable overrides: null clears back to the central price. All are what a
// send/action charges the messaging wallet.
const updateMessageCostsSchema = z.object({
  smsResellPriceOverride: z.number().min(0).nullable().optional(),
  emailCost: z.number().min(0).optional(),
  whatsappResellPriceOverride: z.number().min(0).nullable().optional(),
  aiCostOverride: z.number().min(0).nullable().optional(),
});

router.put(
  '/message-costs',
  asyncHandler(async (req, res) => {
    const input = updateMessageCostsSchema.parse(req.body);
    if (input.smsResellPriceOverride !== undefined) {
      await smsConfigService.setResellPriceOverride(input.smsResellPriceOverride);
    }
    if (input.emailCost !== undefined) {
      await emailConfigService.update({ emailCost: input.emailCost });
    }
    if (input.whatsappResellPriceOverride !== undefined) {
      await smsConfigService.setWhatsappResellPriceOverride(
        input.whatsappResellPriceOverride
      );
    }
    if (input.aiCostOverride !== undefined) {
      await smsConfigService.setAiCostOverride(input.aiCostOverride);
    }
    logSystemEventFromReq(req, {
      category: AuditCategory.PLATFORM_CONFIG,
      action: 'MESSAGE_COSTS_UPDATE',
      newValue: input,
    });
    res.json({ success: true, data: await messageCostsPayload() });
  })
);

// ---------------------------------------------------------------------------
// Wallet mode (platform-wide): 'unified' (default — every metered channel
// debits the original messaging wallet) or 'separate' (EMAIL and AI route to
// their own wallet docs). Absent field = unified = today's behaviour.
// ---------------------------------------------------------------------------

// GET /api/system/wallet-mode
router.get(
  '/wallet-mode',
  asyncHandler(async (_req, res) => {
    const mode = await smsConfigService.getWalletMode();
    res.json({ success: true, data: { walletMode: mode } });
  })
);

// PUT /api/system/wallet-mode
const walletModeSchema = z.object({ walletMode: z.enum(['unified', 'separate']) });
router.put(
  '/wallet-mode',
  asyncHandler(async (req, res) => {
    const { walletMode } = walletModeSchema.parse(req.body);
    const before = await smsConfigService.getWalletMode();
    const mode = await smsConfigService.setWalletMode(walletMode);
    logSystemEventFromReq(req, {
      category: AuditCategory.PLATFORM_CONFIG,
      action: 'WALLET_MODE_UPDATE',
      previousValue: { walletMode: before },
      newValue: { walletMode: mode },
    });
    res.json({ success: true, data: { walletMode: mode } });
  })
);

// ---------------------------------------------------------------------------
// WhatsApp (waapi) — the console tab's read model. The central gateway token
// lives in platform_config/singleton.waapiConfig (masked here, never raw); the
// per-tenant instance/overrides live on the acting tenant's sms_config doc.
// All MUTATIONS stay on /api/sms/config/whatsapp/* (SYSTEM_ADMIN-gated there).
// ---------------------------------------------------------------------------

// GET /api/system/whatsapp-gateway
router.get(
  '/whatsapp-gateway',
  asyncHandler(async (_req, res) => {
    const data = await smsConfigService.getWhatsappAdminBundle();
    res.json({ success: true, data });
  })
);

// ---------------------------------------------------------------------------
// The PLATFORM AI provider — platform_config/singleton.aiProviderKeys.
//
// One provider+key for the whole platform (OCR customer import today). The
// sell price is what a metered AI action charges a tenant's wallet; the base
// cost is margin context only. Keys come back masked, never raw.
// ---------------------------------------------------------------------------

// GET /api/system/ai-config — masked platform AI provider credentials + pricing
router.get(
  '/ai-config',
  asyncHandler(async (_req, res) => {
    const config = await platformConfigService.getAiProviderConfig();
    res.json({ success: true, data: config });
  })
);

// PUT /api/system/ai-config — upsert (absent = keep, empty apiKey = clear)
const updateAiConfigSchema = z.object({
  provider: z.enum(['OPENAI', 'ANTHROPIC', 'GEMINI']).optional(),
  isEnabled: z.boolean().optional(),
  apiKey: z.string().max(300).optional(),
  model: z.string().max(80).optional(),
  sellPrice: z.number().min(0).optional(),
  baseCost: z.number().min(0).optional(),
});

router.put(
  '/ai-config',
  asyncHandler(async (req, res) => {
    const input = updateAiConfigSchema.parse(req.body);
    const config = await platformConfigService.updateAiProviderConfig(
      input,
      req.user!.id
    );
    res.json({ success: true, data: config });
  })
);

// POST /api/system/ai-config/test — ping the configured provider with the
// stored key. Normalised to { ok, message } like the other test cards; config
// errors surface as ok:false, not a 4xx.
router.post(
  '/ai-config/test',
  asyncHandler(async (req, res) => {
    try {
      const result = await platformConfigService.testAiProvider(req.user!.id);
      res.json({
        success: true,
        data: { ok: result.success === true, message: result.message },
      });
    } catch (e) {
      res.json({ success: true, data: { ok: false, message: (e as Error).message } });
    }
  })
);

// ---------------------------------------------------------------------------
// Tenant subscription management — the current store's trial/subscription is
// set HERE, by platform staff, not by the tenant (the tenant's own surface is
// read-and-pay-only at /api/subscription). Saving this for the first time is
// what turns expiry enforcement ON for the store.
// ---------------------------------------------------------------------------

// GET /api/system/subscription — same summary the tenant page renders, so the
// editor can show exactly what the store sees.
router.get(
  '/subscription',
  asyncHandler(async (req, res) => {
    // Optional ?branchId= targets one branch's line when the store bills
    // PER_BRANCH; omitted = the active branch / the tenant-wide line.
    const branchId = typeof req.query.branchId === 'string' ? req.query.branchId : undefined;
    const data = await tenantSubscriptionService.getSummary(req.tenantId!, branchId, { staff: true });
    res.json({ success: true, data });
  })
);

// POST /api/system/subscription/extension — give the current store more time
// to pay (an extension ON CREDIT). Access continues to the end of `until`, the
// paid-up date stays where it is, and the banner + reminders keep asking for
// the money until a payment clears it. Sending it again changes the end date.
const extensionSchema = z.object({
  branchId: z.string().min(1).max(64).optional(),
  // Inline rather than `isoDay`, which is declared further down this module.
  until: z.string().regex(/^\d{4}-\d{2}-\d{2}$/, 'Use YYYY-MM-DD'),
  note: z.string().trim().max(300).nullable().optional(),
});
router.post(
  '/subscription/extension',
  asyncHandler(async (req, res) => {
    const input = extensionSchema.parse(req.body ?? {}) as {
      branchId?: string;
      until: string;
      note?: string | null;
    };
    const data = await tenantSubscriptionService.grantExtension(
      input,
      req.jwtPayload?.email ?? null,
    );
    logSystemEventFromReq(req, {
      category: AuditCategory.SUBSCRIPTION,
      action: 'SUBSCRIPTION_EXTENSION_GRANT',
      newValue: { ...input, owedFrom: data.extension?.owedFrom ?? null },
    });
    res.json({ success: true, data });
  })
);

// POST /api/system/subscription/extension/end — end it now. A store already
// past its grace window is paused at once; that is what ending means. A POST,
// not a DELETE: staff RBAC maps DELETE to the `delete` grant, and ending an
// extension is an edit to the store's line, not the removal of a record.
router.post(
  '/subscription/extension/end',
  asyncHandler(async (req, res) => {
    const schema = z.object({ branchId: z.string().min(1).max(64).optional() });
    const { branchId } = schema.parse(req.body ?? {}) as { branchId?: string };
    const data = await tenantSubscriptionService.endExtension({ branchId });
    logSystemEventFromReq(req, {
      category: AuditCategory.SUBSCRIPTION,
      action: 'SUBSCRIPTION_EXTENSION_END',
      newValue: { branchId: branchId ?? null },
    });
    res.json({ success: true, data });
  })
);

// PUT /api/system/subscription — set TRIAL (trial end date) or SUBSCRIPTION
// (period start + end), plus renewal prices and the warn/grace enforcement
// config. Dates are date-only (YYYY-MM-DD): ends cover the whole day (23:59:59
// UTC — Ghana is UTC), starts begin at midnight.
const isoDay = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, 'Use YYYY-MM-DD');
const updateSubscriptionSchema = z
  .object({
    mode: z.enum(['TRIAL', 'SUBSCRIPTION']),
    // Required (and only allowed) when the store bills PER_BRANCH.
    branchId: z.string().min(1).max(64).optional(),
    trialEndsAt: isoDay.optional(),
    periodStart: isoDay.optional(),
    periodEnd: isoDay.optional(),
    billingCycle: z.enum(['MONTHLY', 'ANNUAL']).default('MONTHLY'),
    monthlyPrice: z.number().min(0).nullable().optional(),
    // Smallest purchasable renewal, in months (default 1 = unchanged behaviour).
    minMonths: z.number().int().min(1).max(60).default(1),
    warnDays: z.number().int().min(0).max(90).default(7),
    graceDays: z.number().int().min(0).max(90).default(7),
    warnMessage: z.string().max(300).nullable().optional(),
  })
  .superRefine((v, ctx) => {
    if (v.mode === 'TRIAL' && !v.trialEndsAt) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        path: ['trialEndsAt'],
        message: 'Trial end date is required',
      });
    }
    if (v.mode === 'SUBSCRIPTION') {
      if (!v.periodStart) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          path: ['periodStart'],
          message: 'Subscription start date is required',
        });
      }
      if (!v.periodEnd) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          path: ['periodEnd'],
          message: 'Subscription end date is required',
        });
      }
      if (v.periodStart && v.periodEnd && v.periodEnd <= v.periodStart) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          path: ['periodEnd'],
          message: 'End date must be after the start date',
        });
      }
    }
  });

router.put(
  '/subscription',
  asyncHandler(async (req, res) => {
    // Cast: this repo's zod/TS pairing infers parsed fields as optional (see the
    // identical pattern in super-admin routes); the schema guarantees the shape.
    const input = updateSubscriptionSchema.parse(req.body) as SetSubscriptionInput;
    const data = await tenantSubscriptionService.setSubscription(input);
    logSystemEventFromReq(req, {
      category: AuditCategory.SUBSCRIPTION,
      action: 'SUBSCRIPTION_SET',
      newValue: input,
    });
    res.json({ success: true, data });
  })
);

// ---------------------------------------------------------------------------
// Grace-period SMS reminders.
//
// PLATFORM-WIDE, not store-scoped: these routes are about every lapsed store at
// once, so unlike the rest of this section they deliberately IGNORE the acting
// tenant and take an explicit `tenantId` where they need one. They sit under
// /system/subscription/*, so the staff-RBAC catalog already maps them to the
// `subscription` section — no catalog change needed.
// ---------------------------------------------------------------------------

// GET /api/system/subscription/reminders/config
router.get(
  '/subscription/reminders/config',
  asyncHandler(async (_req, res) => {
    const data = await graceReminderService.getConfig();
    res.json({ success: true, data });
  })
);

// PUT /api/system/subscription/reminders/config
const reminderConfigSchema = z.object({
  enabled: z.boolean().optional(),
  senderId: z.string().trim().min(1).max(11).optional(),
  cadenceDays: z.number().int().min(1).max(30).optional(),
  template: z.string().trim().min(1).max(480).optional(),
  finalTemplate: z.string().trim().min(1).max(480).optional(),
});

router.put(
  '/subscription/reminders/config',
  asyncHandler(async (req, res) => {
    const input = reminderConfigSchema.parse(req.body ?? {});
    const data = await graceReminderService.updateConfig(input, req.jwtPayload?.email ?? null);
    logSystemEventFromReq(req, {
      category: AuditCategory.SUBSCRIPTION,
      action: 'GRACE_SMS_CONFIG_SET',
      newValue: input,
    });
    res.json({ success: true, data });
  })
);

// GET /api/system/subscription/reminders/due — every store in grace right now,
// with what the engine will do about it (and why it will do nothing).
router.get(
  '/subscription/reminders/due',
  asyncHandler(async (_req, res) => {
    const data = await graceReminderService.listDueStores();
    res.json({ success: true, data });
  })
);

// GET /api/system/subscription/reminders/log?tenantId=&status=&limit=
router.get(
  '/subscription/reminders/log',
  asyncHandler(async (req, res) => {
    const q = req.query;
    const data = await graceReminderService.listLog({
      tenantId: typeof q.tenantId === 'string' && q.tenantId ? q.tenantId : undefined,
      status:
        q.status === 'SENT' || q.status === 'FAILED' || q.status === 'SKIPPED'
          ? q.status
          : undefined,
      limit: q.limit ? Number(q.limit) : undefined,
    });
    res.json({ success: true, data });
  })
);

// POST /api/system/subscription/reminders/log/:id/delivery — ask the provider
// what became of a message. A SENT row only means the provider ACCEPTED it;
// mNotify returns a campaign id for messages it then fails to deliver.
router.post(
  '/subscription/reminders/log/:id/delivery',
  asyncHandler(async (req, res) => {
    const data = await graceReminderService.refreshDelivery(String(req.params.id));
    res.json({ success: true, data });
  })
);

// POST /api/system/subscription/reminders/preview — what the template renders
// to for a real store, with its SMS part count (the cost of a wording change).
router.post(
  '/subscription/reminders/preview',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      tenantId: z.string().min(1).max(64),
      template: z.string().max(480).optional(),
    });
    const { tenantId, template } = schema.parse(req.body ?? {});
    const data = await graceReminderService.preview(tenantId, template);
    res.json({ success: true, data });
  })
);

// GET /api/system/subscription/reminders/gateway — "can this gateway send?".
// Side-effect-free: verifies the platform API key against the provider and
// reports whether the reminder sender ID matches the one the provider has on
// file, which is the failure nobody can diagnose from a bare HTTP 401.
router.get(
  '/subscription/reminders/gateway',
  asyncHandler(async (_req, res) => {
    const data = await graceReminderService.probeGateway();
    res.json({ success: true, data });
  })
);

// POST /api/system/subscription/reminders/test — send one to a number of the
// operator's choosing. Proves the sender id is registered with the provider,
// which is the single most likely thing to be wrong.
router.post(
  '/subscription/reminders/test',
  asyncHandler(async (req, res) => {
    const schema = z.object({ phone: z.string().min(9).max(20) });
    const { phone } = schema.parse(req.body ?? {});
    const data = await graceReminderService.sendTest(phone, req.jwtPayload?.email ?? null);
    logSystemEventFromReq(req, {
      category: AuditCategory.SUBSCRIPTION,
      action: 'GRACE_SMS_TEST',
      newValue: { phone },
    });
    res.json({ success: true, data });
  })
);

// POST /api/system/subscription/reminders/send — "Send now" for one store.
// Skips the cadence but NOT the grace window and NOT the once-per-day claim.
router.post(
  '/subscription/reminders/send',
  asyncHandler(async (req, res) => {
    const schema = z.object({ tenantId: z.string().min(1).max(64) });
    const { tenantId } = schema.parse(req.body ?? {});
    const data = await graceReminderService.runForTenant(tenantId, {
      force: true,
      trigger: 'MANUAL',
      actorEmail: req.jwtPayload?.email ?? null,
    });
    logSystemEventFromReq(req, {
      category: AuditCategory.SUBSCRIPTION,
      action: 'GRACE_SMS_SEND',
      tenantId,
      newValue: data,
    });
    res.json({ success: true, data });
  })
);

// POST /api/system/subscription/reminders/run — run the whole sweep by hand,
// exactly as the scheduler does (same claim, so it cannot double-send).
router.post(
  '/subscription/reminders/run',
  asyncHandler(async (req, res) => {
    const data = await graceReminderService.sweep();
    logSystemEventFromReq(req, {
      category: AuditCategory.SUBSCRIPTION,
      action: 'GRACE_SMS_SWEEP',
      newValue: { sent: data.sent, failed: data.failed, skipped: data.skipped },
    });
    res.json({ success: true, data });
  })
);

// POST /api/system/subscription/reminders/mute — stop chasing one store.
// `forRestOfGrace` / `until` PAUSE this lapse only (a renewal clears it);
// `excluded` is the standing "never text this store" that survives renewals.
// Both silence the final-day warning too — see the service comment.
const muteSchema = z
  .object({
    tenantId: z.string().min(1).max(64),
    excluded: z.boolean().optional(),
    forRestOfGrace: z.boolean().optional(),
    until: z.string().datetime().optional(),
    reason: z.string().trim().max(200).nullable().optional(),
  })
  .superRefine((v, ctx) => {
    if (v.excluded === undefined && !v.forRestOfGrace && !v.until) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: 'Say what to do: excluded, forRestOfGrace, or until.',
      });
    }
  });

router.post(
  '/subscription/reminders/mute',
  asyncHandler(async (req, res) => {
    const input = muteSchema.parse(req.body ?? {});
    const data = await graceReminderService.setMute(
      input.tenantId,
      {
        excluded: input.excluded,
        forRestOfGrace: input.forRestOfGrace,
        untilMs: input.until ? new Date(input.until).getTime() : undefined,
        reason: input.reason,
      },
      req.jwtPayload?.email ?? null,
    );
    logSystemEventFromReq(req, {
      category: AuditCategory.SUBSCRIPTION,
      action: 'GRACE_SMS_MUTE',
      tenantId: input.tenantId,
      newValue: input,
    });
    res.json({ success: true, data });
  })
);

// POST /api/system/subscription/reminders/unmute — resume immediately, lifting
// both the pause and the standing exclusion.
router.post(
  '/subscription/reminders/unmute',
  asyncHandler(async (req, res) => {
    const schema = z.object({ tenantId: z.string().min(1).max(64) });
    const { tenantId } = schema.parse(req.body ?? {});
    const data = await graceReminderService.clearMute(tenantId, req.jwtPayload?.email ?? null);
    logSystemEventFromReq(req, {
      category: AuditCategory.SUBSCRIPTION,
      action: 'GRACE_SMS_UNMUTE',
      tenantId,
    });
    res.json({ success: true, data });
  })
);

// GET /api/system/subscription/reminders/link/:tenantId — the store's renewal
// link, so staff can send it by hand (WhatsApp, a phone call) when SMS can't.
router.get(
  '/subscription/reminders/link/:tenantId',
  asyncHandler(async (req, res) => {
    const data = await renewalLinkService.urlFor(String(req.params.tenantId));
    res.json({ success: true, data });
  })
);

// POST /api/system/subscription/reminders/link/:tenantId/rotate — retire the
// current link and mint the next (a link shared with the wrong person).
router.post(
  '/subscription/reminders/link/:tenantId/rotate',
  asyncHandler(async (req, res) => {
    const tenantId = String(req.params.tenantId);
    const data = await renewalLinkService.rotate(tenantId);
    logSystemEventFromReq(req, {
      category: AuditCategory.SUBSCRIPTION,
      action: 'RENEWAL_LINK_ROTATE',
      tenantId,
    });
    res.json({ success: true, data });
  })
);

// ---------------------------------------------------------------------------
// Subscription payments — the PLATFORM-WIDE ledger (Console → Subscription →
// Payments). Every billing_payments row across every store, joined to the
// store and the subscription it extended, with proof-of-payment files and a
// staff note. Like the reminders above these ignore the acting tenant and take
// an explicit tenantId; the /subscription/* prefix keeps them in the
// `subscription` staff-RBAC section.
// ---------------------------------------------------------------------------

const PAYMENT_EVIDENCE_MIME = [...DEVICE_PHOTO_MIME, 'application/pdf'];
const paymentEvidenceUpload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 10 * 1024 * 1024, files: 1 },
  fileFilter: (_req, file, cb) => {
    if (PAYMENT_EVIDENCE_MIME.includes(file.mimetype.toLowerCase())) {
      cb(null, true);
    } else {
      cb(new Error('Images or PDF only — JPEG, PNG, WebP, GIF, HEIC or PDF'));
    }
  },
});
const paymentEvidenceUploadErrors = (
  err: Error,
  _req: Request,
  _res: Response,
  next: NextFunction,
) => {
  if (!err) return next();
  const tooBig = err instanceof multer.MulterError && err.code === 'LIMIT_FILE_SIZE';
  next(new AppError(400, tooBig ? 'That file is larger than 10MB' : err.message));
};

const paymentIdParam = z.object({ id: z.string().min(1).max(64) });
const paymentEvidenceParam = z.object({
  id: z.string().min(1).max(64),
  evidenceId: z.string().min(1).max(64),
});

const actorOf = (req: Request) => ({
  id: req.user!.id,
  email: req.jwtPayload?.email ?? null,
});

// GET /api/system/subscription/payments?tenantId=&status=&provider=&from=&to=&search=&includeTest=&limit=
router.get(
  '/subscription/payments',
  asyncHandler(async (req, res) => {
    const q = req.query;
    const str = (k: string) => (typeof q[k] === 'string' && (q[k] as string).trim() ? (q[k] as string).trim() : undefined);
    const status = str('status');
    const provider = str('provider');
    const data = await subscriptionPaymentsAdminService.list({
      tenantId: str('tenantId'),
      status: status === 'PENDING' || status === 'SUCCESS' || status === 'FAILED' ? status : undefined,
      provider: provider === 'PAYSTACK' || provider === 'MANUAL' ? provider : undefined,
      from: str('from'),
      to: str('to'),
      search: str('search'),
      includeTest: q.includeTest === 'true' || q.includeTest === '1',
      limit: q.limit ? Number(q.limit) : undefined,
    });
    res.json({ success: true, data });
  })
);

// POST /api/system/subscription/payments — record an OFFLINE payment (momo
// direct, bank transfer, cash). Applies the renewal through the same
// transaction a Paystack payment uses.
const recordPaymentSchema = z.object({
  tenantId: z.string().min(1).max(64),
  branchId: z.string().min(1).max(64).optional(),
  amount: z.number().positive(),
  termMonths: z.number().int().min(1).max(60),
  channel: z.enum(MANUAL_CHANNELS),
  paidAt: z.string().min(10).max(40).optional(),
  reference: z.string().trim().max(120).optional(),
  payerName: z.string().trim().max(120).optional(),
  payerEmail: z.string().trim().email().max(200).optional().or(z.literal('')),
  note: z.string().trim().max(2000).optional(),
  sendReceipt: z.boolean().optional(),
});
router.post(
  '/subscription/payments',
  asyncHandler(async (req, res) => {
    const input = recordPaymentSchema.parse(req.body ?? {}) as RecordManualPaymentInput;
    const data = await subscriptionPaymentsAdminService.recordManual(
      { ...input, payerEmail: input.payerEmail || undefined },
      actorOf(req),
    );
    logSystemEventFromReq(req, {
      category: AuditCategory.SUBSCRIPTION,
      action: 'SUBSCRIPTION_PAYMENT_RECORDED',
      tenantId: input.tenantId,
      newValue: {
        paymentId: data.payment.id,
        amount: input.amount,
        termMonths: input.termMonths,
        channel: input.channel,
        reference: data.payment.reference,
        paidAt: data.payment.paidAt,
      },
    });
    res.status(201).json({ success: true, data });
  })
);

// GET /api/system/subscription/reports?months=12 — MRR/ARR, what is at risk,
// cash collected vs recognized by month, by store, by method. Every figure is
// computed on read; see subscription-reports.service.ts for the definitions.
router.get(
  '/subscription/reports',
  asyncHandler(async (req, res) => {
    const months = req.query.months ? Number(req.query.months) : undefined;
    const data = await subscriptionReportsService.build({
      months: Number.isFinite(months) ? months : undefined,
    });
    res.json({ success: true, data });
  })
);

// GET /api/system/subscription/payments/targets?tenantId= — what the record
// form needs before it can name the line being paid (per-branch? which
// branches? the store's own renewal price as a default).
router.get(
  '/subscription/payments/targets',
  asyncHandler(async (req, res) => {
    const tenantId = typeof req.query.tenantId === 'string' ? req.query.tenantId.trim() : '';
    if (!tenantId) throw new AppError(400, 'tenantId is required');
    const data = await subscriptionPaymentsAdminService.billingTargets(tenantId);
    res.json({ success: true, data });
  })
);

// GET /api/system/subscription/payments/:id — one payment in full.
router.get(
  '/subscription/payments/:id',
  asyncHandler(async (req, res) => {
    const { id } = paymentIdParam.parse(req.params);
    const data = await subscriptionPaymentsAdminService.get(id);
    res.json({ success: true, data });
  })
);

// GET /api/system/subscription/payments/:id/receipt — the hirobase-branded PDF
// receipt for a PAID payment, as a download. The same document the customer is
// emailed on success, but built without touching the email sender: it is the
// only way to get a receipt at all while the platform Resend sender is
// unconfigured, and it never stamps `receiptSentAt` (nothing was sent).
// The service refuses a row that is not SUCCESS — a PDF stamped PAID for a
// pending payment is a document a store could hold us to.
router.get(
  '/subscription/payments/:id/receipt',
  asyncHandler(async (req, res) => {
    const { id } = paymentIdParam.parse(req.params);
    const { pdf, filename } = await subscriptionReceiptService.buildReceiptForPayment(id);
    res.setHeader('Content-Type', 'application/pdf');
    res.setHeader('Content-Disposition', `attachment; filename="${filename}"`);
    res.setHeader('Content-Length', String(pdf.length));
    res.send(pdf);
  })
);

// PUT /api/system/subscription/payments/:id/note — the staff note.
const paymentNoteSchema = z.object({ note: z.string().max(2000).nullable() });
router.put(
  '/subscription/payments/:id/note',
  asyncHandler(async (req, res) => {
    const { id } = paymentIdParam.parse(req.params);
    const { note } = paymentNoteSchema.parse(req.body ?? {});
    const data = await subscriptionPaymentsAdminService.setNote(id, note ?? null);
    logSystemEventFromReq(req, {
      category: AuditCategory.SUBSCRIPTION,
      action: 'SUBSCRIPTION_PAYMENT_NOTE',
      tenantId: data.tenantId,
      newValue: { paymentId: id, note: data.staffNote },
    });
    res.json({ success: true, data });
  })
);

// POST /api/system/subscription/payments/:id/evidence — attach one proof file
// (multipart `file`; image or PDF, ≤10MB, max MAX_PAYMENT_EVIDENCE per payment).
router.post(
  '/subscription/payments/:id/evidence',
  paymentEvidenceUpload.single('file'),
  paymentEvidenceUploadErrors,
  asyncHandler(async (req, res) => {
    const { id } = paymentIdParam.parse(req.params);
    if (!req.file) throw new AppError(400, 'No file uploaded');
    const data = await subscriptionPaymentsAdminService.addEvidence(id, req.file, actorOf(req));
    logSystemEventFromReq(req, {
      category: AuditCategory.SUBSCRIPTION,
      action: 'SUBSCRIPTION_PAYMENT_EVIDENCE_ADD',
      tenantId: data.tenantId,
      newValue: { paymentId: id, name: req.file.originalname, size: req.file.size },
    });
    res.status(201).json({ success: true, data });
  })
);

// DELETE /api/system/subscription/payments/:id/evidence/:evidenceId
router.delete(
  '/subscription/payments/:id/evidence/:evidenceId',
  asyncHandler(async (req, res) => {
    const { id, evidenceId } = paymentEvidenceParam.parse(req.params);
    const data = await subscriptionPaymentsAdminService.removeEvidence(id, evidenceId);
    logSystemEventFromReq(req, {
      category: AuditCategory.SUBSCRIPTION,
      action: 'SUBSCRIPTION_PAYMENT_EVIDENCE_REMOVE',
      tenantId: data.tenantId,
      newValue: { paymentId: id, evidenceId },
    });
    res.json({ success: true, data });
  })
);

// POST /api/system/subscription/payments/:id/gateway — "Check with Paystack".
// Records what the gateway says (method, status, its paid time); for a PENDING
// row the customer actually paid, this is the manual retry that applies it.
router.post(
  '/subscription/payments/:id/gateway',
  asyncHandler(async (req, res) => {
    const { id } = paymentIdParam.parse(req.params);
    const data = await subscriptionPaymentsAdminService.refreshFromGateway(id);
    if (data.applied) {
      logSystemEventFromReq(req, {
        category: AuditCategory.SUBSCRIPTION,
        action: 'SUBSCRIPTION_PAYMENT_APPLIED_FROM_CONSOLE',
        tenantId: data.payment.tenantId,
        newValue: { paymentId: id, reference: data.payment.reference },
      });
    }
    res.json({ success: true, data });
  })
);

// ---------------------------------------------------------------------------
// Subscription receipt template (global hirobase config).
//
// The PDF receipt emailed to a customer after a successful subscription payment
// (and copied to an admin inbox), plus the platform Resend sender that delivers
// it. One config for all stores — subscriptions are collected centrally. The
// admin controls the logo, business name, header/footer notes, and which fields
// show; the colours are fixed to the hirobase brand.
// ---------------------------------------------------------------------------

// GET /api/system/receipt-config — masked (Resend key never returned raw).
router.get(
  '/receipt-config',
  asyncHandler(async (_req, res) => {
    const data = await platformConfigService.getReceiptConfig();
    res.json({ success: true, data });
  })
);

// PUT /api/system/receipt-config — upsert (absent = keep, empty string = clear).
const updateReceiptConfigSchema = z.object({
  resendApiKey: z.string().max(200).optional(),
  fromEmail: z.string().email().or(z.literal('')).optional(),
  fromName: z.string().max(80).optional(),
  adminEmail: z.string().email().or(z.literal('')).optional(),
  logoUrl: z.string().url().or(z.literal('')).optional(),
  businessName: z.string().max(80).optional(),
  headerNote: z.string().max(300).optional(),
  footerNote: z.string().max(300).optional(),
  showLogo: z.boolean().optional(),
  showStoreName: z.boolean().optional(),
  showPlan: z.boolean().optional(),
  showPeriod: z.boolean().optional(),
  showReference: z.boolean().optional(),
  showFooter: z.boolean().optional(),
});

router.put(
  '/receipt-config',
  asyncHandler(async (req, res) => {
    const input = updateReceiptConfigSchema.parse(req.body);
    const data = await platformConfigService.updateReceiptConfig(input, req.user!.id);
    res.json({ success: true, data });
  })
);

// POST /api/system/receipt-config/test-send — email a SAMPLE receipt PDF to
// `to` so the admin can preview the live template. Returns { ok, message }.
const testReceiptSchema = z.object({ to: z.string().email() });
router.post(
  '/receipt-config/test-send',
  asyncHandler(async (req, res) => {
    const { to } = testReceiptSchema.parse(req.body);
    const result = await subscriptionReceiptService.sendTestReceipt(to);
    res.json({ success: true, data: result });
  })
);

// ---------------------------------------------------------------------------
// Store onboarding — create/provision stores, setup checklist, sign-up leads,
// agent keys. Lives in its own sub-router to keep this file bounded; the
// requireRole(SYSTEM_ADMIN) gate above applies to everything it mounts.
// ---------------------------------------------------------------------------
router.use(systemOnboardingRoutes);

// Platform image library + product-photo assignment (same sub-router deal).
router.use(systemImageLibraryRoutes);

// Platform staff management + atomic RBAC grants (same sub-router deal).
router.use(systemStaffRoutes);

export default router;
