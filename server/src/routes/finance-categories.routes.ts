import { Router } from 'express';
import { z } from 'zod';
import { financeCategoryService } from '../services/finance-category.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const transactionTypeEnum = z.enum(['INCOME', 'EXPENSE']);

const createCategorySchema = z.object({
  name: z.string().min(1),
  type: transactionTypeEnum,
  parentCategory: z.string().optional(),
  description: z.string().optional(),
  sortOrder: z.number().optional(),
});

const updateCategorySchema = z.object({
  name: z.string().min(1).optional(),
  type: transactionTypeEnum.optional(),
  parentCategory: z.string().optional().nullable(),
  description: z.string().optional().nullable(),
  sortOrder: z.number().optional(),
  isActive: z.boolean().optional(),
});

// GET /api/finance-categories
router.get(
  '/',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const { type } = req.query;
    const categories = await financeCategoryService.list(type as any);
    res.json({ success: true, data: categories });
  })
);

// GET /api/finance-categories/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const category = await financeCategoryService.getById(req.params.id);
    res.json({ success: true, data: category });
  })
);

// POST /api/finance-categories
router.post(
  '/',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = createCategorySchema.parse(req.body);
    const category = await financeCategoryService.create(input);
    res.status(201).json({ success: true, data: category });
  })
);

// PUT /api/finance-categories/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = updateCategorySchema.parse(req.body);
    const category = await financeCategoryService.update(req.params.id, input);
    res.json({ success: true, data: category });
  })
);

// DELETE /api/finance-categories/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const result = await financeCategoryService.delete(req.params.id);
    res.json({ success: true, message: result.message });
  })
);

export default router;
