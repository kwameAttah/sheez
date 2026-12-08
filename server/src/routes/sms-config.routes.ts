import { Router } from 'express';
import { z } from 'zod';
import { smsConfigService } from '../services/sms-config.service.js';
import { smsTemplateService } from '../services/sms-template.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { requireRole } from '../middleware/roleGuard.js';
import { requireStaffGrant } from '../middleware/staffGrants.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { UserRole, AuditCategory } from '../constants/enums.js';
import { logSystemEventFromReq } from '../lib/system-audit.js';

const router = Router();

// All SMS config routes require authentication + messaging.manage permission
router.use(authenticate, requirePermission('messaging.manage'));

// GET /api/sms/config — returns merged central gateway + tenant config
router.get(
  '/',
  asyncHandler(async (_req, res) => {
    const config = await smsConfigService.get();
    res.json({ success: true, data: config });
  })
);

// PUT /api/sms/config — the SMS sending switch and the sender ID.
//
// SYSTEM_ADMIN only (System Console → SMS sending). Both are gateway-account
// settings, not shop settings: the sender ID has to be telco-approved on the
// Hubtel account before it delivers anything, and flipping the switch on for a
// store with no approved sender just burns wallet credit on messages that are
// accepted and never arrive. Shop owners no longer see this at all — the SMS
// page's Settings tab is gone. requirePermission('messaging.manage') above is
// not enough on its own, since it passes for the tenant OWNER.
const updateConfigSchema = z.object({
  isEnabled: z.boolean().optional(),
  hubtelSenderId: z.string().max(11).optional(),
  // The store's SMS-provider override. null clears it (follow the platform's
  // active provider). Setting a concrete provider is guarded in the service.
  smsProvider: z.enum(['HUBTEL', 'BMS']).nullable().optional(),
}).refine(
  data =>
    data.isEnabled !== undefined ||
    data.hubtelSenderId !== undefined ||
    data.smsProvider !== undefined,
  { message: 'At least one field required' }
);

router.put(
  '/',
  requireRole(UserRole.SYSTEM_ADMIN),
  requireStaffGrant('providers'),
  asyncHandler(async (req, res) => {
    const input = updateConfigSchema.parse(req.body);
    const config = await smsConfigService.update(input, req.user!.id, req.ip);
    res.json({ success: true, data: config });
  })
);

// GET /api/sms/config/order-templates — returns both order templates (or defaults)
router.get(
  '/order-templates',
  asyncHandler(async (_req, res) => {
    const templates = await smsTemplateService.getOrderTemplates();
    res.json({ success: true, data: templates });
  })
);

// PUT /api/sms/config/order-templates/:type — upsert an order-notification template
const orderTemplateTypeSchema = z.enum([
  'ORDER_CASH',
  'ORDER_PAID',
  'PRIVATE_ORDER_PAY_LATER',
  'PRIVATE_ORDER_PAID',
  'PRIVATE_ORDER_CANCELLED',
  'PRIVATE_ORDER_BATCH_PAY_LATER',
  'PRIVATE_ORDER_BATCH_PAID',
  'GIFT',
  'POS_RECEIPT',
  'DELIVERY_DISPATCHED',
  'DELIVERY_DELIVERED',
]);
const orderTemplateBodySchema = z.object({
  content: z.string().min(1).max(1600),
});

router.put(
  '/order-templates/:type',
  asyncHandler(async (req, res) => {
    const type = orderTemplateTypeSchema.parse(req.params.type);
    const { content } = orderTemplateBodySchema.parse(req.body);
    const template = await smsTemplateService.upsertOrderTemplate(type, content, req.user!.id);
    res.json({ success: true, data: template });
  })
);

// DELETE /api/sms/config/order-templates/:type — reset the message to its
// built-in default (deactivates the custom doc; owner-editable like the PUT).
router.delete(
  '/order-templates/:type',
  asyncHandler(async (req, res) => {
    const type = orderTemplateTypeSchema.parse(req.params.type);
    const result = await smsTemplateService.deactivateOrderTemplate(type, req.user!.id, req.ip);
    res.json({ success: true, data: result });
  })
);

// PUT /api/sms/config/paystack — tenant's own Paystack keys. Key entry is a
// System Console operation: platform staff (SYSTEM_ADMIN) only. Note the role
// guard is the real wall — requirePermission passes for legacy ADMIN too.
const updatePaystackSchema = z.object({
  paystackPublicKey: z.string().optional(),
  paystackSecretKey: z.string().optional(),
});

router.put(
  '/paystack',
  requireRole(UserRole.SYSTEM_ADMIN),
  requireStaffGrant('providers'),
  asyncHandler(async (req, res) => {
    const input = updatePaystackSchema.parse(req.body);
    const config = await smsConfigService.updatePaystackKeys(input, req.user!.id, req.ip);
    res.json({ success: true, data: config });
  })
);

