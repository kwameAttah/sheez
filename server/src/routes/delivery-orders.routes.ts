import { Router } from 'express';
import { z } from 'zod';
import { deliveryOrderService } from '../services/delivery-order.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const paymentMethodEnum = z.enum(['CASH', 'CARD', 'MOBILE_MONEY']);
const orderChannelEnum = z.enum(['PHONE', 'WALK_IN', 'ONLINE']);
const orderStatusEnum = z.enum([
  'PENDING',
  'CONFIRMED',
  'PREPARING',
  'READY',
  'DISPATCHED',
  'DELIVERED',
  'CANCELLED',
]);

const orderItemSchema = z.object({
  productId: z.string().min(1),
  quantity: z.number().int().min(1),
  notes: z.string().optional(),
  modifiers: z.array(
    z.object({
      modifierId: z.string().min(1),
      groupId: z.string().min(1),
    })
  ).optional(),
});

const createOrderSchema = z.object({
  customerId: z.string().min(1),
  deliveryAddress: z.string().min(1),
  landmark: z.string().optional(),
  deliveryZoneId: z.string().optional(),
  channel: orderChannelEnum.optional(),
  items: z.array(orderItemSchema).min(1),
  discount: z.number().min(0).optional(),
  paymentMethod: paymentMethodEnum.optional(),
  customerNotes: z.string().optional(),
  internalNotes: z.string().optional(),
  isScheduled: z.boolean().optional(),
  scheduledFor: z.string().datetime().optional(),
});

const updateStatusSchema = z.object({
  status: orderStatusEnum,
  notes: z.string().optional(),
  cancelReason: z.string().optional(),
});

const assignDriverSchema = z.object({
  driverId: z.string().min(1),
});

const recordPaymentSchema = z.object({
  amountPaid: z.number().min(0),
  paymentMethod: paymentMethodEnum,
});

// GET /api/delivery-orders
router.get(
  '/',
  authenticate,
  requirePermission('delivery.view'),
  asyncHandler(async (req, res) => {
    const { status, customerId, driverId, isGiftOrder, startDate, endDate, deliveryDateStart, deliveryDateEnd, page, limit } = req.query;
    const result = await deliveryOrderService.list({
      status: status as any,
      customerId: customerId as string,
      driverId: driverId as string,
      isGiftOrder: isGiftOrder !== undefined ? isGiftOrder === 'true' : undefined,
      startDate: startDate as string,
      endDate: endDate as string,
      deliveryDateStart: deliveryDateStart as string,
      deliveryDateEnd: deliveryDateEnd as string,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/delivery-orders/active
router.get(
  '/active',
  authenticate,
  requirePermission('delivery.view'),
  asyncHandler(async (req, res) => {
    const orders = await deliveryOrderService.getActiveOrders();
    res.json({ success: true, data: orders });
  })
);

// GET /api/delivery-orders/stats
router.get(
  '/stats',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query;
    const stats = await deliveryOrderService.getStats({
      startDate: startDate as string | undefined,
      endDate: endDate as string | undefined,
    });
    res.json({ success: true, data: stats });
  })
);

// GET /api/delivery-orders/:id
router.get(
  '/:id',
  authenticate,
  requirePermission('delivery.view'),
  asyncHandler(async (req, res) => {
    const order = await deliveryOrderService.getById(req.params.id, {
      assertBranch: true,
    });
    res.json({ success: true, data: order });
  })
);

// POST /api/delivery-orders
router.post(
  '/',
  authenticate,
  requirePermission('delivery.create'),
  asyncHandler(async (req, res) => {
    const input = createOrderSchema.parse(req.body);
    const order = await deliveryOrderService.create({
      ...input,
      takenById: req.user!.id,
    });
    res.status(201).json({ success: true, data: order });
  })
);

// PUT /api/delivery-orders/:id/status
router.put(
  '/:id/status',
  authenticate,
  requirePermission('delivery.update_status'),
  asyncHandler(async (req, res) => {
    const input = updateStatusSchema.parse(req.body);
    const order = await deliveryOrderService.updateStatus(
      req.params.id,
      input.status,
      req.user!.id,
      input.notes,
      input.cancelReason
    );
    res.json({ success: true, data: order });
  })
);

// PUT /api/delivery-orders/:id/assign
router.put(
  '/:id/assign',
  authenticate,
  requirePermission('delivery.assign'),
  asyncHandler(async (req, res) => {
    const input = assignDriverSchema.parse(req.body);
    const order = await deliveryOrderService.assignDriver(
      req.params.id,
      input.driverId,
      req.user!.id
    );
    res.json({ success: true, data: order });
  })
);

// PUT /api/delivery-orders/:id/payment
router.put(
  '/:id/payment',
  authenticate,
  requirePermission('delivery.update_status'),
  asyncHandler(async (req, res) => {
    const input = recordPaymentSchema.parse(req.body);
    const order = await deliveryOrderService.recordPayment(
      req.params.id,
      input.amountPaid,
      input.paymentMethod,
      req.user!.id
    );
    res.json({ success: true, data: order });
  })
);

// Driver routes
// GET /api/delivery-orders/driver/active
router.get(
  '/driver/active',
  authenticate,
  requirePermission('delivery.update_status'),
  asyncHandler(async (req, res) => {
    const orders = await deliveryOrderService.getDriverActiveOrders(req.user!.id);
    res.json({ success: true, data: orders });
  })
);

// PUT /api/delivery-orders/:id/deliver
router.put(
  '/:id/deliver',
  authenticate,
  requirePermission('delivery.update_status'),
  asyncHandler(async (req, res) => {
    const order = await deliveryOrderService.markDelivered(
      req.params.id,
      req.user!.id
    );
    res.json({ success: true, data: order });
  })
);

export default router;

/**
 * Internal sweep router — mounted before the auth/tenant chain, guarded by a
 * shared secret so only the scheduler (Cloud Function → Cloud Run) can drive it.
 * Mirrors `internalPayoutRouter` in payout.routes.ts.
 *
 * Cancels pay-online orders the customer never paid for. They're already hidden
 * from staff; this stops them piling up holding order numbers and coupons.
 */
export const internalOrdersRouter = Router();

internalOrdersRouter.post(
  '/expire-awaiting-payment',
  asyncHandler(async (req, res) => {
    const secret = process.env.PAYOUT_SWEEP_SECRET;
    if (!secret) {
      return res.status(500).json({ success: false, message: 'Order sweep not configured' });
    }
    if (req.headers['x-payout-secret'] !== secret) {
      return res.status(403).json({ success: false, message: 'Forbidden' });
    }
    const olderThanMinutes = Number(req.body?.olderThanMinutes) || 30;
    const summary = await deliveryOrderService.expireAwaitingPaymentAllTenants(olderThanMinutes);
    res.json({ success: true, data: summary });
  })
);
