import { Router } from 'express';
import { z } from 'zod';
import { smsWalletManagementService } from '../../services/super-admin/sms-wallet-management.service.js';
import { asyncHandler } from '../../middleware/errorHandler.js';

const router = Router();

// GET /super-admin/sms-wallet/tenants/:tenantId/balance
router.get(
  '/tenants/:tenantId/balance',
  asyncHandler(async (req, res) => {
    const data = await smsWalletManagementService.getTenantSmsBalance(req.params.tenantId);
    res.json({ success: true, data });
  })
);

// POST /super-admin/sms-wallet/tenants/:tenantId/adjust
const adjustSchema = z.object({
  amount: z.number(),
  reason: z.string().min(1).max(500),
});

router.post(
  '/tenants/:tenantId/adjust',
  asyncHandler(async (req, res) => {
    const { amount, reason } = adjustSchema.parse(req.body);
    const data = await smsWalletManagementService.adjustTenantSmsBalance(
      req.params.tenantId,
      amount,
      reason,
      req.superAdmin!.id,
    );
    res.json({ success: true, data });
  })
);

// GET /super-admin/sms-wallet/tenants/:tenantId/transactions
router.get(
  '/tenants/:tenantId/transactions',
  asyncHandler(async (req, res) => {
    const data = await smsWalletManagementService.getTenantSmsTransactions(
      req.params.tenantId,
      {
        page: req.query.page ? Number(req.query.page) : undefined,
        limit: req.query.limit ? Number(req.query.limit) : undefined,
        type: req.query.type as string | undefined,
      },
    );
    res.json({ success: true, ...data });
  })
);

export default router;
