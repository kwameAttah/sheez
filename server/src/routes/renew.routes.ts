import { Router } from 'express';
import { z } from 'zod';
import { asyncHandler } from '../middleware/errorHandler.js';
import { renewalLinkService } from '../services/renewal-link.service.js';

/**
 * The public renewal page (`/renew/{token}`) — where the grace-period SMS lands.
 * No auth: the unguessable token is the whole gate, exactly as it is for
 * `/apply/{token}`. See `renewal-link.service.ts` for why that is the right
 * trade here (the link can read a store's name and pay its bill; nothing else).
 *
 * Mounted OUTSIDE the tenant-scoped chain — the person opening it has no
 * session, and the store it belongs to is very likely mid-grace, which the
 * subscription guard would otherwise be busy blocking.
 */

const router = Router();

const tokenSchema = z.object({ token: z.string().min(8).max(128) });

// GET /api/renew/:token — store name, what is owed, and where the dates stand.
router.get(
  '/:token',
  asyncHandler(async (req, res) => {
    const { token } = tokenSchema.parse(req.params);
    const data = await renewalLinkService.status(token);
    res.json({ success: true, data });
  }),
);

// POST /api/renew/:token/checkout — start the Paystack payment.
const checkoutSchema = z.object({
  // Optional: the receipt goes to the store's owner email unless the payer
  // gives their own (the person paying may not be the account holder).
  email: z.string().email().optional(),
});

router.post(
  '/:token/checkout',
  asyncHandler(async (req, res) => {
    const { token } = tokenSchema.parse(req.params);
    const { email } = checkoutSchema.parse(req.body ?? {});
    const data = await renewalLinkService.startCheckout(token, { email });
    res.json({ success: true, data });
  }),
);

// GET /api/renew/:token/verify/:reference — confirm and apply. Idempotent, and
// races the Paystack webhook safely (both go through `applyRenewal`, which
// no-ops on an already-SUCCESS payment).
router.get(
  '/:token/verify/:reference',
  asyncHandler(async (req, res) => {
    const { token } = tokenSchema.parse(req.params);
    const reference = String(req.params.reference);
    const data = await renewalLinkService.verify(token, reference);
    res.json({ success: true, data });
  }),
);

export default router;
