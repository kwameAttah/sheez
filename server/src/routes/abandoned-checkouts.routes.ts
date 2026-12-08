import { Router } from 'express';
import { z } from 'zod';
import {
  abandonedCheckoutService,
  isRecoveryStage,
  RECOVERY_STAGES,
} from '../services/abandoned-checkout.service.js';
import { authenticate } from '../middleware/auth.js';
import { featureGuard } from '../middleware/featureGuard.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

/**
 * Abandoned checkouts — pay-online orders the customer never paid for, and the
 * shop's follow-up pipeline over them.
 *
 * Double-gated on purpose, and BOTH halves live here rather than in the client:
 *   - featureGuard: the `abandoned_checkouts` platform feature, OFF by default,
 *     toggled per tenant from the System Console. Hiding the nav item is UX; a
 *     module nobody enabled must not be reachable by anyone who knows the URL.
 *   - requirePermission: seeded to OWNER and MANAGER only.
 *
 * The whole module is entitlement-gated at the router, so a new endpoint added
 * below cannot forget the flag.
 */
router.use(authenticate, featureGuard('abandoned_checkouts'));

const stageSchema = z
  .object({
    stage: z.enum(RECOVERY_STAGES).optional(),
    // `null` clears the note; omitted leaves it alone.
    note: z.string().max(500).nullable().optional(),
  })
  .refine((v) => v.stage !== undefined || v.note !== undefined, {
    message: 'Provide a stage, a note, or both',
  });

// GET /api/abandoned-checkouts?stage=NEW
router.get(
  '/',
  requirePermission('abandoned_checkouts.view'),
  asyncHandler(async (req, res) => {
    const stage = req.query.stage as string | undefined;
    const result = await abandonedCheckoutService.list({
      stage: isRecoveryStage(stage) ? stage : undefined,
    });
    res.json({ success: true, data: result });
  })
);

// GET /api/abandoned-checkouts/:id
router.get(
  '/:id',
  requirePermission('abandoned_checkouts.view'),
  asyncHandler(async (req, res) => {
    const order = await abandonedCheckoutService.getById(req.params.id as string);
    res.json({ success: true, data: order });
  })
);

// PATCH /api/abandoned-checkouts/:id — move along the pipeline and/or note it
router.patch(
  '/:id',
  requirePermission('abandoned_checkouts.manage'),
  asyncHandler(async (req, res) => {
    const input = stageSchema.parse(req.body);
    const order = await abandonedCheckoutService.setStage(req.params.id as string, input, {
      userId: req.user!.id,
      userName: req.user!.name ?? null,
    });
    res.json({ success: true, data: order });
  })
);

// POST /api/abandoned-checkouts/:id/release — accept the unpaid order
//
// Lifts the payment veil by hand so the order reaches staff. It stays UNPAID
// (paymentStatus PENDING), so the register collects the full amount at settle.
router.post(
  '/:id/release',
  requirePermission('abandoned_checkouts.manage'),
  asyncHandler(async (req, res) => {
    const order = await abandonedCheckoutService.release(req.params.id as string, {
      userId: req.user!.id,
      userName: req.user!.name ?? null,
    });
    res.json({ success: true, data: order });
  })
);

export default router;
