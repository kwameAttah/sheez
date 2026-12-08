import { Router } from 'express';
import { z } from 'zod';
import { financeTransactionService } from '../services/finance-transaction.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const transactionTypeEnum = z.enum(['INCOME', 'EXPENSE']);
const paymentMethodEnum = z.enum(['CASH', 'CARD', 'MOBILE_MONEY']);

const createTransactionSchema = z.object({
  type: transactionTypeEnum,
  categoryId: z.string().min(1),
  amount: z.number().min(0),
  description: z.string().min(1),
  notes: z.string().optional(),
  vendor: z.string().optional(),
  invoiceNumber: z.string().optional(),
  paymentMethod: paymentMethodEnum.optional(),
  isPaid: z.boolean().optional(),
  transactionDate: z.string().optional(),
});

const updateTransactionSchema = z.object({
  categoryId: z.string().optional(),
  amount: z.number().min(0).optional(),
  description: z.string().optional(),
  notes: z.string().optional().nullable(),
  vendor: z.string().optional().nullable(),
  invoiceNumber: z.string().optional().nullable(),
  paymentMethod: paymentMethodEnum.optional(),
  isPaid: z.boolean().optional(),
  paidAt: z.string().optional().nullable(),
  transactionDate: z.string().optional(),
});

// GET /api/finance-transactions
router.get(
  '/',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const { type, categoryId, startDate, endDate, isPaid, page, limit } = req.query;
    const result = await financeTransactionService.list({
      type: type as any,
      categoryId: categoryId as string,
      startDate: startDate as string,
      endDate: endDate as string,
      isPaid: isPaid === 'true' ? true : isPaid === 'false' ? false : undefined,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/finance-transactions/summary
router.get(
  '/summary',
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
    const summary = await financeTransactionService.getSummary(
      startDate as string,
      endDate as string
    );
    res.json({ success: true, data: summary });
  })
);

// GET /api/finance-transactions/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const transaction = await financeTransactionService.getById(req.params.id);
    res.json({ success: true, data: transaction });
  })
);

// POST /api/finance-transactions
router.post(
  '/',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = createTransactionSchema.parse(req.body);
    const transaction = await financeTransactionService.create({
      ...input,
      userId: req.user!.id,
    });
    res.status(201).json({ success: true, data: transaction });
  })
);

// PUT /api/finance-transactions/:id
router.put(
  '/:id',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = updateTransactionSchema.parse(req.body);
    const transaction = await financeTransactionService.update(req.params.id, input);
    res.json({ success: true, data: transaction });
  })
);

// DELETE /api/finance-transactions/:id
router.delete(
  '/:id',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const result = await financeTransactionService.delete(req.params.id, {
      id: req.user!.id,
      name: req.user!.name,
    });
    res.json({ success: true, message: result.message });
  })
);

export default router;
