import { Router } from 'express';
import { z } from 'zod';
import { kitchenService } from '../services/kitchen.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const createKitchenSchema = z.object({
  name: z.string().min(1),
  address: z.string().optional(),
});

const updateKitchenSchema = z.object({
  name: z.string().min(1).optional(),
  address: z.string().optional(),
  isActive: z.boolean().optional(),
});

// GET /api/kitchens
router.get(
  '/',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const { isActive } = req.query;
    const kitchens = await kitchenService.list({
      isActive: isActive === 'true' ? true : isActive === 'false' ? false : undefined,
    });
    res.json({ success: true, data: kitchens });
  })
);

// GET /api/kitchens/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const kitchen = await kitchenService.getById(req.params.id);
    res.json({ success: true, data: kitchen });
  })
);

// GET /api/kitchens/:id/stock
router.get(
  '/:id/stock',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const kitchen = await kitchenService.getWithStock(req.params.id);
    res.json({ success: true, data: kitchen });
  })
);

// GET /api/kitchens/:id/dashboard
router.get(
  '/:id/dashboard',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const stats = await kitchenService.getDashboardStats(req.params.id);
    res.json({ success: true, data: stats });
  })
);

// POST /api/kitchens
router.post(
  '/',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const input = createKitchenSchema.parse(req.body);
    const kitchen = await kitchenService.create(input);
    res.status(201).json({ success: true, data: kitchen });
  })
);

// PUT /api/kitchens/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const input = updateKitchenSchema.parse(req.body);
    const kitchen = await kitchenService.update(req.params.id, input);
    res.json({ success: true, data: kitchen });
  })
);

// DELETE /api/kitchens/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const result = await kitchenService.delete(req.params.id);
    res.json({ success: true, data: result });
  })
);

export default router;
