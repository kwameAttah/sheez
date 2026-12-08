import { Router } from 'express';
import { z } from 'zod';
import { vendorInvoiceService } from '../services/vendor-invoice.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const invoiceStatusEnum = z.enum([
  'DRAFT',
  'PENDING',
  'PARTIALLY_PAID',
  'PAID',
  'OVERDUE',
  'CANCELLED',
]);
const paymentMethodEnum = z.enum(['CASH', 'CARD', 'MOBILE_MONEY']);

const invoiceItemSchema = z.object({
  description: z.string().min(1),
  quantity: z.number().min(0),
  unitPrice: z.number().min(0),
  categoryId: z.string().optional(),
});

const createInvoiceSchema = z.object({
  vendorId: z.string().min(1),
  invoiceNumber: z.string().min(1),
  invoiceDate: z.string(),
  dueDate: z.string(),
  categoryId: z.string().optional(),
  items: z.array(invoiceItemSchema).min(1),
  taxAmount: z.number().min(0).optional(),
  notes: z.string().optional(),
});

const recordPaymentSchema = z.object({
  amount: z.number().min(0),
  paymentMethod: paymentMethodEnum.optional(),
  reference: z.string().optional(),
  notes: z.string().optional(),
});

// GET /api/vendor-invoices
router.get(
  '/',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const { vendorId, status, startDate, endDate, overdue, page, limit } = req.query;
    const result = await vendorInvoiceService.list({
      vendorId: vendorId as string,
      status: status as any,
      startDate: startDate as string,
      endDate: endDate as string,
      overdue: overdue === 'true',
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/vendor-invoices/aging
router.get(
  '/aging',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const report = await vendorInvoiceService.getAgingReport();
    res.json({ success: true, data: report });
  })
);

// GET /api/vendor-invoices/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const invoice = await vendorInvoiceService.getById(req.params.id);
    res.json({ success: true, data: invoice });
  })
);

// POST /api/vendor-invoices
router.post(
  '/',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = createInvoiceSchema.parse(req.body);
    const invoice = await vendorInvoiceService.create({
      ...input,
      userId: req.user!.id,
    });
    res.status(201).json({ success: true, data: invoice });
  })
);

// POST /api/vendor-invoices/:id/payments
router.post(
  '/:id/payments',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = recordPaymentSchema.parse(req.body);
    const invoice = await vendorInvoiceService.recordPayment(req.params.id, {
      ...input,
      userId: req.user!.id,
    });
    res.status(201).json({ success: true, data: invoice });
  })
);

export default router;
