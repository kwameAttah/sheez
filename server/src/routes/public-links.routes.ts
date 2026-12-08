import { Router } from 'express';
import { z } from 'zod';
import { asyncHandler } from '../middleware/errorHandler.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { publicLinkService } from '../services/public-link.service.js';
import { PublicLinkEventType } from '../constants/enums.js';
import { settingsService } from '../services/settings.service.js';
import { featureService } from '../services/super-admin/feature.service.js';
import { getTenantId } from '../lib/tenant-context.js';

const router = Router();

// GET /api/public-links/dashboard
router.get(
  '/dashboard',
  requirePermission('public_links.view'),
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query;
    const data = await publicLinkService.getDashboard({
      startDate: startDate as string | undefined,
      endDate: endDate as string | undefined,
    });
    res.json({ success: true, data });
  })
);

// GET /api/public-links/activity
router.get(
  '/activity',
  requirePermission('public_links.view'),
  asyncHandler(async (req, res) => {
    const schema = z.object({
      page: z.coerce.number().int().min(1).optional(),
      limit: z.coerce.number().int().min(1).max(100).optional(),
      eventType: z.nativeEnum(PublicLinkEventType).optional(),
      startDate: z.string().optional(),
      endDate: z.string().optional(),
    });

    const params = schema.parse(req.query);
    const data = await publicLinkService.getActivity(params);
    res.json({ success: true, data });
  })
);

// GET /api/public-links/storefront-options
// Read model for the admin storefront-options control: each action's current
// store toggle (`show`) plus whether the tenant is entitled to it at the
// platform level (`entitled`). Ordering and the welcome screen have no platform
// gate. Writes go through PUT /api/settings (publicShowOrdering /
// publicShowFeedback / publicShowGift / publicShowBuckets / publicShowWelcome).
router.get(
  '/storefront-options',
  requirePermission('public_links.view'),
  asyncHandler(async (_req, res) => {
    const s = (await settingsService.get()) as any;
    const flags = await featureService.resolveFeaturesForTenant(getTenantId());
    res.json({
      success: true,
      data: {
        ordering: { show: s.publicShowOrdering !== false, entitled: true },
        // Feedback + gift + buckets are opt-in: the toggle reads off unless the
        // tenant explicitly enabled it (legacy/missing field => off), and each is
        // additionally gated by its platform entitlement.
        feedback: {
          show: s.publicShowFeedback === true,
          entitled: flags['feedback_system'] ?? false,
        },
        gift: {
          show: s.publicShowGift === true,
          entitled: flags['gift_packages'] ?? false,
        },
        buckets: {
          show: s.publicShowBuckets === true,
          entitled: flags['soup_buckets'] ?? false,
        },
        // Every store had a welcome screen before this toggle: missing => shown.
        welcome: { show: s.publicShowWelcome !== false, entitled: true },
      },
    });
  })
);

export default router;
