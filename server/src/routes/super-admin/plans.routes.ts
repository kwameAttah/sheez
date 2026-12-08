import { Router } from 'express';
import { z } from 'zod';
import { planService } from '../../services/super-admin/plan.service.js';
import { asyncHandler } from '../../middleware/errorHandler.js';

const router = Router();

const createPlanSchema = z.object({
  tier: z.enum(['FREE', 'STARTER', 'PROFESSIONAL', 'ENTERPRISE']),
  name: z.string().min(1).max(100),
  description: z.string().max(500).optional(),
  billingModel: z.enum(['SUBSCRIPTION', 'CREDIT']).optional(),
  monthlyPrice: z.number().min(0).optional(),
  annualPrice: z.number().min(0).optional(),
  trialDays: z.number().int().min(0).optional(),
  trialCredits: z.number().int().min(0).optional(),
  maxUsers: z.number().int().min(1).optional(),
  maxProducts: z.number().int().min(1).optional(),
  maxSmsPerMonth: z.number().int().min(0).optional(),
  features: z.any().optional(),
  isActive: z.boolean().optional(),
  sortOrder: z.number().int().optional(),
});

const updatePlanSchema = z.object({
  name: z.string().min(1).max(100).optional(),
  description: z.string().max(500).optional(),
  billingModel: z.enum(['SUBSCRIPTION', 'CREDIT']).optional(),
  monthlyPrice: z.number().min(0).optional(),
  annualPrice: z.number().min(0).optional(),
  trialDays: z.number().int().min(0).optional(),
  trialCredits: z.number().int().min(0).optional(),
  maxUsers: z.number().int().min(1).optional(),
  maxProducts: z.number().int().min(1).optional(),
  maxSmsPerMonth: z.number().int().min(0).optional(),
  features: z.any().optional(),
  isActive: z.boolean().optional(),
  sortOrder: z.number().int().optional(),
});

// GET /super-admin/plans
router.get(
  '/',
  asyncHandler(async (_req, res) => {
    const result = await planService.list();
    res.json({ success: true, data: result });
  })
);

// GET /super-admin/plans/:id
router.get(
  '/:id',
  asyncHandler(async (req, res) => {
    const result = await planService.getById(req.params.id);
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/plans
router.post(
  '/',
  asyncHandler(async (req, res) => {
    const input = createPlanSchema.parse(req.body);
    const result = await planService.create(input);
    res.status(201).json({ success: true, data: result });
  })
);

// PATCH /super-admin/plans/:id
router.patch(
  '/:id',
  asyncHandler(async (req, res) => {
    const input = updatePlanSchema.parse(req.body);
    const result = await planService.update(req.params.id, input);
    res.json({ success: true, data: result });
  })
);

// DELETE /super-admin/plans/:id
router.delete(
  '/:id',
  asyncHandler(async (req, res) => {
    const result = await planService.delete(req.params.id);
    res.json({ success: true, data: result });
  })
);

export default router;
