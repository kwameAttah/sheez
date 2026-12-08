import { Router } from 'express';
import { z } from 'zod';
import { recipeService } from '../services/recipe.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const ingredientUnitEnum = z.enum(['KG', 'G', 'L', 'ML', 'PCS', 'BAG', 'CRATE', 'CARTON']);

const recipeIngredientSchema = z.object({
  ingredientId: z.string().optional(),
  subRecipeId: z.string().optional(),
  quantity: z.number().min(0),
  unit: ingredientUnitEnum,
});

const createRecipeSchema = z.object({
  // Optional: derived from the linked product's name when omitted.
  name: z.string().min(1).optional(),
  description: z.string().optional(),
  productId: z.string().optional(),
  // Portions produced per run; defaults to 1 (lines = what ONE sold product
  // consumes). Divides cost-per-portion and ingredient deductions, so zero
  // would be a divide-by-zero.
  yield: z.number().positive().optional(),
  yieldUnit: z.string().optional(),
  isSemiFinished: z.boolean().optional(),
  ingredients: z.array(recipeIngredientSchema).min(1),
});

const updateRecipeSchema = z.object({
  name: z.string().min(1).optional(),
  description: z.string().optional(),
  productId: z.string().nullable().optional(),
  yield: z.number().positive().optional(),
  yieldUnit: z.string().optional(),
  isSemiFinished: z.boolean().optional(),
  isActive: z.boolean().optional(),
  ingredients: z.array(recipeIngredientSchema).optional(),
});

// GET /api/recipes
router.get(
  '/',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const { search, isSemiFinished, isActive, page, limit } = req.query;
    const result = await recipeService.list({
      search: search as string,
      isSemiFinished: isSemiFinished === 'true' ? true : isSemiFinished === 'false' ? false : undefined,
      isActive: isActive === 'true' ? true : isActive === 'false' ? false : undefined,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/recipes/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const recipe = await recipeService.getById(req.params.id);
    res.json({ success: true, data: recipe });
  })
);

// POST /api/recipes
router.post(
  '/',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const input = createRecipeSchema.parse(req.body);
    const recipe = await recipeService.create(input);
    res.status(201).json({ success: true, data: recipe });
  })
);

// POST /api/recipes/calculate-cost
router.post(
  '/calculate-cost',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const { ingredients } = req.body;
    const result = await recipeService.calculateCost(ingredients);
    res.json({ success: true, data: result });
  })
);

// PUT /api/recipes/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const input = updateRecipeSchema.parse(req.body);
    const recipe = await recipeService.update(req.params.id, input);
    res.json({ success: true, data: recipe });
  })
);

// POST /api/recipes/:id/recalculate-cost
router.post(
  '/:id/recalculate-cost',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const recipe = await recipeService.recalculateCost(req.params.id);
    res.json({ success: true, data: recipe });
  })
);

// POST /api/recipes/:id/duplicate
router.post(
  '/:id/duplicate',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const recipe = await recipeService.duplicate(req.params.id);
    res.status(201).json({ success: true, data: recipe });
  })
);

// DELETE /api/recipes/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const result = await recipeService.delete(req.params.id);
    res.json({ success: true, data: result });
  })
);

export default router;
