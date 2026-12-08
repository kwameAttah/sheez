import { Router } from 'express';
import { z } from 'zod';
import { PaymentMethod, OrderType, UserRole } from '../constants/enums.js';
import { salesService } from '../services/sales.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const voidSaleSchema = z.object({
  reason: z.string().min(1),
});

// GET /api/sales/pending - Get pending take-away/delivery orders
// NOTE: This route MUST come before /:id to avoid matching "pending" as an ID
router.get(
  '/pending',
  authenticate,
  requirePermission('sales.view'),
  asyncHandler(async (req, res) => {
    const { orderType } = req.query;
    const result = await salesService.getPendingOrders(orderType as OrderType);
    res.json({ success: true, data: result });
  })
);

// GET /api/sales/summary
// NOTE: This route MUST come before /:id to avoid matching "summary" as an ID
router.get(
  '/summary',
  authenticate,
  // sales.view (not reports.view) so non-manager sales viewers can fetch THEIR
  // OWN stats; the handler scopes the data by role below. ADMIN/MANAGER hold
  // sales.view too, so the all-data path is unchanged.
  requirePermission('sales.view'),
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query;
    // Non-managers only see their own stats; ADMIN/MANAGER see everything.
    const seesAll =
      req.user!.role === UserRole.SYSTEM_ADMIN ||
      req.user!.role === UserRole.OWNER ||
      req.user!.role === UserRole.ADMIN ||
      req.user!.role === UserRole.MANAGER;
    const summary = await salesService.getSummary(
      startDate ? new Date(startDate as string) : undefined,
      endDate ? new Date(endDate as string) : undefined,
      seesAll ? undefined : req.user!.id
    );
    res.json({ success: true, data: summary });
  })
);

// GET /api/sales
router.get(
  '/',
  authenticate,
  requirePermission('sales.view'),
  asyncHandler(async (req, res) => {
    const {
      startDate,
      endDate,
      paymentMethod,
      sessionId,
      userId,
      isVoided,
      orderType,
      page,
      limit,
    } = req.query;

    // Non-managers only see their own sales; ADMIN/MANAGER see all (and may
    // optionally narrow to a specific user via the `userId` query param).
    const seesAll =
      req.user!.role === UserRole.SYSTEM_ADMIN ||
      req.user!.role === UserRole.OWNER ||
      req.user!.role === UserRole.ADMIN ||
      req.user!.role === UserRole.MANAGER;
    const effectiveUserId = seesAll ? (userId as string | undefined) : req.user!.id;

    const result = await salesService.list({
      startDate: startDate ? new Date(startDate as string) : undefined,
      endDate: endDate ? new Date(endDate as string) : undefined,
      paymentMethod: paymentMethod as PaymentMethod,
      sessionId: sessionId as string,
      userId: effectiveUserId,
      isVoided: isVoided === 'true' ? true : isVoided === 'false' ? false : undefined,
      orderType: orderType as OrderType,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/sales/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('sales.view'),
  asyncHandler(async (req, res) => {
    const sale = await salesService.getById(req.params.id);
    res.json({ success: true, data: sale });
  })
);

// POST /api/sales/:id/pickup - Mark order as picked up
router.post(
  '/:id/pickup',
  authenticate,
  requirePermission('sales.view'),
  asyncHandler(async (req, res) => {
    const sale = await salesService.markAsPickedUp(req.params.id);
    res.json({ success: true, data: sale });
  })
);

// POST /api/sales/:id/void
router.post(
  '/:id/void',
  authenticate,
  requirePermission('pos.sales.void'),
  asyncHandler(async (req, res) => {
    const input = voidSaleSchema.parse(req.body);
    const sale = await salesService.void(
      req.params.id,
      req.user!.id,
      input.reason
    );
    res.json({ success: true, data: sale });
  })
);

export default router;
