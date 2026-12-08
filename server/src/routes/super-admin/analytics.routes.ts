import { Router } from 'express';
import { z } from 'zod';
import { analyticsService } from '../../services/super-admin/analytics.service.js';
import { asyncHandler } from '../../middleware/errorHandler.js';

const router = Router();

// GET /super-admin/analytics/dashboard
router.get(
  '/dashboard',
  asyncHandler(async (_req, res) => {
    const result = await analyticsService.getDashboard();
    res.json({ success: true, data: result });
  })
);

// GET /super-admin/analytics/revenue
router.get(
  '/revenue',
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query;

    const schema = z.object({
      startDate: z.string().datetime().optional(),
      endDate: z.string().datetime().optional(),
    });

    const parsed = schema.parse({ startDate, endDate });

    // Default to last 12 months if no dates provided
    const end = parsed.endDate ? new Date(parsed.endDate) : new Date();
    const start = parsed.startDate
      ? new Date(parsed.startDate)
      : new Date(new Date().setFullYear(end.getFullYear() - 1));

    const result = await analyticsService.getRevenueData(start, end);
    res.json({ success: true, data: result });
  })
);

// GET /super-admin/analytics/tenants/growth
router.get(
  '/tenants/growth',
  asyncHandler(async (req, res) => {
    const { months } = req.query;
    const monthCount = months ? parseInt(months as string, 10) : 12;
    const result = await analyticsService.getTenantGrowth(monthCount);
    res.json({ success: true, data: result });
  })
);

export default router;
