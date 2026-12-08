import { Router } from 'express';
import { smsDashboardService } from '../services/sms-dashboard.service.js';
import { smsAuditService } from '../services/sms-audit.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

// ADMIN + MANAGER for dashboard
router.use(authenticate);

// GET /api/sms/dashboard/stats
router.get(
  '/stats',
  requirePermission('messaging.manage'),
  asyncHandler(async (_req, res) => {
    const stats = await smsDashboardService.getStats();
    res.json({ success: true, data: stats });
  })
);

// GET /api/sms/dashboard/usage
router.get(
  '/usage',
  requirePermission('messaging.manage'),
  asyncHandler(async (req, res) => {
    const days = req.query.days ? parseInt(req.query.days as string, 10) : 30;
    const usage = await smsDashboardService.getUsage(days);
    res.json({ success: true, data: usage });
  })
);

// GET /api/sms/dashboard/profit - ADMIN only
router.get(
  '/profit',
  requirePermission('messaging.manage'),
  asyncHandler(async (_req, res) => {
    const report = await smsDashboardService.getProfitReport();
    res.json({ success: true, data: report });
  })
);

// GET /api/sms/audit - ADMIN only
router.get(
  '/audit',
  requirePermission('messaging.manage'),
  asyncHandler(async (req, res) => {
    const { page, limit, action, entityType, startDate, endDate } = req.query;
    const result = await smsAuditService.list({
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
      action: action as any,
      entityType: entityType as string,
      startDate: startDate as string,
      endDate: endDate as string,
    });
    res.json({ success: true, ...result });
  })
);

export default router;
