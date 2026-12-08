import { Router } from 'express';
import { z } from 'zod';
import { storefrontDesignService } from '../services/storefront-design.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

// Loose on purpose: the service owns the rules (caps, names, defaults) and turns
// a violation into a sentence the editor can show; zod only rejects wrong types.
const designSchema = z.object({
  layout: z.string().max(20).optional(),
  takeOrders: z.boolean().optional(),
  menuSource: z.string().max(20).optional(),
  itemStyle: z.string().max(20).optional(),
  categoryStyle: z.string().max(20).optional(),
  showcase: z
    .object({
      bannerUrl: z.string().url().max(2048).nullable().optional(),
      headline: z.string().max(400).nullable().optional(),
      subline: z.string().max(800).nullable().optional(),
      featuredIds: z.array(z.string().max(128)).max(200).optional(),
    })
    .optional(),
});

const menuSchema = z.object({ mains: z.array(z.any()).max(200) });

const menuItemSchema = z.object({
  productId: z.string().trim().min(1).max(128),
  mainId: z.string().min(1).max(64),
  subId: z.string().min(1).max(64).nullable().optional(),
});

// GET /api/storefront-design
// Layout, take-orders switch, menu source and the Showcase content.
router.get(
  '/',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await storefrontDesignService.get() });
  })
);

// PUT /api/storefront-design — partial; an omitted key is left alone.
router.put(
  '/',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = designSchema.parse(req.body);
    res.json({ success: true, data: await storefrontDesignService.update(input) });
  })
);

// GET /api/storefront-design/menu — the custom menu tree, raw (unfiltered ids).
router.get(
  '/menu',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: { mains: await storefrontDesignService.getMenu() } });
  })
);

// PUT /api/storefront-design/menu — replaces the whole tree.
router.put(
  '/menu',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const { mains } = menuSchema.parse(req.body);
    res.json({ success: true, data: { mains: await storefrontDesignService.saveMenu(mains) } });
  })
);

// POST /api/storefront-design/menu/items — put one product on the custom menu
// (the product form's "Add to my online menu"), without replacing the tree.
router.post(
  '/menu/items',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = menuItemSchema.parse(req.body);
    res.json({ success: true, data: { mains: await storefrontDesignService.addMenuItem(input) } });
  })
);

export default router;
