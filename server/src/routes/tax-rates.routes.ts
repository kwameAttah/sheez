import { Router } from 'express';
import { z } from 'zod';
import { taxRateService } from '../services/tax-rate.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const taxTypeEnum = z.enum(['VAT', 'GST', 'SALES_TAX', 'SERVICE_TAX', 'NHIL', 'GETFUND_LEVY', 'COVID_LEVY', 'TOURISM_LEVY']);

const createTaxRateSchema = z.object({
  name: z.string().min(1),
  code: z.string().optional(),
  type: taxTypeEnum.optional(),
  rate: z.number().min(0).max(100),
  appliesToAll: z.boolean().optional(),
  isDefault: z.boolean().optional(),
  description: z.string().optional(),
  showOnReceipt: z.boolean().optional(),
  computeOrder: z.number().int().min(0).optional(),
  isCompounding: z.boolean().optional(),
});

const updateTaxRateSchema = z.object({
  name: z.string().min(1).optional(),
  code: z.string().optional().nullable(),
  type: taxTypeEnum.optional(),
  rate: z.number().min(0).max(100).optional(),
  appliesToAll: z.boolean().optional(),
  isDefault: z.boolean().optional(),
  description: z.string().optional().nullable(),
  isActive: z.boolean().optional(),
  showOnReceipt: z.boolean().optional(),
  computeOrder: z.number().int().min(0).optional(),
  isCompounding: z.boolean().optional(),
});

// GET /api/tax-rates
router.get(
  '/',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const taxRates = await taxRateService.list();
    res.json({ success: true, data: taxRates });
  })
);

// GET /api/tax-rates/collected
router.get(
  '/collected',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query;
    if (!startDate || !endDate) {
      return res.status(400).json({
        success: false,
        message: 'startDate and endDate are required',
      });
    }
    const summary = await taxRateService.getTaxCollectedSummary(
      startDate as string,
      endDate as string
    );
    res.json({ success: true, data: summary });
  })
);

// POST /api/tax-rates/period-summary
router.post(
  '/period-summary',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const { periodStart, periodEnd } = req.body;
    if (!periodStart || !periodEnd) {
      return res.status(400).json({
        success: false,
        message: 'periodStart and periodEnd are required',
      });
    }
    const summary = await taxRateService.createTaxPeriodSummary(periodStart, periodEnd);
    res.status(201).json({ success: true, data: summary });
  })
);

// GET /api/tax-rates/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const taxRate = await taxRateService.getById(req.params.id);
    res.json({ success: true, data: taxRate });
  })
);

// POST /api/tax-rates
router.post(
  '/',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = createTaxRateSchema.parse(req.body);
    const taxRate = await taxRateService.create(input);
    res.status(201).json({ success: true, data: taxRate });
  })
);

// PUT /api/tax-rates/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = updateTaxRateSchema.parse(req.body);
    const taxRate = await taxRateService.update(req.params.id, input);
    res.json({ success: true, data: taxRate });
  })
);

// DELETE /api/tax-rates/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const result = await taxRateService.delete(req.params.id);
    res.json({ success: true, message: result.message });
  })
);

export default router;
