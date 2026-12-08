import { Router } from 'express';
import { z } from 'zod';
import { asyncHandler } from '../middleware/errorHandler.js';
import { leadService } from '../services/super-admin/lead.service.js';

const router = Router();

const signupSchema = z.object({
  name: z.string().min(1).max(200),
  company: z.string().min(1).max(200),
  phone: z.string().min(1).max(50),
  businessType: z.string().min(1).max(100),
});

/**
 * POST /api/signup — public, no auth. The landing page's short "Get started"
 * popup. Creates the lead AND its application link, and returns the token so
 * the popup can hand the prospect straight on to `/apply/{token}`, where they
 * complete the full store application and can later watch its status.
 */
router.post(
  '/',
  asyncHandler(async (req, res) => {
    const input = signupSchema.parse(req.body);
    const lead = await leadService.create({ ...input, source: 'LANDING' });
    res.status(201).json({ success: true, data: { id: lead.id, token: lead.token } });
  }),
);

export default router;
