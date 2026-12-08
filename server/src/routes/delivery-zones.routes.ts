import { Router } from 'express';
import { z } from 'zod';
import { deliveryZoneService } from '../services/delivery-zone.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const createZoneSchema = z.object({
  name: z.string().min(1),
  description: z.string().optional(),
  areas: z.array(z.string()).optional(),
  deliveryFee: z.number().min(0),
  minOrderAmount: z.number().min(0).optional(),
  estimatedTime: z.number().min(0).optional(),
  sortOrder: z.number().optional(),
});

const updateZoneSchema = z.object({
  name: z.string().min(1).optional(),
  description: z.string().optional().nullable(),
  areas: z.array(z.string()).optional(),
  deliveryFee: z.number().min(0).optional(),
  minOrderAmount: z.number().min(0).optional(),
  estimatedTime: z.number().min(0).optional(),
  sortOrder: z.number().optional(),
  isActive: z.boolean().optional(),
});

// GET /api/delivery-zones
router.get(
  '/',
  authenticate,
  requirePermission('delivery.view'),
  asyncHandler(async (req, res) => {
    const { activeOnly } = req.query;
    const zones = await deliveryZoneService.list(activeOnly === 'true');
    res.json({ success: true, data: zones });
  })
);

// GET /api/delivery-zones/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('delivery.view'),
  asyncHandler(async (req, res) => {
    const zone = await deliveryZoneService.getById(req.params.id);
    res.json({ success: true, data: zone });
  })
);

// POST /api/delivery-zones
router.post(
  '/',
  authenticate,
  requirePermission('delivery.assign'),
  asyncHandler(async (req, res) => {
    const input = createZoneSchema.parse(req.body);
    const zone = await deliveryZoneService.create(input);
    res.status(201).json({ success: true, data: zone });
  })
);

// PUT /api/delivery-zones/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('delivery.assign'),
  asyncHandler(async (req, res) => {
    const input = updateZoneSchema.parse(req.body);
    const zone = await deliveryZoneService.update(req.params.id, input);
    res.json({ success: true, data: zone });
  })
);

// DELETE /api/delivery-zones/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('delivery.assign'),
  asyncHandler(async (req, res) => {
    await deliveryZoneService.delete(req.params.id);
    res.json({ success: true, message: 'Zone deactivated' });
  })
);

export default router;
