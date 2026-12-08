import { Router } from 'express';
import { z } from 'zod';
import { smsSegmentService } from '../services/sms-segment.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

// ADMIN + MANAGER
router.use(authenticate, requirePermission('messaging.manage'));

// GET /api/sms/segments
router.get(
  '/',
  asyncHandler(async (_req, res) => {
    const segments = await smsSegmentService.list();
    res.json({ success: true, data: segments });
  })
);

// GET /api/sms/segments/:id
router.get(
  '/:id',
  asyncHandler(async (req, res) => {
    const segment = await smsSegmentService.getById(req.params.id);
    res.json({ success: true, data: segment });
  })
);

// POST /api/sms/segments
const createSchema = z.object({
  name: z.string().min(1).max(100),
  type: z.enum(['TIER_BASED', 'RULE_BASED', 'MANUAL', 'ALL']),
  description: z.string().optional(),
  tierId: z.string().optional(),
  rules: z.object({
    minOrders: z.number().int().min(0).optional(),
    minSpent: z.number().min(0).optional(),
    lastOrderWithinDays: z.number().int().min(1).optional(),
  }).optional(),
});

router.post(
  '/',
  asyncHandler(async (req, res) => {
    const input = createSchema.parse(req.body);
    const segment = await smsSegmentService.create(input);
    res.status(201).json({ success: true, data: segment });
  })
);

// PUT /api/sms/segments/:id
const updateSchema = z.object({
  name: z.string().min(1).max(100).optional(),
  description: z.string().optional(),
  tierId: z.string().optional(),
  rules: z.object({
    minOrders: z.number().int().min(0).optional(),
    minSpent: z.number().min(0).optional(),
    lastOrderWithinDays: z.number().int().min(1).optional(),
  }).optional(),
});

router.put(
  '/:id',
  asyncHandler(async (req, res) => {
    const input = updateSchema.parse(req.body);
    const segment = await smsSegmentService.update(req.params.id, input);
    res.json({ success: true, data: segment });
  })
);

// DELETE /api/sms/segments/:id
router.delete(
  '/:id',
  asyncHandler(async (req, res) => {
    const result = await smsSegmentService.delete(req.params.id);
    res.json({ success: true, ...result });
  })
);

// GET /api/sms/segments/:id/preview
router.get(
  '/:id/preview',
  asyncHandler(async (req, res) => {
    const result = await smsSegmentService.previewMembers(req.params.id);
    res.json({ success: true, data: result });
  })
);

// POST /api/sms/segments/:id/members
const addMembersSchema = z.object({
  customerIds: z.array(z.string()).min(1),
});

router.post(
  '/:id/members',
  asyncHandler(async (req, res) => {
    const { customerIds } = addMembersSchema.parse(req.body);
    const result = await smsSegmentService.addMembers(req.params.id, customerIds);
    res.json({ success: true, data: result });
  })
);

// DELETE /api/sms/segments/:id/members/:customerId
router.delete(
  '/:id/members/:customerId',
  asyncHandler(async (req, res) => {
    const result = await smsSegmentService.removeMember(req.params.id, req.params.customerId);
    res.json({ success: true, data: result });
  })
);

export default router;
