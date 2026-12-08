import { Router } from 'express';
import { z } from 'zod';
import { featureService } from '../../services/super-admin/feature.service.js';
import { featureFlagService } from '../../services/feature-flag.service.js';
import { asyncHandler } from '../../middleware/errorHandler.js';

const router = Router();

// GET /super-admin/features - List all platform features
router.get(
  '/',
  asyncHandler(async (_req, res) => {
    const features = await featureService.listPlatformFeatures();
    res.json({ success: true, data: features });
  })
);

// POST /super-admin/features - Create platform feature
router.post(
  '/',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      key: z.string().regex(/^[a-z0-9_]+$/, 'Key must be lowercase alphanumeric with underscores'),
      name: z.string().min(1),
      description: z.string().optional(),
      group: z.string().optional(),
      isDefault: z.boolean().optional(),
      sortOrder: z.number().int().optional(),
    });
    const input = schema.parse(req.body);
    const feature = await featureService.createPlatformFeature(input, req.superAdmin!.id);
    res.status(201).json({ success: true, data: feature });
  })
);

// --- Tenant-scoped routes (before /:id to avoid param collision) ---

// GET /super-admin/features/tenant/:tenantId - Get tenant features with enabled state
router.get(
  '/tenant/:tenantId',
  asyncHandler(async (req, res) => {
    const features = await featureService.getTenantFeatures(req.params.tenantId);
    res.json({ success: true, data: features });
  })
);

// PATCH /super-admin/features/tenant/:tenantId/:featureId - Toggle one tenant feature
router.patch(
  '/tenant/:tenantId/:featureId',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      enabled: z.boolean(),
    });
    const { enabled } = schema.parse(req.body);
    const result = await featureService.toggleTenantFeature(
      req.params.tenantId,
      req.params.featureId,
      enabled,
      req.superAdmin!.id
    );
    // Also drop the tenant-facing resolver's cache so the app sees the change
    // immediately (toggleTenantFeature only clears the super-admin cache).
    featureFlagService.invalidate(String(req.params.tenantId));
    res.json({ success: true, data: result });
  })
);

// PUT /super-admin/features/tenant/:tenantId/bulk - Bulk toggle tenant features
router.put(
  '/tenant/:tenantId/bulk',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      features: z.array(
        z.object({
          featureId: z.string(),
          enabled: z.boolean(),
        })
      ),
    });
    const { features } = schema.parse(req.body);
    const results = await featureService.bulkToggleTenantFeatures(
      req.params.tenantId,
      features,
      req.superAdmin!.id
    );
    featureFlagService.invalidate(String(req.params.tenantId));
    res.json({ success: true, data: results });
  })
);

// --- Single-feature routes ---

// PUT /super-admin/features/:id - Update platform feature
router.put(
  '/:id',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      name: z.string().min(1).optional(),
      description: z.string().optional(),
      group: z.string().optional(),
      isDefault: z.boolean().optional(),
      sortOrder: z.number().int().optional(),
    });
    const input = schema.parse(req.body);
    const feature = await featureService.updatePlatformFeature(req.params.id, input, req.superAdmin!.id);
    res.json({ success: true, data: feature });
  })
);

// DELETE /super-admin/features/:id - Delete platform feature
router.delete(
  '/:id',
  asyncHandler(async (req, res) => {
    await featureService.deletePlatformFeature(req.params.id, req.superAdmin!.id);
    res.json({ success: true, message: 'Platform feature deleted' });
  })
);

export default router;
