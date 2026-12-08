import { Router } from 'express';
import { settingsService } from '../services/settings.service.js';
import { featureFlagService } from '../services/feature-flag.service.js';
import { permissionService } from '../services/permission.service.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { withRetry } from '../lib/retry.js';

const router = Router();

// GET /api/bootstrap
// Returns settings + feature flags + permissions in a single call
router.get(
  '/',
  asyncHandler(async (req, res) => {
    const userContext = req.user
      ? { userId: req.user.id, role: req.user.role }
      : {};

    const [settings, flags, permissions] = await withRetry(() => Promise.all([
      settingsService.get(),
      featureFlagService.resolveFlags(userContext),
      req.user
        ? permissionService.getRolePermissions(req.user.role)
        : Promise.resolve([]),
    ]));

    res.json({
      success: true,
      data: { settings, flags, permissions },
    });
  })
);

export default router;
