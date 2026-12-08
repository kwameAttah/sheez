import { Router } from 'express';
import { z } from 'zod';
import { vendorService } from '../services/vendor.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const createVendorSchema = z.object({
  name: z.string().min(1),
  contactPerson: z.string().optional(),
  email: z.string().email().optional(),
  phone: z.string().optional(),
  address: z.string().optional(),
  paymentTermDays: z.number().min(0).optional(),
  notes: z.string().optional(),
});

const updateVendorSchema = z.object({
  name: z.string().min(1).optional(),
  contactPerson: z.string().optional().nullable(),
  email: z.string().email().optional().nullable(),
  phone: z.string().optional().nullable(),
  address: z.string().optional().nullable(),
  paymentTermDays: z.number().min(0).optional(),
  notes: z.string().optional().nullable(),
  isActive: z.boolean().optional(),
});

// GET /api/vendors
router.get(
  '/',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const { search, isActive, page, limit } = req.query;
    const result = await vendorService.list({
      search: search as string,
      isActive: isActive === 'true' ? true : isActive === 'false' ? false : undefined,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/vendors/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const vendor = await vendorService.getById(req.params.id);
    res.json({ success: true, data: vendor });
  })
);

// POST /api/vendors
router.post(
  '/',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = createVendorSchema.parse(req.body);
    const vendor = await vendorService.create(input);
    res.status(201).json({ success: true, data: vendor });
  })
);

// PUT /api/vendors/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = updateVendorSchema.parse(req.body);
    const vendor = await vendorService.update(req.params.id, input);
    res.json({ success: true, data: vendor });
  })
);

// DELETE /api/vendors/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const result = await vendorService.delete(req.params.id);
    res.json({ success: true, message: result.message });
  })
);

export default router;
