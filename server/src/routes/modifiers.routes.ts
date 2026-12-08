import { Router } from 'express';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { modifierService } from '../services/modifier.service.js';

const router = Router();

// GET /api/modifiers — list all active groups
router.get(
  '/',
  requirePermission('modifiers.view'),
  asyncHandler(async (_req, res) => {
    const groups = await modifierService.listGroups();
    res.json({ success: true, data: groups });
  })
);

// GET /api/modifiers/:id — get group with modifiers + products
router.get(
  '/:id',
  requirePermission('modifiers.view'),
  asyncHandler(async (req, res) => {
    const group = await modifierService.getGroup(req.params.id);
    res.json({ success: true, data: group });
  })
);

// POST /api/modifiers — create group (optionally with modifiers)
router.post(
  '/',
  requirePermission('modifiers.manage'),
  asyncHandler(async (req, res) => {
    const group = await modifierService.createGroup(req.body);
    res.status(201).json({ success: true, data: group });
  })
);

// PUT /api/modifiers/:id — update group
router.put(
  '/:id',
  requirePermission('modifiers.manage'),
  asyncHandler(async (req, res) => {
    const group = await modifierService.updateGroup(req.params.id, req.body);
    res.json({ success: true, data: group });
  })
);

// DELETE /api/modifiers/:id — soft-delete group
router.delete(
  '/:id',
  requirePermission('modifiers.manage'),
  asyncHandler(async (req, res) => {
    await modifierService.deleteGroup(req.params.id);
    res.json({ success: true, message: 'Modifier group deleted' });
  })
);

// POST /api/modifiers/:id/modifiers — add modifier to group
router.post(
  '/:id/modifiers',
  requirePermission('modifiers.manage'),
  asyncHandler(async (req, res) => {
    const modifier = await modifierService.addModifier(req.params.id, req.body);
    res.status(201).json({ success: true, data: modifier });
  })
);

// PUT /api/modifiers/items/:id — update a modifier
router.put(
  '/items/:id',
  requirePermission('modifiers.manage'),
  asyncHandler(async (req, res) => {
    const modifier = await modifierService.updateModifier(req.params.id, req.body);
    res.json({ success: true, data: modifier });
  })
);

// DELETE /api/modifiers/items/:id — delete a modifier
router.delete(
  '/items/:id',
  requirePermission('modifiers.manage'),
  asyncHandler(async (req, res) => {
    await modifierService.deleteModifier(req.params.id);
    res.json({ success: true, message: 'Modifier deleted' });
  })
);

// POST /api/modifiers/:id/products — assign products to group
router.post(
  '/:id/products',
  requirePermission('modifiers.manage'),
  asyncHandler(async (req, res) => {
    const { productIds } = req.body;
    const results = await modifierService.assignProducts(req.params.id, productIds);
    res.json({ success: true, data: results });
  })
);

// DELETE /api/modifiers/:id/products/:productId — unassign product
router.delete(
  '/:id/products/:productId',
  requirePermission('modifiers.manage'),
  asyncHandler(async (req, res) => {
    await modifierService.unassignProduct(req.params.id, req.params.productId);
    res.json({ success: true, message: 'Product unassigned' });
  })
);

export default router;
