import { Router } from 'express';
import { z } from 'zod';
import { featureFlagService } from '../services/feature-flag.service.js';
import { featureService } from '../services/super-admin/feature.service.js';
import { authenticate } from '../middleware/auth.js';
import { requireRole } from '../middleware/roleGuard.js';
import { requireStaffGrant } from '../middleware/staffGrants.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { UserRole, AuditCategory } from '../constants/enums.js';
import { getTenantId } from '../lib/tenant-context.js';
import { logSystemEventFromReq } from '../lib/system-audit.js';

const router = Router();

// All routes require authentication
router.use(authenticate);

// GET /api/feature-flags/resolve - Bulk resolve flags for current user
router.get(
  '/resolve',
  asyncHandler(async (req, res) => {
    const userContext = req.user
      ? { userId: req.user.id, role: req.user.role }
      : {};
    const flags = await featureFlagService.resolveFlags(userContext);
    res.json({ success: true, data: flags });
  })
);

// ==================== System Console (SYSTEM_ADMIN only) ====================
// Per-tenant feature management from inside the app, for platform staff who
// hold a SYSTEM_ADMIN tenant account. Deliberately gated by ROLE, not by the
// feature_flags.manage permission — hasPermission() short-circuits to true for
// the legacy tenant-side ADMIN role, which must NOT reach this surface.

// GET /api/feature-flags/manage - Full catalog with this tenant's state
router.get(
  '/manage',
  requireRole(UserRole.SYSTEM_ADMIN),
  requireStaffGrant('feature_flags'),
  asyncHandler(async (_req, res) => {
    const features = await featureService.getTenantFeatures(getTenantId());
    res.json({ success: true, data: features });
  })
);

// PATCH /api/feature-flags/manage/:featureId - Toggle one feature for this tenant
router.patch(
  '/manage/:featureId',
  requireRole(UserRole.SYSTEM_ADMIN),
  requireStaffGrant('feature_flags'),
  asyncHandler(async (req, res) => {
    const { enabled } = z.object({ enabled: z.boolean() }).parse(req.body);
    const { featureId } = z.object({ featureId: z.string() }).parse(req.params);
    const tenantId = getTenantId();
    const result = await featureService.toggleTenantFeature(
      tenantId,
      featureId,
      enabled,
      `tenant-user:${req.user!.id}`
    );
    featureFlagService.invalidate(tenantId);
    logSystemEventFromReq(req, {
      category: AuditCategory.FEATURE,
      action: enabled ? 'ENABLE' : 'DISABLE',
      tenantId,
      newValue: { featureId, enabled },
    });
    res.json({ success: true, data: result });
  })
);

export default router;
