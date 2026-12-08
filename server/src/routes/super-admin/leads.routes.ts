import { Router } from 'express';
import { z } from 'zod';
import { leadService } from '../../services/super-admin/lead.service.js';
import { asyncHandler } from '../../middleware/errorHandler.js';

const router = Router();

// GET /super-admin/leads
router.get(
  '/',
  asyncHandler(async (req, res) => {
    const data = await leadService.list({
      search: req.query.search as string | undefined,
      status: req.query.status as string | undefined,
      page: req.query.page ? Number(req.query.page) : undefined,
      limit: req.query.limit ? Number(req.query.limit) : undefined,
    });
    res.json({ success: true, data });
  })
);

// PATCH /super-admin/leads/:id
const updateLeadSchema = z.object({
  status: z.enum(['NEW', 'CONTACTED', 'CONVERTED', 'DISMISSED']).optional(),
  notes: z.string().max(2000).optional(),
});

router.patch(
  '/:id',
  asyncHandler(async (req, res) => {
    const input = updateLeadSchema.parse(req.body);
    const data = await leadService.update(req.params.id, input);
    res.json({ success: true, data });
  })
);

export default router;
