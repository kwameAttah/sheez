import { Router } from 'express';
import { z } from 'zod';
import { impersonationService } from '../../services/super-admin/impersonation.service.js';
import { asyncHandler } from '../../middleware/errorHandler.js';

const router = Router();

const startSchema = z.object({
  tenantId: z.string().min(1),
  tenantUserId: z.string().min(1),
  reason: z.string().min(1, 'Impersonation reason is required'),
});

const endSchema = z.object({
  sessionId: z.string().min(1),
});

// POST /super-admin/impersonation/start
router.post(
  '/start',
  asyncHandler(async (req, res) => {
    const { tenantId, tenantUserId, reason } = startSchema.parse(req.body);
    const ipAddress = (req.headers['x-forwarded-for'] as string)?.split(',')[0]?.trim() || req.ip;
    const result = await impersonationService.start(
      req.superAdmin!.id,
      tenantId,
      tenantUserId,
      reason,
      ipAddress,
    );
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/impersonation/end
router.post(
  '/end',
  asyncHandler(async (req, res) => {
    const { sessionId } = endSchema.parse(req.body);
    const result = await impersonationService.end(sessionId, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// GET /super-admin/impersonation/active
router.get(
  '/active',
  asyncHandler(async (_req, res) => {
    const result = await impersonationService.getActive();
    res.json({ success: true, data: result });
  })
);

export default router;
