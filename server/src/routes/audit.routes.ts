import { Router } from 'express';
import { z } from 'zod';
import { auditService } from '../services/audit.service.js';
import { authenticate } from '../middleware/auth.js';
import { requireAdmin } from '../middleware/roleGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

const listSchema = z.object({
  page: z.coerce.number().int().min(1).optional(),
  limit: z.coerce.number().int().min(1).max(200).optional(),
  userId: z.string().optional(),
  action: z.string().optional(),
  category: z.string().optional(),
  startDate: z.coerce.date().optional(),
  endDate: z.coerce.date().optional(),
});

const eventSchema = z.object({
  action: z.string().min(1),
  category: z.string().min(1),
  entityType: z.string().optional(),
  entityId: z.string().optional(),
  details: z.record(z.unknown()).optional(),
});

// GET /api/audit — admin-only activity log with filters + pagination.
router.get(
  '/',
  authenticate,
  requireAdmin,
  asyncHandler(async (req, res) => {
    const params = listSchema.parse(req.query);
    const data = await auditService.list(params);
    res.json({ success: true, data });
  })
);

// POST /api/audit/events — any authenticated user emits a client event
// (e.g. a page/screen view). The server stamps the acting user + IP.
router.post(
  '/events',
  authenticate,
  asyncHandler(async (req, res) => {
    const input = eventSchema.parse(req.body);
    const forwarded = req.headers['x-forwarded-for'];
    const ip =
      (typeof forwarded === 'string' ? forwarded.split(',')[0].trim() : undefined) ||
      req.ip ||
      null;
    await auditService.log({
      userId: req.user!.id,
      userName: req.user!.name,
      action: input.action,
      category: input.category,
      entityType: input.entityType ?? null,
      entityId: input.entityId ?? null,
      details: input.details ?? null,
      ipAddress: ip,
    });
    res.json({ success: true });
  })
);

export default router;
