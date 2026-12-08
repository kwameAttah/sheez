import { Router } from 'express';
import { z } from 'zod';
import { ingredientService } from '../services/ingredient.service.js';
import { ingredientConsumptionService } from '../services/ingredient-consumption.service.js';
import { kitchenMovementsService } from '../services/kitchen-movements.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const ingredientUnitEnum = z.enum(['KG', 'G', 'L', 'ML', 'PCS', 'BAG', 'CRATE', 'CARTON']);

const ingredientCategoryEnum = z.enum([
  'PROTEIN',
  'SEAFOOD',
  'PRODUCE',
  'STAPLES',
  'DAIRY',
  'CONDIMENTS',
  'PANTRY',
  'BEVERAGE',
  'PREPARED',
  'PACKAGING',
  'DISPOSABLES',
]);

// Optional purchase→stock conversion (see IngredientConversionInput). `unit`
// stays the stock/consume unit; these describe how the ingredient is bought.
const conversionFields = {
  purchaseUnit: z.string().max(40).nullish(),
  unitsPerPurchase: z.number().positive().nullish(),
  intermediateUnit: ingredientUnitEnum.nullish(),
  intermediateQtyPerPurchase: z.number().positive().nullish(),
};

const createIngredientSchema = z.object({
  name: z.string().min(1),
  unit: ingredientUnitEnum,
  costPerUnit: z.number().min(0),
  category: ingredientCategoryEnum.nullish(),
  ...conversionFields,
});

const updateIngredientSchema = z.object({
  name: z.string().min(1).optional(),
  unit: ingredientUnitEnum.optional(),
  costPerUnit: z.number().min(0).optional(),
  isActive: z.boolean().optional(),
  category: ingredientCategoryEnum.nullish(),
  ...conversionFields,
});

const updateStockSchema = z.object({
  kitchenId: z.string().min(1),
  ingredientId: z.string().min(1),
  currentStock: z.number().min(0).optional(),
  minStock: z.number().min(0).optional(),
});

const receiveStockSchema = z
  .object({
    kitchenId: z.string().min(1),
    ingredientId: z.string().min(1),
    // Provide exactly one: `quantity` in stock units (legacy) OR `purchaseQuantity`
    // in the ingredient's purchase unit (converted server-side via unitsPerPurchase).
    quantity: z.number().positive().optional(),
    purchaseQuantity: z.number().positive().optional(),
    unitCost: z.number().min(0).optional(),
    totalCost: z.number().min(0).optional(),
    note: z.string().max(500).optional(),
  })
  .refine((d) => (d.quantity !== undefined) !== (d.purchaseQuantity !== undefined), {
    message: 'Provide exactly one of quantity or purchaseQuantity',
  });

// GET /api/ingredients
router.get(
  '/',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const { search, unit, isActive, category, page, limit } = req.query;
    const result = await ingredientService.list({
      search: search as string,
      unit: unit as any,
      isActive: isActive === 'true' ? true : isActive === 'false' ? false : undefined,
      category: category as string | undefined,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/ingredients/low-stock
router.get(
  '/low-stock',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const { kitchenId } = req.query;
    const lowStock = await ingredientService.getLowStock(kitchenId as string);
    res.json({ success: true, data: lowStock });
  })
);

// GET /api/ingredients/shortfalls — sales that could NOT take their ingredients
// because kitchen stock was empty. Deduction caps at zero instead of failing the
// sale, so without this the kitchen running dry is completely silent.
// MUST stay above `/:id` or that route swallows it.
router.get(
  '/shortfalls',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const days = Math.min(Math.max(parseInt(String(req.query.days ?? '7'), 10) || 7, 1), 90);
    const data = await ingredientConsumptionService.listRecentShortfalls(days);
    res.json({ success: true, data });
  })
);

// GET /api/ingredients/movements — the kitchen ledger: every ingredient that
// entered or left (sales, deliveries, waste), newest first.
// MUST stay above `/:id` or that route swallows it.
router.get(
  '/movements',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const limit = Math.min(Math.max(parseInt(String(req.query.limit ?? '40'), 10) || 40, 10), 200);

    // `from` is the client's own range start (it knows the viewer's timezone —
    // "today" is a local midnight, not a UTC one). `days` stays supported for
    // clients released before paging existed.
    const parse = (v: unknown): Date | null => {
      if (typeof v !== 'string' || !v) return null;
      const d = new Date(v);
      return Number.isNaN(d.getTime()) ? null : d;
    };
    let from = parse(req.query.from);
    if (!from) {
      const days = Math.min(Math.max(parseInt(String(req.query.days ?? '30'), 10) || 30, 1), 365);
      from = new Date(Date.now() - days * 24 * 60 * 60 * 1000);
    }

    const data = await kitchenMovementsService.list(
      { from, before: parse(req.query.before) },
      limit
    );
    res.json({ success: true, data });
  })
);

// GET /api/ingredients/kitchen/:kitchenId/stock
router.get(
  '/kitchen/:kitchenId/stock',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const result = await ingredientService.getStockByKitchen(req.params.kitchenId);
    res.json({ success: true, data: result });
  })
);

// GET /api/ingredients/:id/purchases — recent stock deliveries for an ingredient
router.get(
  '/:id/purchases',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const { kitchenId, limit } = req.query;
    const purchases = await ingredientService.listPurchases(req.params.id, {
      kitchenId: kitchenId as string | undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, data: purchases });
  })
);

// GET /api/ingredients/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('inventory.view'),
  asyncHandler(async (req, res) => {
    const ingredient = await ingredientService.getById(req.params.id);
    res.json({ success: true, data: ingredient });
  })
);

// POST /api/ingredients
router.post(
  '/',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const input = createIngredientSchema.parse(req.body);
    const ingredient = await ingredientService.create(input);
    res.status(201).json({ success: true, data: ingredient });
  })
);

// PUT /api/ingredients/stock (must be before /:id to avoid matching "stock" as an id)
router.put(
  '/stock',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const input = updateStockSchema.parse(req.body);
    const stock = await ingredientService.updateStock(input);
    res.json({ success: true, data: stock });
  })
);

// POST /api/ingredients/stock/receive — record a delivery: ADDS quantity to the
// kitchen's stock and logs it in ingredient_purchases (purchased/consumed/left).
router.post(
  '/stock/receive',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const input = receiveStockSchema.parse(req.body);
    const stock = await ingredientService.receiveStock(input, req.user!.id);
    res.status(201).json({ success: true, data: stock });
  })
);

// PUT /api/ingredients/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const input = updateIngredientSchema.parse(req.body);
    const ingredient = await ingredientService.update(req.params.id, input);
    res.json({ success: true, data: ingredient });
  })
);

// DELETE /api/ingredients/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('inventory.adjust'),
  asyncHandler(async (req, res) => {
    const result = await ingredientService.delete(req.params.id);
    res.json({ success: true, data: result });
  })
);

export default router;
