import { Router } from 'express';
import { z } from 'zod';
import { budgetService } from '../services/budget.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const budgetPeriodEnum = z.enum(['WEEKLY', 'MONTHLY', 'QUARTERLY', 'YEARLY']);

const createBudgetSchema = z.object({
  categoryId: z.string().min(1),
  period: budgetPeriodEnum,
  periodStart: z.string(),
  periodEnd: z.string(),
  budgetAmount: z.number().min(0),
  notes: z.string().optional(),
});

const updateBudgetSchema = z.object({
  budgetAmount: z.number().min(0).optional(),
  notes: z.string().optional().nullable(),
});

// GET /api/budgets
router.get(
  '/',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const { categoryId, period, startDate, endDate, page, limit } = req.query;
    const result = await budgetService.list({
      categoryId: categoryId as string,
      period: period as any,
      startDate: startDate as string,
      endDate: endDate as string,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/budgets/vs-actual
router.get(
  '/vs-actual',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const { periodStart, periodEnd } = req.query;
    if (!periodStart || !periodEnd) {
      return res.status(400).json({
        success: false,
        message: 'periodStart and periodEnd are required',
      });
    }
    const result = await budgetService.getBudgetVsActual(
      periodStart as string,
      periodEnd as string
    );
    res.json({ success: true, data: result });
  })
);

// GET /api/budgets/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const budget = await budgetService.getById(req.params.id);
    res.json({ success: true, data: budget });
  })
);

// POST /api/budgets
router.post(
  '/',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = createBudgetSchema.parse(req.body);
    const budget = await budgetService.create({
      ...input,
      userId: req.user!.id,
    });
    res.status(201).json({ success: true, data: budget });
  })
);

// PUT /api/budgets/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = updateBudgetSchema.parse(req.body);
    const budget = await budgetService.update(req.params.id, input);
    res.json({ success: true, data: budget });
  })
);

// PUT /api/budgets/:id/update-actuals
router.put(
  '/:id/update-actuals',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const budget = await budgetService.updateActuals(req.params.id);
    res.json({ success: true, data: budget });
  })
);

// DELETE /api/budgets/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const result = await budgetService.delete(req.params.id);
    res.json({ success: true, message: result.message });
  })
);

export default router;
