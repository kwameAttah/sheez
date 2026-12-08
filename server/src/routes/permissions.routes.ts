import { Router } from 'express';
import { z } from 'zod';
import { permissionService } from '../services/permission.service.js';
import { authenticate } from '../middleware/auth.js';
import { requireAdmin } from '../middleware/roleGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { UserRole } from '../constants/enums.js';
import { systemOnlyKeys } from '../constants/permissions.js';

const router = Router();

// All routes require authentication
router.use(authenticate);

// GET /api/permissions/me - Current user's permission keys
router.get(
  '/me',
  asyncHandler(async (req, res) => {
    const keys = await permissionService.getRolePermissions(req.user!.role);
    res.json({ success: true, data: keys });
  })
);

// ==================== Admin Endpoints ====================

// GET /api/permissions - All permissions grouped. System-only keys (feature
// flags, billing manage) are visible to SYSTEM_ADMIN alone — owners and legacy
// tenant-side ADMINs never see those toggles in the Roles UI.
router.get(
  '/',
  requireAdmin,
  asyncHandler(async (req, res) => {
    let groups = await permissionService.listPermissions();
    if (req.user!.role !== UserRole.SYSTEM_ADMIN) {
      groups = groups
        .map((g) => ({
          ...g,
          permissions: g.permissions.filter((p) => !systemOnlyKeys.includes(p.key)),
        }))
        .filter((g) => g.permissions.length > 0);
    }
    res.json({ success: true, data: groups });
  })
);

// GET /api/permissions/roles/:role - Keys for a specific role
router.get(
  '/roles/:role',
  requireAdmin,
  asyncHandler(async (req, res) => {
    const schema = z.object({
      role: z.nativeEnum(UserRole),
    });
    const { role } = schema.parse(req.params);
    // `fresh`: this is the Roles editor reloading after a save, so it must not
    // be answered from another instance's stale cache (see getRolePermissions).
    let keys = await permissionService.getRolePermissions(role, { fresh: true });
    if (req.user!.role !== UserRole.SYSTEM_ADMIN) {
      keys = keys.filter((k) => !systemOnlyKeys.includes(k));
    }
    res.json({ success: true, data: keys });
  })
);

// PUT /api/permissions/roles/:role - Set keys for a role. Non-SYSTEM_ADMIN
// callers can neither grant nor wipe system-only keys (enforced in the service).
router.put(
  '/roles/:role',
  requireAdmin,
  asyncHandler(async (req, res) => {
    const paramsSchema = z.object({
      role: z.nativeEnum(UserRole),
    });
    const bodySchema = z.object({
      permissions: z.array(z.string()),
    });
    const { role } = paramsSchema.parse(req.params);
    const { permissions } = bodySchema.parse(req.body);
    const result = await permissionService.setRolePermissions(role, permissions, req.user!.role);
    res.json({ success: true, data: result });
  })
);

export default router;
