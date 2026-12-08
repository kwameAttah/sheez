import { Router } from 'express';
import { z } from 'zod';
import { wasteService } from '../services/waste.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const ingredientUnitEnum = z.enum(['KG', 'G', 'L', 'ML', 'PCS', 'BAG', 'CRATE', 'CARTON']);
const wasteReasonEnum = z.enum([
  'SPOILAGE',
  'OVER_PREP',
  'CUSTOMER_RETURN',
  'DAMAGED',
  'EXPIRED',
  'SPILL',
  'OTHER',
]);

const createWasteLogSchema = z.object({
  kitchenId: z.string().min(1),
  ingredientId: z.string().optional(),
  quantity: z.number().min(0),
  unit: ingredientUnitEnum,
  reason: wasteReasonEnum,
  notes: z.string().optional(),
});

// GET /api/waste
router.get(
  '/',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const { kitchenId, ingredientId, reason, startDate, endDate, page, limit } = req.query;
    const result = await wasteService.list({
      kitchenId: kitchenId as string,
      ingredientId: ingredientId as string,
      reason: reason as any,
      startDate: startDate as string,
      endDate: endDate as string,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/waste/stats
router.get(
  '/stats',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const { kitchenId, startDate, endDate } = req.query;
    const stats = await wasteService.getStats(
      kitchenId as string,
      startDate as string,
      endDate as string
    );
    res.json({ success: true, data: stats });
  })
);

// GET /api/waste/report
router.get(
  '/report',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const { kitchenId, startDate, endDate } = req.query;
    if (!kitchenId || !startDate || !endDate) {
      return res.status(400).json({
        success: false,
        message: 'kitchenId, startDate, and endDate are required',
      });
    }
    const report = await wasteService.getReportByDateRange(
      kitchenId as string,
      startDate as string,
      endDate as string
    );
    res.json({ success: true, data: report });
  })
);

// GET /api/waste/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const wasteLog = await wasteService.getById(req.params.id);
    res.json({ success: true, data: wasteLog });
  })
);

// POST /api/waste
router.post(
  '/',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const input = createWasteLogSchema.parse(req.body);
    const wasteLog = await wasteService.create({
      ...input,
      userId: req.user!.id,
    });
    res.status(201).json({ success: true, data: wasteLog });
  })
);

export default router;
