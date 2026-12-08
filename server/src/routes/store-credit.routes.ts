import { Router } from 'express';
import { z } from 'zod';
import { storeCreditService } from '../services/store-credit.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

/**
 * Admin management of customer store credit — the money issued when an online
 * order is cancelled with the "store credit instead of refund" option. Staff
 * review outstanding credit and mark an entry "used/served" once the customer
 * spends it on a later order (redemption is admin-tracked, not automatic).
 */
const router = Router();

// GET /api/store-credit?status=OUTSTANDING|REDEEMED&customerId=&page=&limit=
router.get(
  '/',
  authenticate,
  requirePermission('customers.view'),
  asyncHandler(async (req, res) => {
    const q = z
      .object({
        status: z.enum(['OUTSTANDING', 'REDEEMED']).optional(),
        customerId: z.string().optional(),
        page: z.coerce.number().int().min(1).optional(),
        limit: z.coerce.number().int().min(1).max(200).optional(),
      })
      .parse(req.query);
    const result = await storeCreditService.list(q);
    res.json({ success: true, ...result });
  })
);

// GET /api/store-credit/summary — outstanding total + count (admin header).
router.get(
  '/summary',
  authenticate,
  requirePermission('customers.view'),
  asyncHandler(async (_req, res) => {
    const summary = await storeCreditService.summary();
    res.json({ success: true, data: summary });
  })
);

// GET /api/store-credit/customer/:customerId/balance
router.get(
  '/customer/:customerId/balance',
  authenticate,
  requirePermission('customers.view'),
  asyncHandler(async (req, res) => {
    const cents = await storeCreditService.getBalanceCents(req.params.customerId);
    res.json({ success: true, data: { balance: cents / 100 } });
  })
);

// POST /api/store-credit/grant — manually issue credit to a customer.
// Covers any online order (public storefront or pre-order) whose cancellation is
// handled by staff, plus ad-hoc goodwill credit. `orderId`/`orderNumber` link it
// to the source order for the audit trail.
router.post(
  '/grant',
  authenticate,
  requirePermission('customers.edit'),
  asyncHandler(async (req, res) => {
    const input = z
      .object({
        customerId: z.string().min(1),
        amount: z.number().positive(),
        reason: z.string().max(300).optional(),
        orderId: z.string().optional(),
        orderNumber: z.string().optional(),
      })
      .parse(req.body);
    const entry = await storeCreditService.issue({
      customerId: input.customerId,
      amountCents: Math.round(input.amount * 100),
      reason: input.reason?.trim() || 'Store credit granted by staff',
      sourceOrderId: input.orderId ?? null,
      sourceOrderNumber: input.orderNumber ?? null,
      userId: req.user!.id,
    });
    res.status(201).json({ success: true, data: entry });
  })
);

// POST /api/store-credit/:id/redeem — mark an issued credit as used/served.
router.post(
  '/:id/redeem',
  authenticate,
  requirePermission('customers.edit'),
  asyncHandler(async (req, res) => {
    const { note } = z
      .object({ note: z.string().max(300).optional() })
      .parse(req.body ?? {});
    const entry = await storeCreditService.markRedeemed(req.params.id, {
      note,
      userId: req.user!.id,
    });
    res.json({ success: true, data: entry });
  })
);

export default router;
