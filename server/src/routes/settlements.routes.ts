import { Router } from 'express';
import { z } from 'zod';
import { PaymentsError } from '@hirobase/payments-core';
import { asyncHandler } from '../middleware/errorHandler.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { settlementsService } from '../services/settlements.service.js';

const router = Router();

const MOMO_NETWORKS = ['MTN', 'VOD', 'ATL'] as const;

const bankSchema = z.object({
  businessName: z.string().min(1),
  bankCode: z.string().min(1),
  accountNumber: z.string().min(5),
  expectedAccountName: z.string().optional(),
  primaryContactEmail: z.string().email().optional(),
  primaryContactPhone: z.string().optional(),
  makeDefault: z.boolean().optional(),
});

const momoSchema = z.object({
  name: z.string().min(1),
  phone: z.string().min(10),
  network: z.enum(MOMO_NETWORKS),
  makeDefault: z.boolean().optional(),
});

const defaultSchema = z.object({
  method: z.enum(['bank', 'momo']),
});

const cashOutSchema = z.object({
  amount: z.number().positive(),
});

function tenantId(req: any): string {
  if (!req.tenantId) {
    throw new PaymentsError('permission_denied', 'No tenant context on request');
  }
  return req.tenantId as string;
}

function sendError(res: any, e: unknown) {
  if (e instanceof PaymentsError) {
    const status =
      e.code === 'invalid_argument' ? 400
      : e.code === 'not_found' ? 404
      : e.code === 'failed_precondition' ? 409
      : e.code === 'permission_denied' ? 403
      : e.code === 'rate_limited' ? 429
      : e.code === 'webhook_signature_invalid' ? 401
      : 500;
    return res
      .status(status)
      .json({ success: false, error: e.message, code: e.code, details: e.details });
  }
  console.error('[settlements] unexpected error', e);
  return res
    .status(500)
    .json({ success: false, error: (e as Error)?.message ?? 'Internal error' });
}

// GET /api/settlements/status
router.get(
  '/status',
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    try {
      const status = await settlementsService.getStatus(tenantId(req));
      res.json({ success: true, data: status });
    } catch (e) {
      return sendError(res, e);
    }
  })
);

// GET /api/settlements/banks
router.get(
  '/banks',
  requirePermission('settings.edit'),
  asyncHandler(async (_req, res) => {
    try {
      const banks = await settlementsService.listBanks();
      res.json({ success: true, data: banks });
    } catch (e) {
      return sendError(res, e);
    }
  })
);

// POST /api/settlements/bank
router.post(
  '/bank',
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    try {
      const body = bankSchema.parse(req.body);
      const settlement = await settlementsService.setupBank({
        restaurantId: tenantId(req),
        ...body,
      });
      res.json({ success: true, data: settlement });
    } catch (e) {
      return sendError(res, e);
    }
  })
);

// POST /api/settlements/momo
router.post(
  '/momo',
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    try {
      const body = momoSchema.parse(req.body);
      const settlement = await settlementsService.setupMomo({
        restaurantId: tenantId(req),
        ...body,
      });
      res.json({ success: true, data: settlement });
    } catch (e) {
      return sendError(res, e);
    }
  })
);

// POST /api/settlements/default
router.post(
  '/default',
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    try {
      const { method } = defaultSchema.parse(req.body);
      const settlement = await settlementsService.setDefault(tenantId(req), method);
      res.json({ success: true, data: settlement });
    } catch (e) {
      return sendError(res, e);
    }
  })
);

// `settings.edit`, like every sibling above (/status, /banks, /bank, /momo,
// /default). These two were the only endpoints in the file keyed off `finance.view`,
// which is not a defined permission at all — it appears nowhere in permissionDefs, so
// no role is ever granted it, and hasPermission() passes it only via the
// unconditional ADMIN/SYSTEM_ADMIN bypass. The effect was that an OWNER could set the
// account its settlement money goes to (POST /bank, /momo above) but was 403'd from
// cashing out of it or seeing the history. MANAGER and CASHIER hold neither key, so
// nothing widens for them.

// POST /api/settlements/cashout
router.post(
  '/cashout',
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    try {
      const { amount } = cashOutSchema.parse(req.body);
      const result = await settlementsService.requestCashOut({
        restaurantId: tenantId(req),
        amount,
      });
      res.json({ success: true, data: result.payout });
    } catch (e) {
      return sendError(res, e);
    }
  })
);

// GET /api/settlements/payouts
router.get(
  '/payouts',
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    try {
      const limit = Math.min(Number(req.query.limit) || 20, 100);
      const { items, nextCursor } = await settlementsService.listPayouts(
        tenantId(req),
        limit
      );
      res.json({ success: true, data: { items, nextCursor } });
    } catch (e) {
      return sendError(res, e);
    }
  })
);

export default router;
