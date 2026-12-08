import { Router } from 'express';
import { asyncHandler } from '../middleware/errorHandler.js';
import { requireAdmin } from '../middleware/roleGuard.js';
import { getTenantId } from '../lib/tenant-context.js';
import { setupStatusService } from '../services/setup-status.service.js';

/**
 * Tenant-side onboarding progress — powers the dashboard's getting-started
 * card (and, via the same service, the AI agent's definition of done).
 * Staff-only items (the billing line) are filtered out and the required
 * tallies recomputed over what remains: owners only see steps they can
 * actually action, and their card completes even while staff steps pend.
 */

const router = Router();

// GET /api/setup-status
router.get(
  '/',
  requireAdmin,
  asyncHandler(async (_req, res) => {
    const status = await setupStatusService.compute(getTenantId());
    const items = status.items.filter((i) => i.audience !== 'staff');
    const required = items.filter((i) => i.required);
    const requiredDone = required.filter((i) => i.done).length;
    res.json({
      success: true,
      data: {
        ...status,
        items,
        requiredDone,
        requiredTotal: required.length,
        complete: requiredDone === required.length,
      },
    });
  }),
);

export default router;
