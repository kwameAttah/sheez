import { Router } from 'express';
import { z } from 'zod';
import { dailyCashService } from '../services/daily-cash.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const reconciliationStatusEnum = z.enum(['PENDING', 'BALANCED', 'VARIANCE']);

const createRecordSchema = z.object({
  recordDate: z.string(),
  openingCash: z.number().min(0),
});

const reconcileSchema = z.object({
  actualCash: z.number().min(0),
  notes: z.string().optional(),
});

// GET /api/daily-cash
router.get(
  '/',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const { status, startDate, endDate, page, limit } = req.query;
    const result = await dailyCashService.list({
      status: status as any,
      startDate: startDate as string,
      endDate: endDate as string,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/daily-cash/today
router.get(
  '/today',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const record = await dailyCashService.getTodayRecord();
    res.json({ success: true, data: record });
  })
);

// GET /api/daily-cash/:date
router.get(
  '/:date',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const record = await dailyCashService.getByDate(req.params.date);
    res.json({ success: true, data: record });
  })
);

// POST /api/daily-cash
router.post(
  '/',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const input = createRecordSchema.parse(req.body);
    const record = await dailyCashService.create(input);
    res.status(201).json({ success: true, data: record });
  })
);

// PUT /api/daily-cash/:date/reconcile
router.put(
  '/:date/reconcile',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const input = reconcileSchema.parse(req.body);
    const record = await dailyCashService.reconcile(req.params.date, {
      ...input,
      userId: req.user!.id,
    });
    res.json({ success: true, data: record });
  })
);

// PUT /api/daily-cash/:date/update-totals
router.put(
  '/:date/update-totals',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const record = await dailyCashService.updateTotals(req.params.date);
    res.json({ success: true, data: record });
  })
);

export default router;
