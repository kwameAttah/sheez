import { Router } from 'express';
import { z } from 'zod';
import { creditManagementService } from '../../services/super-admin/credit-management.service.js';
import { asyncHandler } from '../../middleware/errorHandler.js';

const router = Router();

// ==================== Credit Pricing ====================

// GET /super-admin/credits/pricing
router.get(
  '/pricing',
  asyncHandler(async (_req, res) => {
    const data = await creditManagementService.getCreditPricing();
    res.json({ success: true, data });
  })
);

// PUT /super-admin/credits/pricing/:actionKey
const updatePricingSchema = z.object({
  creditsRequired: z.number().int().min(0),
});

router.put(
  '/pricing/:actionKey',
  asyncHandler(async (req, res) => {
    const { creditsRequired } = updatePricingSchema.parse(req.body);
    const data = await creditManagementService.updateCreditPricing(
      req.params.actionKey,
      creditsRequired,
    );
    res.json({ success: true, data });
  })
);

// ==================== Credit Packages ====================

// GET /super-admin/credits/packages
router.get(
  '/packages',
  asyncHandler(async (_req, res) => {
    const data = await creditManagementService.getCreditPackages();
    res.json({ success: true, data });
  })
);

// POST /super-admin/credits/packages
const createPackageSchema = z.object({
  name: z.string().min(1).max(100),
  credits: z.number().int().min(1),
  price: z.number().positive(),
  bonusCredits: z.number().int().min(0).optional(),
  isActive: z.boolean().optional(),
  isPopular: z.boolean().optional(),
  sortOrder: z.number().int().optional(),
});

router.post(
  '/packages',
  asyncHandler(async (req, res) => {
    const input = createPackageSchema.parse(req.body);
    const data = await creditManagementService.createCreditPackage(input);
    res.status(201).json({ success: true, data });
  })
);

// PATCH /super-admin/credits/packages/:id
const updatePackageSchema = z.object({
  name: z.string().min(1).max(100).optional(),
  credits: z.number().int().min(1).optional(),
  price: z.number().positive().optional(),
  bonusCredits: z.number().int().min(0).optional(),
  isActive: z.boolean().optional(),
  isPopular: z.boolean().optional(),
  sortOrder: z.number().int().optional(),
});

router.patch(
  '/packages/:id',
  asyncHandler(async (req, res) => {
    const input = updatePackageSchema.parse(req.body);
    const data = await creditManagementService.updateCreditPackage(req.params.id, input);
    res.json({ success: true, data });
  })
);

// DELETE /super-admin/credits/packages/:id
router.delete(
  '/packages/:id',
  asyncHandler(async (req, res) => {
    await creditManagementService.deleteCreditPackage(req.params.id);
    res.json({ success: true, message: 'Package deleted' });
  })
);

// ==================== Tenant Credit Management ====================

// GET /super-admin/credits/tenants/:tenantId/balance
router.get(
  '/tenants/:tenantId/balance',
  asyncHandler(async (req, res) => {
    const data = await creditManagementService.getTenantCreditBalance(req.params.tenantId);
    res.json({ success: true, data });
  })
);

// POST /super-admin/credits/tenants/:tenantId/adjust
const adjustSchema = z.object({
  amount: z.number().int(),
  reason: z.string().min(1).max(500),
});

router.post(
  '/tenants/:tenantId/adjust',
  asyncHandler(async (req, res) => {
    const { amount, reason } = adjustSchema.parse(req.body);
    const data = await creditManagementService.adjustTenantCredits(
      req.params.tenantId,
      amount,
      reason,
      req.superAdmin!.id,
    );
    res.json({ success: true, data });
  })
);

export default router;
