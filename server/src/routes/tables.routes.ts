import { Router } from 'express';
import { z } from 'zod';
import { TableStatus } from '../constants/enums.js';
import { tableService } from '../services/table.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const createTableSchema = z.object({
  number: z.string().min(1),
  name: z.string().optional(),
  capacity: z.number().min(1).optional(),
  sortOrder: z.number().optional(),
});

const updateTableSchema = z.object({
  number: z.string().min(1).optional(),
  name: z.string().optional().nullable(),
  capacity: z.number().min(1).optional(),
  status: z.nativeEnum(TableStatus).optional(),
  sortOrder: z.number().optional(),
  isActive: z.boolean().optional(),
});

const updateStatusSchema = z.object({
  status: z.nativeEnum(TableStatus),
});

// GET /api/tables
router.get(
  '/',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const { activeOnly } = req.query;
    const tables = await tableService.list(activeOnly === 'true');
    res.json({ success: true, data: tables });
  })
);

// GET /api/tables/available
router.get(
  '/available',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (_req, res) => {
    const tables = await tableService.getAvailable();
    res.json({ success: true, data: tables });
  })
);

// GET /api/tables/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const table = await tableService.getById(req.params.id);
    res.json({ success: true, data: table });
  })
);

// POST /api/tables
router.post(
  '/',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = createTableSchema.parse(req.body);
    const table = await tableService.create(input);
    res.status(201).json({ success: true, data: table });
  })
);

// PUT /api/tables/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = updateTableSchema.parse(req.body);
    const table = await tableService.update(req.params.id, input);
    res.json({ success: true, data: table });
  })
);

// PATCH /api/tables/:id/status
router.patch(
  '/:id/status',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const { status } = updateStatusSchema.parse(req.body);
    const table = await tableService.updateStatus(req.params.id, status);
    res.json({ success: true, data: table });
  })
);

// DELETE /api/tables/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    await tableService.delete(req.params.id);
    res.json({ success: true, message: 'Table deactivated' });
  })
);

export default router;
