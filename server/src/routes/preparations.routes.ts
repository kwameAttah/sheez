import { Router } from 'express';
import { z } from 'zod';
import { preparationService } from '../services/preparation.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const prepStatusEnum = z.enum(['ACTIVE', 'DEPLETED', 'EXPIRED']);

const createPreparationSchema = z.object({
  kitchenId: z.string().min(1),
  recipeId: z.string().min(1).optional(),
  productId: z.string().min(1).optional(),
  quantityMade: z.number().min(0),
  actualCost: z.number().min(0).optional(),
  expiresAt: z.string().optional(),
});

const updatePreparationSchema = z.object({
  quantityLeft: z.number().min(0).optional(),
  status: prepStatusEnum.optional(),
  actualCost: z.number().min(0).optional(),
});

// GET /api/preparations
router.get(
  '/',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const { kitchenId, recipeId, status, startDate, endDate, page, limit } = req.query;
    const result = await preparationService.list({
      kitchenId: kitchenId as string,
      recipeId: recipeId as string,
      status: status as any,
      startDate: startDate as string,
      endDate: endDate as string,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/preparations/active
router.get(
  '/active',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const { kitchenId } = req.query;
    const preparations = await preparationService.getActive(kitchenId as string);
    res.json({ success: true, data: preparations });
  })
);

// GET /api/preparations/stats
router.get(
  '/stats',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const { kitchenId, startDate, endDate } = req.query;
    const stats = await preparationService.getStats(
      kitchenId as string,
      startDate as string,
      endDate as string
    );
    res.json({ success: true, data: stats });
  })
);

// GET /api/preparations/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const preparation = await preparationService.getById(req.params.id);
    res.json({ success: true, data: preparation });
  })
);

// POST /api/preparations
router.post(
  '/',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const input = createPreparationSchema.parse(req.body);
    const preparation = await preparationService.create({
      ...input,
      userId: req.user!.id,
    });
    res.status(201).json({ success: true, data: preparation });
  })
);

// POST /api/preparations/:id/duplicate
router.post(
  '/:id/duplicate',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const preparation = await preparationService.duplicate(req.params.id, req.user!.id);
    res.status(201).json({ success: true, data: preparation });
  })
);

// PUT /api/preparations/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const input = updatePreparationSchema.parse(req.body);
    const preparation = await preparationService.update(req.params.id, input);
    res.json({ success: true, data: preparation });
  })
);

// POST /api/preparations/mark-expired
router.post(
  '/mark-expired',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (_req, res) => {
    const result = await preparationService.markExpired();
    res.json({ success: true, data: result });
  })
);

export default router;
