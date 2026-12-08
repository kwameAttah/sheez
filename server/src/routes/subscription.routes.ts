import { Router } from 'express';
import { z } from 'zod';
import {
  tenantSubscriptionService,
  type RenewalCheckoutInput,
} from '../services/subscription.service.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { graceReminderService } from '../services/grace-reminder.service.js';

// /api/subscription — the tenant-facing subscription surface (status + renew by
// paying on the central gateway). Replaces the external hirobase portal the
// Flutter Subscription page used to call. This path is EXEMPT from the
// subscription-expiry guard: a blocked store must still be able to load this
// page and pay its way back in.

const router = Router();

// GET /api/subscription — status/dates/warnings/prices/payment history. Any
// authenticated tenant user: the app-wide banner needs it and it exposes no
// secrets. Management (dates, prices, warn/grace) is SYSTEM_ADMIN-only under
// /api/system/subscription.
router.get(
  '/',
  asyncHandler(async (req, res) => {
    const data = await tenantSubscriptionService.getSummary(req.tenantId!);
    res.json({ success: true, data });
  })
);

// POST /api/subscription/checkout — start a Paystack payment for the store's
// minimum term. billing.view (OWNER/MANAGER hold it; ADMIN passes hasPermission
// implicitly) — cashiers don't pay the store's subscription.
const checkoutSchema = z.object({
  email: z.string().email(),
  callbackUrl: z.string().url(),
});

router.post(
  '/checkout',
  requirePermission('billing.view'),
  asyncHandler(async (req, res) => {
    // Cast: this repo's zod/TS pairing infers parsed fields as optional (see the
    // identical pattern in super-admin routes); the schema guarantees presence.
    const input = checkoutSchema.parse(req.body) as Omit<RenewalCheckoutInput, 'userId'>;
    const data = await tenantSubscriptionService.initRenewal({
      ...input,
      userId: req.user!.id,
    });
    res.json({ success: true, data });
  })
);

// GET /api/subscription/verify/:reference — confirm with Paystack and apply the
// extension (idempotent; races safely with the webhook). Returns the refreshed
// summary so the client repaints in one round trip.
router.get(
  '/verify/:reference',
  requirePermission('billing.view'),
  asyncHandler(async (req, res) => {
    const result = await tenantSubscriptionService.verifyRenewal(String(req.params.reference), {
      expectedTenantId: req.tenantId!,
    });
    const summary = await tenantSubscriptionService.getSummary(req.tenantId!);
    res.json({ success: true, data: { ...result, summary } });
  })
);

export default router;

/**
 * Internal grace-reminder sweep — mounted before the auth/tenant chain and
 * guarded by a shared secret, so only the scheduler (Cloud Function → Cloud Run)
 * can drive it. Same shape as `internalPayoutRouter`, for the same reason: it
 * iterates every tenant, so it cannot live inside a tenant-scoped chain.
 *
 * `GRACE_SWEEP_SECRET` falls back to `PAYOUT_SWEEP_SECRET`, which is already
 * deployed on both Cloud Run and the functions runtime — one fewer secret to
 * roll out before this can run at all. Set its own value when you want the two
 * jobs to be revocable independently.
 */
export const internalSubscriptionRouter = Router();

internalSubscriptionRouter.post(
  '/grace-sweep',
  asyncHandler(async (req, res) => {
    const secret = process.env.GRACE_SWEEP_SECRET || process.env.PAYOUT_SWEEP_SECRET;
    if (!secret) {
      return res.status(500).json({ success: false, message: 'Grace sweep not configured' });
    }
    if (req.headers['x-grace-secret'] !== secret) {
      return res.status(403).json({ success: false, message: 'Forbidden' });
    }
    const summary = await graceReminderService.sweep();
    res.json({ success: true, data: summary });
  }),
);
