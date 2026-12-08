import { Router } from 'express';
import { auditService } from '../../services/super-admin/audit.service.js';
import { asyncHandler } from '../../middleware/errorHandler.js';

const router = Router();

// GET /super-admin/audit
router.get(
  '/',
  asyncHandler(async (req, res) => {
    const {
      page,
      limit,
      category,
      superAdminId,
      tenantId,
      startDate,
      endDate,
      action,
      sortOrder,
    } = req.query;

    const result = await auditService.list({
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
      category: category as string,
      superAdminId: superAdminId as string,
      tenantId: tenantId as string,
      startDate: startDate as string,
      endDate: endDate as string,
      action: action as string,
      sortOrder: sortOrder as 'asc' | 'desc',
    });

    res.json({ success: true, data: result });
  })
);

export default router;
