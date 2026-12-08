import { Router } from 'express';
import { z } from 'zod';
import { smsTemplateService } from '../services/sms-template.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

// ADMIN + MANAGER
router.use(authenticate, requirePermission('messaging.manage'));

// GET /api/sms/templates
router.get(
  '/',
  asyncHandler(async (_req, res) => {
    const templates = await smsTemplateService.list();
    res.json({ success: true, data: templates });
  })
);

// GET /api/sms/templates/:id
router.get(
  '/:id',
  asyncHandler(async (req, res) => {
    const template = await smsTemplateService.getById(req.params.id);
    res.json({ success: true, data: template });
  })
);

// POST /api/sms/templates
const createSchema = z.object({
  name: z.string().min(1).max(100),
  content: z.string().min(1).max(918), // 6 SMS segments max
  category: z.string().optional(),
});

router.post(
  '/',
  asyncHandler(async (req, res) => {
    const input = createSchema.parse(req.body);
    const template = await smsTemplateService.create(input, req.user!.id, req.ip);
    res.status(201).json({ success: true, data: template });
  })
);

// PUT /api/sms/templates/:id
const updateSchema = z.object({
  name: z.string().min(1).max(100).optional(),
  content: z.string().min(1).max(918).optional(),
  category: z.string().optional(),
  isActive: z.boolean().optional(),
});

router.put(
  '/:id',
  asyncHandler(async (req, res) => {
    const input = updateSchema.parse(req.body);
    const template = await smsTemplateService.update(req.params.id, input, req.user!.id, req.ip);
    res.json({ success: true, data: template });
  })
);

// DELETE /api/sms/templates/:id
router.delete(
  '/:id',
  asyncHandler(async (req, res) => {
    const result = await smsTemplateService.delete(req.params.id, req.user!.id, req.ip);
    res.json({ success: true, ...result });
  })
);

export default router;
