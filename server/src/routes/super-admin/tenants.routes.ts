import { Router } from 'express';
import { z } from 'zod';
import { tenantService } from '../../services/super-admin/tenant.service.js';
import { tenantProvisioningService } from '../../services/super-admin/tenant-provisioning.service.js';
import { domainService } from '../../services/domain.service.js';
import { asyncHandler } from '../../middleware/errorHandler.js';

const router = Router();

const createTenantSchema = z.object({
  slug: z.string().min(2).max(50).regex(/^[a-z0-9-]+$/, 'Slug must be lowercase alphanumeric with hyphens'),
  name: z.string().min(1).max(200),
  ownerEmail: z.string().email(),
  ownerName: z.string().min(1).max(200),
  ownerPassword: z.string().min(8).max(100),
  planId: z.string().min(1),
});

const updateTenantSchema = z.object({
  name: z.string().min(1).max(200).optional(),
  ownerEmail: z.string().email().optional(),
  phone: z.string().max(40).optional(),
  address: z.string().max(500).optional(),
  city: z.string().max(120).optional(),
  country: z.string().max(120).optional(),
  logo: z.string().url().optional(),
  maxUsers: z.number().int().min(1).optional(),
  maxProducts: z.number().int().min(1).optional(),
  metadata: z.any().optional(),
});

const suspendSchema = z.object({
  reason: z.string().min(1, 'Suspension reason is required'),
});

const customDomainSchema = z.object({
  host: z.string().min(3).max(253),
  kind: z.enum(['full', 'storefront']).optional(),
  note: z.string().max(500).nullable().optional(),
});

// GET /super-admin/tenants
router.get(
  '/',
  asyncHandler(async (req, res) => {
    const { page, limit, search, status, planTier, sortBy, sortOrder } = req.query;
    const result = await tenantService.list({
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
      search: search as string,
      status: status as string,
      planTier: planTier as string,
      sortBy: sortBy as string,
      sortOrder: sortOrder as 'asc' | 'desc',
    });
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/tenants  (auto-provisions schema, migrations, seed)
router.post(
  '/',
  asyncHandler(async (req, res) => {
    const input = createTenantSchema.parse(req.body);
    const result = await tenantProvisioningService.provisionTenant(input, req.superAdmin!.id);
    res.status(201).json({ success: true, data: result });
  })
);

// POST /super-admin/tenants/:id/reprovision  (retry failed provisioning)
router.post(
  '/:id/reprovision',
  asyncHandler(async (req, res) => {
    const result = await tenantProvisioningService.reprovisionTenant(req.params.id, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// GET /super-admin/tenants/usage-overview
router.get(
  '/usage-overview',
  asyncHandler(async (req, res) => {
    const { page, limit, status } = req.query;
    const result = await tenantService.getAllUsage({
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
      status: status as string,
    });
    res.json({ success: true, data: result });
  })
);

// GET /super-admin/tenants/:id
router.get(
  '/:id',
  asyncHandler(async (req, res) => {
    const result = await tenantService.getById(req.params.id);
    res.json({ success: true, data: result });
  })
);

// PATCH /super-admin/tenants/:id
router.patch(
  '/:id',
  asyncHandler(async (req, res) => {
    const input = updateTenantSchema.parse(req.body);
    const result = await tenantService.update(req.params.id, input, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/tenants/:id/activate
router.post(
  '/:id/activate',
  asyncHandler(async (req, res) => {
    const result = await tenantService.activate(req.params.id, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/tenants/:id/suspend
router.post(
  '/:id/suspend',
  asyncHandler(async (req, res) => {
    const { reason } = suspendSchema.parse(req.body);
    const result = await tenantService.suspend(req.params.id, reason, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/tenants/:id/reactivate
router.post(
  '/:id/reactivate',
  asyncHandler(async (req, res) => {
    const result = await tenantService.reactivate(req.params.id, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/tenants/:id/archive
router.post(
  '/:id/archive',
  asyncHandler(async (req, res) => {
    const result = await tenantService.archive(req.params.id, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// GET /super-admin/tenants/:id/users
router.get(
  '/:id/users',
  asyncHandler(async (req, res) => {
    const result = await tenantService.getUsers(req.params.id);
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/tenants/:id/users/:userId/reset-password
const resetPasswordSchema = z.object({
  password: z.string().min(8, 'Password must be at least 8 characters'),
});

router.post(
  '/:id/users/:userId/reset-password',
  asyncHandler(async (req, res) => {
    const { password } = resetPasswordSchema.parse(req.body);
    const result = await tenantService.resetUserPassword(
      req.params.id,
      req.params.userId,
      password,
      req.superAdmin!.id,
    );
    res.json({ success: true, data: result });
  })
);

// GET /super-admin/tenants/:id/usage
router.get(
  '/:id/usage',
  asyncHandler(async (req, res) => {
    const result = await tenantService.getUsage(req.params.id);
    res.json({ success: true, data: result });
  })
);

// ─── Custom domain (white-label) ────────────────────────────────────────────
// Platform-staff only (this whole router is behind authenticateSuperAdmin) and
// gated per-tenant by the `custom_domain` entitlement inside domainService.
// The Firebase Hosting attach + Auth authorized-domain add are console/DNS steps
// staff perform out of band; these endpoints own the app-side tenant↔host map.

// POST /super-admin/tenants/:id/custom-domain   (register host as pending)
router.post(
  '/:id/custom-domain',
  asyncHandler(async (req, res) => {
    const { host, kind, note } = customDomainSchema.parse(req.body);
    const result = await domainService.attachDomain(
      req.params.id,
      host,
      { kind, note },
      req.superAdmin!.id,
    );
    res.status(201).json({ success: true, data: result });
  })
);

// POST /super-admin/tenants/:id/custom-domain/verify   (flip pending → active)
router.post(
  '/:id/custom-domain/verify',
  asyncHandler(async (req, res) => {
    const result = await domainService.verifyDomain(req.params.id, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/tenants/:id/custom-domain/remove   (detach → disabled)
router.post(
  '/:id/custom-domain/remove',
  asyncHandler(async (req, res) => {
    const result = await domainService.removeDomain(req.params.id, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

export default router;
