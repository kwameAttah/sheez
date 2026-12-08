import { Router } from 'express';
import { z } from 'zod';
import { dataManagementService, DataCategory } from '../services/data-management.service.js';
import { authenticate } from '../middleware/auth.js';
import { requireAdmin } from '../middleware/roleGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const validCategories: DataCategory[] = [
  'sales',
  'customers',
  'delivery_orders',
  'analytics',
  'inventory',
  'products',
  'kitchen',
  'finance',
  'sms',
  'feedback',
  'coupons',
  'media',
];

const categoriesSchema = z.object({
  categories: z
    .array(z.enum(validCategories as [DataCategory, ...DataCategory[]]))
    .min(1, 'Select at least one category'),
});

const purgeSchema = categoriesSchema.extend({
  confirmText: z.literal('DELETE', {
    errorMap: () => ({ message: 'You must type DELETE to confirm' }),
  }),
});

// All data-management operations are ADMIN-only.

// GET /api/data-management/counts
router.get(
  '/counts',
  authenticate,
  requireAdmin,
  asyncHandler(async (_req, res) => {
    const counts = await dataManagementService.getCounts();
    res.json({ success: true, data: counts });
  })
);

// POST /api/data-management/archive — soft delete (recoverable)
router.post(
  '/archive',
  authenticate,
  requireAdmin,
  asyncHandler(async (req, res) => {
    const { categories } = categoriesSchema.parse(req.body);
    const result = await dataManagementService.archive(categories, req.user!.id);
    res.json({ success: true, data: result });
  })
);

// GET /api/data-management/archives — list archive batches
router.get(
  '/archives',
  authenticate,
  requireAdmin,
  asyncHandler(async (_req, res) => {
    const archives = await dataManagementService.listArchives();
    res.json({ success: true, data: archives });
  })
);

// POST /api/data-management/archives/:id/restore
router.post(
  '/archives/:id/restore',
  authenticate,
  requireAdmin,
  asyncHandler(async (req, res) => {
    const result = await dataManagementService.restore(req.params.id);
    res.json({ success: true, data: result });
  })
);

// DELETE /api/data-management/archives/:id — permanently drop an archive
router.delete(
  '/archives/:id',
  authenticate,
  requireAdmin,
  asyncHandler(async (req, res) => {
    await dataManagementService.deleteArchive(req.params.id);
    res.json({ success: true, data: { id: req.params.id } });
  })
);

// POST /api/data-management/purge — permanent hard delete (kept for operators)
router.post(
  '/purge',
  authenticate,
  requireAdmin,
  asyncHandler(async (req, res) => {
    const { categories } = purgeSchema.parse(req.body);
    const results = await dataManagementService.purge(categories);
    res.json({ success: true, data: results });
  })
);

export default router;
