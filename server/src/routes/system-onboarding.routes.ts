import { Router } from 'express';
import { z } from 'zod';
import { asyncHandler } from '../middleware/errorHandler.js';
import { AuditCategory } from '../constants/enums.js';
import { logSystemEventFromReq } from '../lib/system-audit.js';
import { generateTempPassword } from '../lib/passwords.js';
import {
  ensureDefaultPlan,
  tenantProvisioningService,
} from '../services/super-admin/tenant-provisioning.service.js';
import { leadService } from '../services/super-admin/lead.service.js';
import { leadFormService } from '../services/super-admin/lead-form.service.js';
import { setupStatusService } from '../services/setup-status.service.js';
import {
  AGENT_KEY_MAX_TTL_HOURS,
  agentKeyService,
} from '../services/agent-key.service.js';

/**
 * Store onboarding — the System Console's create/provision surface. Mounted
 * from system.routes.ts AFTER its requireRole(SYSTEM_ADMIN), so everything here
 * is platform-staff only.
 *
 * Creation reuses the battle-tested tenantProvisioningService (the same one the
 * retired portal called) with two console-specific differences: the server
 * GENERATES the owner's temp password (returned exactly once, never logged) and
 * the owner doc gets mustChangePassword: true so first login forces a change.
 * Deliberately NOT written here: tenants/{t}.billing — a new store stays
 * "Unconfigured" until staff save the Subscription tab, so turning expiry
 * enforcement on is always a conscious act (locked product decision).
 */

const router = Router();

const createStoreSchema = z.object({
  name: z.string().trim().min(1).max(200),
  slug: z
    .string()
    .trim()
    .min(2)
    .max(50)
    .regex(/^[a-z0-9-]+$/, 'Slug must be lowercase alphanumeric with hyphens'),
  ownerName: z.string().trim().min(1).max(200),
  ownerEmail: z.string().trim().email(),
  ownerPhone: z.string().trim().max(40).optional(),
  leadId: z.string().min(1).max(64).optional(),
});

// POST /api/system/tenants — create + fully provision a store.
router.post(
  '/tenants',
  asyncHandler(async (req, res) => {
    const input = createStoreSchema.parse(req.body);
    const planId = await ensureDefaultPlan();
    const tempPassword = generateTempPassword();

    const tenant = await tenantProvisioningService.provisionTenant(
      {
        slug: input.slug,
        name: input.name,
        ownerEmail: input.ownerEmail,
        ownerName: input.ownerName,
        ownerPassword: tempPassword,
        ownerPhone: input.ownerPhone ?? null,
        mustChangePassword: true,
        planId,
      },
      req.jwtPayload!.userId,
    );

    // Lead conversion is bookkeeping — a stale leadId must not fail the store.
    if (input.leadId) {
      try {
        await leadService.update(input.leadId, {
          status: 'CONVERTED',
          convertedTenantId: tenant.id,
        });
      } catch (err) {
        console.warn('[onboarding] lead conversion failed:', err);
      }
    }

    logSystemEventFromReq(req, {
      category: AuditCategory.TENANT,
      action: 'STORE_CREATED',
      tenantId: tenant.id,
      newValue: {
        slug: tenant.slug,
        name: tenant.name,
        ownerEmail: input.ownerEmail,
        leadId: input.leadId ?? null,
      },
    });

    res.status(201).json({ success: true, data: { tenant, tempPassword } });
  }),
);

const tenantIdSchema = z.object({ id: z.string().min(1).max(64) });

// POST /api/system/tenants/:id/reprovision — retry a store stuck in
// PENDING_SETUP (provisioning failed midway). Returns a FRESH temp password.
router.post(
  '/tenants/:id/reprovision',
  asyncHandler(async (req, res) => {
    const { id } = tenantIdSchema.parse(req.params);
    const { tempPassword, ...tenant } = await tenantProvisioningService.reprovisionTenant(
      id,
      req.jwtPayload!.userId,
    );
    logSystemEventFromReq(req, {
      category: AuditCategory.TENANT,
      action: 'STORE_REPROVISIONED',
      tenantId: id,
    });
    res.json({ success: true, data: { tenant, tempPassword } });
  }),
);