// PUT /api/sms/config/hubtel — tenant's own Hubtel account credentials.
// When both are set they override the central gateway account for this tenant;
// clearing either (empty string) falls back to the central "hirobase" gateway.
// Key entry is SYSTEM_ADMIN-only (System Console), like Paystack above.
const updateHubtelSchema = z.object({
  hubtelClientId: z.string().optional(),
  hubtelClientSecret: z.string().optional(),
});

router.put(
  '/hubtel',
  requireRole(UserRole.SYSTEM_ADMIN),
  requireStaffGrant('providers'),
  asyncHandler(async (req, res) => {
    const input = updateHubtelSchema.parse(req.body);
    const config = await smsConfigService.updateHubtelKeys(input, req.user!.id, req.ip);
    res.json({ success: true, data: config });
  })
);

// POST /api/sms/config/paystack/test — validate the tenant's RESOLVED Paystack
// keys against Paystack's authenticated GET /balance. No money moves.
// SYSTEM_ADMIN only. Returns { ok, message }.
router.post(
  '/paystack/test',
  requireRole(UserRole.SYSTEM_ADMIN),
  requireStaffGrant('providers'),
  asyncHandler(async (_req, res) => {
    const result = await smsConfigService.testPaystackKeys();
    res.json({ success: true, data: result });
  })
);

// POST /api/sms/config/hubtel/test — send a REAL test SMS to `to` through the
// resolved Hubtel account (accepted != delivered — confirm the handset).
const testHubtelSchema = z.object({ to: z.string().trim().min(6) });
router.post(
  '/hubtel/test',
  requireRole(UserRole.SYSTEM_ADMIN),
  requireStaffGrant('providers'),
  asyncHandler(async (req, res) => {
    const { to } = testHubtelSchema.parse(req.body);
    const result = await smsConfigService.testHubtelKeys(to);
    res.json({ success: true, data: result });
  })
);

// PUT /api/sms/config/bms — the store's own BMS/mNotify API key. When set it
// overrides the central BMS gateway for this store; clearing it (empty string)
// falls back to central. SYSTEM_ADMIN only, like /hubtel above.
const updateBmsSchema = z.object({
  bmsApiKey: z.string().optional(),
});

router.put(
  '/bms',
  requireRole(UserRole.SYSTEM_ADMIN),
  asyncHandler(async (req, res) => {
    const input = updateBmsSchema.parse(req.body);
    const config = await smsConfigService.updateBmsKey(input, req.user!.id, req.ip);
    res.json({ success: true, data: config });
  })
);

// POST /api/sms/config/bms/test — send a REAL test SMS to `to` through the
// resolved BMS account (accepted != delivered — confirm the handset).
const testBmsSchema = z.object({ to: z.string().trim().min(6) });
router.post(
  '/bms/test',
  requireRole(UserRole.SYSTEM_ADMIN),
  asyncHandler(async (req, res) => {
    const { to } = testBmsSchema.parse(req.body);
    const result = await smsConfigService.testBmsKey(to);
    res.json({ success: true, data: result });
  })
);

// ==================== WhatsApp (waapi) channel ====================
//
// Split by WHO OWNS THE FIELD, like the payout guards:
//   * Provisioning an instance and platform-wide config (token, price, warm-up
//     knobs) cost the platform money / govern ban-safety → SYSTEM_ADMIN.
//   * Connecting the shop's OWN number (QR/status/logout) and choosing to route
//     transactional traffic to WhatsApp are the owner's own actions → the base
//     messaging.manage guard is enough.

// PUT /api/sms/config/whatsapp/central — platform-wide waapi gateway (token +
// per-message price + enable). SYSTEM_ADMIN only; the token is encrypted at rest.
const centralWaapiSchema = z
  .object({
    apiToken: z.string().nullable().optional(),
    isEnabled: z.boolean().optional(),
    resellPrice: z.number().nonnegative().optional(),
    baseCost: z.number().nonnegative().optional(),
  })
  .refine((d) => Object.keys(d).length > 0, { message: 'At least one field required' });
router.put(
  '/whatsapp/central',
  requireRole(UserRole.SYSTEM_ADMIN),
  asyncHandler(async (req, res) => {
    const input = centralWaapiSchema.parse(req.body);
    const data = await smsConfigService.setCentralWaapiConfig(input);
    logSystemEventFromReq(req, {
      category: AuditCategory.PLATFORM_CONFIG,
      action: 'WHATSAPP_GATEWAY_UPDATE',
      // Never log the token — record only which fields changed.
      newValue: {
        fields: Object.keys(input),
        isEnabled: data.isEnabled,
        resellPrice: data.resellPrice,
      },
    });
    res.json({ success: true, data: { isEnabled: data.isEnabled, resellPrice: data.resellPrice } });
  }),
);

