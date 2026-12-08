import { Router } from 'express';
import { z } from 'zod';
import { StockAdjustmentType } from '../constants/enums.js';
import { stockService } from '../services/stock.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const createAdjustmentSchema = z.object({
  productId: z.string(),
  type: z.nativeEnum(StockAdjustmentType),
  quantity: z.number().int().positive(),
  reason: z.string().optional(),
  reference: z.string().optional(),
  // Optional: what one unit cost on a receipt (decimal cedis). Recorded on the
  // adjustment for the books (finance_accounting stock valuation); ignored by
  // everything else.
  unitCost: z.number().min(0).optional(),
});

const transferSchema = z.object({
  productId: z.string(),
  fromBranchId: z.string(),
  toBranchId: z.string(),
  quantity: z.number().int().positive(),
  reason: z.string().optional(),
});

// GET /api/stock
router.get(
  '/',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const { categoryId, lowStockOnly } = req.query;
    const result = await stockService.getStockLevels({
      categoryId: categoryId as string,
      lowStockOnly: lowStockOnly === 'true',
    });
    res.json({ success: true, data: result });
  })
);

// GET /api/stock/adjustments
router.get(
  '/adjustments',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const { productId, type, startDate, endDate, page, limit } = req.query;
    const result = await stockService.getAdjustments({
      productId: productId as string,
      type: type as StockAdjustmentType,
      startDate: startDate ? new Date(startDate as string) : undefined,
      endDate: endDate ? new Date(endDate as string) : undefined,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// POST /api/stock/adjust
router.post(
  '/adjust',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const input = createAdjustmentSchema.parse(req.body);
    const adjustment = await stockService.createAdjustment({
      ...input,
      userId: req.user!.id,
    });
    res.status(201).json({ success: true, data: adjustment });
  })
);

// POST /api/stock/transfer — move stock between branches (PER_BRANCH only)
router.post(
  '/transfer',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const input = transferSchema.parse(req.body);
    const result = await stockService.transferStock({ ...input, userId: req.user!.id });
    res.status(201).json({ success: true, data: result });
  })
);

export default router;