// GET /api/system/tenants/:id/setup — the store's onboarding checklist.
router.get(
  '/tenants/:id/setup',
  asyncHandler(async (req, res) => {
    const { id } = tenantIdSchema.parse(req.params);
    const data = await setupStatusService.compute(id);
    res.json({ success: true, data });
  }),
);

// ---------------------------------------------------------------------------
// Sign-up leads — the landing page's "Get started" rows plus the applications
// shops fill in themselves. Every lead owns an unguessable application link
// (`/apply/{token}`); "Convert to store" pre-fills the add-store wizard from
// the mapped answers, and the CONVERTED mark happens on POST /tenants (leadId).
// ---------------------------------------------------------------------------

// GET /api/system/leads?search=&status=&page=&limit=
router.get(
  '/leads',
  asyncHandler(async (req, res) => {
    const q = req.query;
    const data = await leadService.list({
      search: typeof q.search === 'string' && q.search ? q.search : undefined,
      status: typeof q.status === 'string' && q.status ? q.status : undefined,
      page: q.page ? Number(q.page) : undefined,
      limit: q.limit ? Number(q.limit) : undefined,
    });
    res.json({ success: true, data });
  }),
);

// ---- The application form (Console → Application form) --------------------
// Mounted BEFORE /leads/:id so "lead-form" is never read as a lead id.

// GET /api/system/lead-form — the editable definition (all fields, enabled or not).
router.get(
  '/lead-form',
  asyncHandler(async (_req, res) => {
    const data = await leadFormService.get();
    res.json({ success: true, data });
  }),
);

const leadFormSchema = z.object({
  title: z.string().trim().min(1).max(120).optional(),
  intro: z.string().trim().max(1200).optional(),
  successMessage: z.string().trim().max(1200).optional(),
  fields: z.array(z.record(z.string(), z.unknown())).max(60),
});

// PUT /api/system/lead-form — replace the definition. The service re-asserts
// every store-creation field, so an edit can never break conversion.
router.put(
  '/lead-form',
  asyncHandler(async (req, res) => {
    const input = leadFormSchema.parse(req.body);
    const data = await leadFormService.update(
      { ...input, fields: input.fields ?? [] },
      req.jwtPayload?.email ?? null,
    );
    logSystemEventFromReq(req, {
      category: AuditCategory.PLATFORM_CONFIG,
      action: 'LEAD_FORM_UPDATE',
      newValue: { version: data.version, fields: data.fields.length },
    });
    res.json({ success: true, data });
  }),
);

// POST /api/system/lead-form/reset — put the starter template back.
router.post(
  '/lead-form/reset',
  asyncHandler(async (req, res) => {
    const data = await leadFormService.reset(req.jwtPayload?.email ?? null);
    logSystemEventFromReq(req, {
      category: AuditCategory.PLATFORM_CONFIG,
      action: 'LEAD_FORM_RESET',
      newValue: { version: data.version },
    });
    res.json({ success: true, data });
  }),
);

// ---- One lead -------------------------------------------------------------

const createLeadSchema = z.object({
  name: z.string().trim().max(200).optional(),
  company: z.string().trim().max(200).optional(),
  phone: z.string().trim().max(50).optional(),
  email: z.string().trim().max(200).optional(),
  businessType: z.string().trim().max(100).optional(),
  notes: z.string().max(2000).nullable().optional(),
});

// POST /api/system/leads — create a lead + its application link ("send the
// form to a shop"). Everything is optional: a link with nothing on it is a
// perfectly good invite.
router.post(
  '/leads',
  asyncHandler(async (req, res) => {
    const input = createLeadSchema.parse(req.body ?? {});
    const data = await leadService.create({ ...input, source: 'INVITE', invitedBy: req.jwtPayload?.email ?? null });
    logSystemEventFromReq(req, {
      category: AuditCategory.TENANT,
      action: 'LEAD_INVITE_CREATED',
      newValue: { id: data.id, company: data.company, phone: data.phone },
    });
    res.status(201).json({ success: true, data });
  }),
);