// POST /api/sms/config/whatsapp/test — prove the saved waapi token authenticates
// (GET /instances) without creating a billable instance. SYSTEM_ADMIN.
router.post(
  '/whatsapp/test',
  requireRole(UserRole.SYSTEM_ADMIN),
  asyncHandler(async (_req, res) => {
    const result = await smsConfigService.testWhatsappToken();
    res.json({ success: true, data: result });
  }),
);

// POST /api/sms/config/whatsapp/webhook — point this store's waapi instance at
// the SECRET webhook address, subscribed to incoming messages. This is what
// makes the WhatsApp inbox receive anything; it replaces the address typed into
// the waapi dashboard by hand. SYSTEM_ADMIN, like provisioning.
router.post(
  '/whatsapp/webhook',
  requireRole(UserRole.SYSTEM_ADMIN),
  asyncHandler(async (_req, res) => {
    const result = await smsConfigService.registerWaapiWebhook();
    res.json({ success: true, data: result });
  }),
);

// POST /api/sms/config/whatsapp/provision — create this tenant's waapi instance
// (one connectable number). SYSTEM_ADMIN — it costs the platform the flat fee.
router.post(
  '/whatsapp/provision',
  requireRole(UserRole.SYSTEM_ADMIN),
  asyncHandler(async (_req, res) => {
    const result = await smsConfigService.provisionWhatsappInstance();
    res.json({ success: true, data: result });
  }),
);

// GET /api/sms/config/whatsapp/qr — the pairing QR for the owner to scan.
router.get(
  '/whatsapp/qr',
  asyncHandler(async (_req, res) => {
    const data = await smsConfigService.getWhatsappQr();
    res.json({ success: true, data });
  }),
);

// GET /api/sms/config/whatsapp/status — poll + persist the connection status.
router.get(
  '/whatsapp/status',
  asyncHandler(async (_req, res) => {
    const data = await smsConfigService.refreshWhatsappStatus();
    res.json({ success: true, data });
  }),
);

// POST /api/sms/config/whatsapp/logout — disconnect the connected number.
router.post(
  '/whatsapp/logout',
  asyncHandler(async (_req, res) => {
    const data = await smsConfigService.logoutWhatsapp();
    res.json({ success: true, data });
  }),
);

// PUT /api/sms/config/whatsapp — owner's routing toggles. Enabling transactional
// routing is guarded on a connected number in the service.
const whatsappTogglesSchema = z
  .object({
    whatsappEnabled: z.boolean().optional(),
    whatsappTransactionalEnabled: z.boolean().optional(),
  })
  .refine(
    (d) => d.whatsappEnabled !== undefined || d.whatsappTransactionalEnabled !== undefined,
    { message: 'At least one field required' },
  );
router.put(
  '/whatsapp',
  asyncHandler(async (req, res) => {
    const input = whatsappTogglesSchema.parse(req.body);
    const config = await smsConfigService.setWhatsappToggles(input, req.user!.id, req.ip);
    res.json({ success: true, data: config });
  }),
);

// PUT /api/sms/config/whatsapp/cost — per-tenant WhatsApp per-message price and
// anti-ban knobs (daily cap, quiet hours, failure-ratio). SYSTEM_ADMIN only.
const whatsappCostSchema = z.object({
  whatsappResellPriceOverride: z.number().nonnegative().nullable().optional(),
  whatsappDailyCapOverride: z.number().int().nonnegative().nullable().optional(),
  whatsappQuietHours: z
    .object({ start: z.number().int().min(0).max(23), end: z.number().int().min(0).max(23) })
    .nullable()
    .optional(),
  whatsappMaxFailureRatePercent: z.number().min(0).max(100).nullable().optional(),
});
router.put(
  '/whatsapp/cost',
  requireRole(UserRole.SYSTEM_ADMIN),
  asyncHandler(async (req, res) => {
    const input = whatsappCostSchema.parse(req.body);
    if (input.whatsappResellPriceOverride !== undefined) {
      await smsConfigService.setWhatsappResellPriceOverride(input.whatsappResellPriceOverride);
    }
    const config = await smsConfigService.setWhatsappGuardConfig({
      whatsappDailyCapOverride: input.whatsappDailyCapOverride,
      whatsappMaxFailureRatePercent: input.whatsappMaxFailureRatePercent,
      // Coerce to the required {start,end} shape (or null to clear).
      whatsappQuietHours:
        input.whatsappQuietHours === undefined
          ? undefined
          : input.whatsappQuietHours
            ? { start: Number(input.whatsappQuietHours.start), end: Number(input.whatsappQuietHours.end) }
            : null,
    });
    logSystemEventFromReq(req, {
      category: AuditCategory.PLATFORM_CONFIG,
      action: 'WHATSAPP_COST_UPDATE',
      newValue: input,
    });
    res.json({ success: true, data: config });
  }),
);

export default router;
