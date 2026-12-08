import { Router } from 'express';
import { z } from 'zod';
import { categoryService } from '../services/category.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const createCategorySchema = z.object({
  name: z.string().min(1),
  description: z.string().optional(),
  color: z.string().optional(),
  sortOrder: z.number().optional(),
  group: z.string().optional(),
  isBuckets: z.boolean().optional(),
  // Branches whose till sells this category; null or [] = every branch.
  branchIds: z.array(z.string().min(1)).max(100).nullable().optional(),
});

const updateCategorySchema = z.object({
  name: z.string().min(1).optional(),
  description: z.string().optional(),
  color: z.string().optional(),
  sortOrder: z.number().optional(),
  isActive: z.boolean().optional(),
  group: z.string().optional(),
  isBuckets: z.boolean().optional(),
  // Branches whose till sells this category; null or [] = every branch.
  branchIds: z.array(z.string().min(1)).max(100).nullable().optional(),
});

// GET /api/categories
router.get(
  '/',
  authenticate,
  requirePermission('products.view'),
  asyncHandler(async (req, res) => {
    const includeInactive = req.query.includeInactive === 'true';
    const categories = await categoryService.list(includeInactive);
    res.json({ success: true, data: categories });
  })
);

// GET /api/categories/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('products.view'),
  asyncHandler(async (req, res) => {
    const category = await categoryService.getById(req.params.id);
    res.json({ success: true, data: category });
  })
);

// POST /api/categories
router.post(
  '/',
  authenticate,
  requirePermission('categories.manage'),
  asyncHandler(async (req, res) => {
    const input = createCategorySchema.parse(req.body);
    const category = await categoryService.create(input);
    res.status(201).json({ success: true, data: category });
  })
);

// PUT /api/categories/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('categories.manage'),
  asyncHandler(async (req, res) => {
    const input = updateCategorySchema.parse(req.body);
    const category = await categoryService.update(req.params.id, input);
    res.json({ success: true, data: category });
  })
);

// DELETE /api/categories/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('categories.manage'),
  asyncHandler(async (req, res) => {
    const result = await categoryService.delete(req.params.id);
    res.json({ success: true, data: result });
  })
);

export default router;