// GET /api/system/leads/:id — one lead with its full answers.
router.get(
  '/leads/:id',
  asyncHandler(async (req, res) => {
    const { id } = tenantIdSchema.parse(req.params);
    const data = await leadService.get(id);
    res.json({ success: true, data });
  }),
);

const updateLeadSchema = z.object({
  status: z.enum(['NEW', 'CONTACTED', 'CONVERTED', 'CLOSED']).optional(),
  notes: z.string().max(2000).nullable().optional(),
  /** Shown to the applicant on their link — keep it customer-safe. */
  publicNote: z.string().max(600).nullable().optional(),
  tokenRevoked: z.boolean().optional(),
});

// PATCH /api/system/leads/:id — status / internal notes / the applicant-facing update.
router.patch(
  '/leads/:id',
  asyncHandler(async (req, res) => {
    const { id } = tenantIdSchema.parse(req.params);
    const input = updateLeadSchema.parse(req.body);
    const data = await leadService.update(id, input);
    res.json({ success: true, data });
  }),
);

// POST /api/system/leads/:id/link — issue the application link, or rotate it
// (`{ rotate: true }`) when the old one has been shared too widely. Also how a
// legacy lead created before links existed gets one.
router.post(
  '/leads/:id/link',
  asyncHandler(async (req, res) => {
    const { id } = tenantIdSchema.parse(req.params);
    const rotate = req.body?.rotate === true;
    const data = await leadService.issueToken(id, { rotate });
    logSystemEventFromReq(req, {
      category: AuditCategory.TENANT,
      action: rotate ? 'LEAD_LINK_ROTATED' : 'LEAD_LINK_ISSUED',
      newValue: { id },
    });
    res.json({ success: true, data });
  }),
);

// ---------------------------------------------------------------------------
// Agent keys (BYA — "bring your AI agent"). Tenant-scoped, expiring, hashed at
// rest; the raw key appears exactly once in the mint response. The key's whole
// authority is the allowlist in middleware/agentAuth.ts.
// ---------------------------------------------------------------------------

const mintAgentKeySchema = z.object({
  name: z.string().trim().min(2).max(60),
  ttlHours: z.number().int().min(1).max(AGENT_KEY_MAX_TTL_HOURS).optional(),
});

// POST /api/system/tenants/:id/agent-keys — mint (raw returned once)
router.post(
  '/tenants/:id/agent-keys',
  asyncHandler(async (req, res) => {
    const { id } = tenantIdSchema.parse(req.params);
    const { name, ttlHours } = mintAgentKeySchema.parse(req.body);
    const jwt = req.jwtPayload!;
    const key = await agentKeyService.create(id, name, ttlHours, {
      uid: jwt.userId,
      email: jwt.email,
    });
    logSystemEventFromReq(req, {
      category: AuditCategory.API_KEY,
      action: 'AGENT_KEY_CREATE',
      tenantId: id,
      newValue: { id: key.id, name: key.name, fingerprint: key.fingerprint, expiresAt: key.expiresAt },
    });
    res.status(201).json({ success: true, data: key });
  }),
);

// GET /api/system/tenants/:id/agent-keys — active keys for one store
router.get(
  '/tenants/:id/agent-keys',
  asyncHandler(async (req, res) => {
    const { id } = tenantIdSchema.parse(req.params);
    const data = await agentKeyService.listForTenant(id);
    res.json({ success: true, data });
  }),
);

// POST /api/system/agent-keys/:id/revoke — idempotent tombstone
router.post(
  '/agent-keys/:id/revoke',
  asyncHandler(async (req, res) => {
    const { id } = tenantIdSchema.parse(req.params);
    const jwt = req.jwtPayload!;
    const key = await agentKeyService.revoke(id, { uid: jwt.userId, email: jwt.email });
    logSystemEventFromReq(req, {
      category: AuditCategory.API_KEY,
      action: 'AGENT_KEY_REVOKE',
      tenantId: key.tenantId,
      newValue: { id: key.id, name: key.name, fingerprint: key.fingerprint },
    });
    res.json({ success: true, data: key });
  }),
);

export default router;
