import { Router } from 'express';
import { z } from 'zod';
import { customerTierService } from '../services/customer-tier.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const createTierSchema = z.object({
  name: z.string().min(1),
  color: z.string().optional(),
  sortOrder: z.number().int().optional(),
  minOrders: z.number().int().nullable().optional(),
  minSpent: z.number().nullable().optional(),
  ruleLogic: z.enum(['AND', 'OR']).optional(),
  isDefault: z.boolean().optional(),
  isActive: z.boolean().optional(),
});

const updateTierSchema = z.object({
  name: z.string().min(1).optional(),
  color: z.string().optional(),
  sortOrder: z.number().int().optional(),
  minOrders: z.number().int().nullable().optional(),
  minSpent: z.number().nullable().optional(),
  ruleLogic: z.enum(['AND', 'OR']).optional(),
  isDefault: z.boolean().optional(),
  isActive: z.boolean().optional(),
});

// GET /api/customer-tiers
router.get(
  '/',
  authenticate,
  requirePermission('customers.view'),
  asyncHandler(async (_req, res) => {
    const tiers = await customerTierService.list();
    res.json({ success: true, data: tiers });
  })
);

// POST /api/customer-tiers
router.post(
  '/',
  authenticate,
  requirePermission('customers.manage_tiers'),
  asyncHandler(async (req, res) => {
    const input = createTierSchema.parse(req.body);
    const tier = await customerTierService.create(input);
    res.status(201).json({ success: true, data: tier });
  })
);

// PUT /api/customer-tiers/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('customers.manage_tiers'),
  asyncHandler(async (req, res) => {
    const input = updateTierSchema.parse(req.body);
    const tier = await customerTierService.update(req.params.id, input);
    res.json({ success: true, data: tier });
  })
);

// DELETE /api/customer-tiers/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('customers.manage_tiers'),
  asyncHandler(async (req, res) => {
    await customerTierService.delete(req.params.id);
    res.json({ success: true, message: 'Tier deleted' });
  })
);

// POST /api/customer-tiers/re-evaluate
router.post(
  '/re-evaluate',
  authenticate,
  requirePermission('customers.manage_tiers'),
  asyncHandler(async (_req, res) => {
    const result = await customerTierService.reEvaluateAll();
    res.json({ success: true, ...result });
  })
);

export default router;
