import { Router } from 'express';
import { z } from 'zod';
import { storefrontTermsService } from '../services/storefront-terms.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const updateTermsSchema = z.object({
  enabled: z.boolean().optional(),
  termsText: z.string().max(20000).optional(),
});

// GET /api/storefront-terms
// The tenant's storefront Terms of Service + Refund Policy (admin editor).
// Returns the pre-seeded default text for tenants that have never saved.
router.get(
  '/',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (_req, res) => {
    const terms = await storefrontTermsService.get();
    res.json({ success: true, data: terms });
  })
);

// PUT /api/storefront-terms
router.put(
  '/',
  authenticate,
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = updateTermsSchema.parse(req.body);
    const terms = await storefrontTermsService.update(input);
    res.json({ success: true, data: terms });
  })
);

export default router;
