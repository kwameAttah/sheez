import { Router } from 'express';
import { z } from 'zod';
import { creditWalletService } from '../services/credit-wallet.service.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { creditManagementService } from '../services/super-admin/credit-management.service.js';

const router = Router();

// GET /api/credits/wallet
router.get(
  '/wallet',
  requirePermission('billing.view'),
  asyncHandler(async (_req, res) => {
    const balance = await creditWalletService.getBalance();
    res.json({ success: true, data: balance });
  })
);

// GET /api/credits/transactions
router.get(
  '/transactions',
  requirePermission('billing.view'),
  asyncHandler(async (req, res) => {
    const { page, limit, type, featureType, startDate, endDate } = req.query;
    const result = await creditWalletService.getTransactions({
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
      type: type as string,
      featureType: featureType as string,
      startDate: startDate as string,
      endDate: endDate as string,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/credits/packages — available credit packages (from central DB)
router.get(
  '/packages',
  requirePermission('billing.view'),
  asyncHandler(async (_req, res) => {
    const all = await creditManagementService.getCreditPackages();
    res.json({ success: true, data: all.filter((p) => p.isActive) });
  })
);

// GET /api/credits/pricing — credit costs per feature (from central DB)
router.get(
  '/pricing',
  requirePermission('billing.view'),
  asyncHandler(async (_req, res) => {
    const all = await creditManagementService.getCreditPricing();
    res.json({ success: true, data: all.filter((p) => p.isActive) });
  })
);

// POST /api/credits/purchase — initiate credit purchase
const purchaseSchema = z.object({
  packageId: z.string().min(1),
  email: z.string().email(),
  callbackUrl: z.string().url(),
});

router.post(
  '/purchase',
  requirePermission('billing.manage'),
  asyncHandler(async (req, res) => {
    const input = purchaseSchema.parse(req.body);
    const result = await creditWalletService.initPurchase({
      ...input,
      userId: req.user!.id,
    });
    res.json({ success: true, data: result });
  })
);

// GET /api/credits/verify/:reference — verify purchase
router.get(
  '/verify/:reference',
  requirePermission('billing.manage'),
  asyncHandler(async (req, res) => {
    const result = await creditWalletService.verifyPurchase(
      req.params.reference,
      req.user!.id,
    );
    res.json({ success: true, data: result });
  })
);

export default router;
