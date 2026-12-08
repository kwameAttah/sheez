import { Router } from 'express';
import { z } from 'zod';
import { subscriptionService } from '../../services/super-admin/subscription.service.js';
import { asyncHandler } from '../../middleware/errorHandler.js';

const router = Router();

const createSubscriptionSchema = z.object({
  tenantId: z.string().min(1),
  planId: z.string().min(1),
  billingCycle: z.enum(['MONTHLY', 'ANNUAL']).optional(),
  currentPeriodStart: z.string().datetime().optional(),
  currentPeriodEnd: z.string().datetime(),
  paystackSubscriptionCode: z.string().optional(),
  paystackCustomerCode: z.string().optional(),
});

const updateSubscriptionSchema = z.object({
  planId: z.string().min(1).optional(),
  billingCycle: z.enum(['MONTHLY', 'ANNUAL']).optional(),
  status: z.enum(['ACTIVE', 'PAST_DUE', 'CANCELLED', 'EXPIRED']).optional(),
  currentPeriodEnd: z.string().datetime().optional(),
  paystackSubscriptionCode: z.string().optional(),
  paystackCustomerCode: z.string().optional(),
});

const cancelSchema = z.object({
  reason: z.string().optional(),
});

// GET /super-admin/subscriptions
router.get(
  '/',
  asyncHandler(async (req, res) => {
    const { page, limit, tenantId, planId, status, sortBy, sortOrder } = req.query;
    const result = await subscriptionService.list({
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
      tenantId: tenantId as string,
      planId: planId as string,
      status: status as string,
      sortBy: sortBy as string,
      sortOrder: sortOrder as 'asc' | 'desc',
    });
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/subscriptions
router.post(
  '/',
  asyncHandler(async (req, res) => {
    const input = createSubscriptionSchema.parse(req.body);
    const result = await subscriptionService.create(input, req.superAdmin!.id);
    res.status(201).json({ success: true, data: result });
  })
);

// PATCH /super-admin/subscriptions/:id
router.patch(
  '/:id',
  asyncHandler(async (req, res) => {
    const input = updateSubscriptionSchema.parse(req.body);
    const result = await subscriptionService.update(req.params.id, input, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/subscriptions/:id/cancel
router.post(
  '/:id/cancel',
  asyncHandler(async (req, res) => {
    const { reason } = cancelSchema.parse(req.body);
    const result = await subscriptionService.cancel(req.params.id, reason, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

export default router;
