import { Router } from 'express';
import { z } from 'zod';
import { smsCampaignService } from '../services/sms-campaign.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

// ADMIN + MANAGER
router.use(authenticate, requirePermission('messaging.manage'));

// Rate limiting: track last send per user
const lastSendTime = new Map<string, number>();

// GET /api/sms/campaigns
router.get(
  '/',
  asyncHandler(async (req, res) => {
    const { page, limit, status, startDate, endDate } = req.query;
    const result = await smsCampaignService.list({
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
      status: status as any,
      startDate: startDate as string,
      endDate: endDate as string,
    });
    res.json({ success: true, ...result });
  })
);

// POST /api/sms/campaigns
const createSchema = z.object({
  name: z.string().min(1).max(200),
  message: z.string().min(1),
  segmentIds: z.array(z.string()).min(1),
  scheduledAt: z.string().optional(),
  couponId: z.string().optional(),
  // Delivery channel (defaults to SMS server-side when omitted).
  channel: z.enum(['SMS', 'WHATSAPP']).optional(),
});

router.post(
  '/',
  asyncHandler(async (req, res) => {
    const input = createSchema.parse(req.body);
    const campaign = await smsCampaignService.create(input, req.user!.id, req.ip);
    res.status(201).json({ success: true, data: campaign });
  })
);

// POST /api/sms/campaigns/preview-cost — price an UNSAVED draft.
// Lets the composer show live recipients/parts/cost against the wallet balance
// while the message is being typed, instead of only after a draft is saved.
const previewCostSchema = z.object({
  message: z.string().default(''),
  segmentIds: z.array(z.string()).default([]),
  couponId: z.string().optional(),
  channel: z.enum(['SMS', 'WHATSAPP']).optional(),
});

router.post(
  '/preview-cost',
  asyncHandler(async (req, res) => {
    const input = previewCostSchema.parse(req.body ?? {});
    const preview = await smsCampaignService.previewDraft({
      message: input.message,
      segmentIds: input.segmentIds,
      couponId: input.couponId,
      channel: input.channel,
    });
    res.json({ success: true, data: preview });
  })
);

// POST /api/sms/campaigns/process-scheduled (cron endpoint)
router.post(
  '/process-scheduled',
  asyncHandler(async (req, res) => {
    const cronSecret = process.env.CRON_SECRET;
    if (cronSecret && req.headers['x-cron-secret'] !== cronSecret) {
      return res.status(401).json({ success: false, message: 'Unauthorized' });
    }
    const result = await smsCampaignService.processScheduled();
    res.json({ success: true, data: result });
  })
);

// POST /api/sms/campaigns/reconcile-stuck (cron endpoint)
// Backstop for campaigns whose async batch died: finalize + refund the unsent
// remainder. Idempotent. Triggered per-tenant on a schedule, like above.
router.post(
  '/reconcile-stuck',
  asyncHandler(async (req, res) => {
    const cronSecret = process.env.CRON_SECRET;
    if (cronSecret && req.headers['x-cron-secret'] !== cronSecret) {
      return res.status(401).json({ success: false, message: 'Unauthorized' });
    }
    const maxAge = req.body?.maxAgeMinutes ? Number(req.body.maxAgeMinutes) : undefined;
    const result = await smsCampaignService.reconcileStuck(maxAge);
    res.json({ success: true, data: result });
  })
);

// GET /api/sms/campaigns/:id
router.get(
  '/:id',
  asyncHandler(async (req, res) => {
    const campaign = await smsCampaignService.getById(req.params.id);
    res.json({ success: true, data: campaign });
  })
);

// PUT /api/sms/campaigns/:id
const updateSchema = z.object({
  name: z.string().min(1).max(200).optional(),
  message: z.string().min(1).optional(),
  segmentIds: z.array(z.string()).min(1).optional(),
  scheduledAt: z.string().nullable().optional(),
  couponId: z.string().nullable().optional(),
  channel: z.enum(['SMS', 'WHATSAPP']).optional(),
});

router.put(
  '/:id',
  asyncHandler(async (req, res) => {
    const input = updateSchema.parse(req.body);
    const campaign = await smsCampaignService.update(req.params.id, input);
    res.json({ success: true, data: campaign });
  })
);

// DELETE /api/sms/campaigns/:id — remove a campaign that never went out
// (draft/scheduled/cancelled). The service blocks sending/completed/failed ones.
router.delete(
  '/:id',
  asyncHandler(async (req, res) => {
    const result = await smsCampaignService.delete(req.params.id, req.user!.id, req.ip);
    res.json({ success: true, ...result });
  })
);

// POST /api/sms/campaigns/:id/cost-preview
router.post(
  '/:id/cost-preview',
  asyncHandler(async (req, res) => {
    const preview = await smsCampaignService.costPreview(req.params.id);
    res.json({ success: true, data: preview });
  })
);

// POST /api/sms/campaigns/:id/send
router.post(
  '/:id/send',
  asyncHandler(async (req, res) => {
    // Rate limit: max 1 send per minute per user
    const userId = req.user!.id;
    const now = Date.now();
    const lastSend = lastSendTime.get(userId) || 0;

    if (now - lastSend < 60000) {
      return res.status(429).json({
        success: false,
        message: 'Please wait at least 1 minute between campaign sends',
      });
    }

    lastSendTime.set(userId, now);

    const result = await smsCampaignService.send(req.params.id, userId, req.ip);
    res.json({ success: true, data: result });
  })
);

// POST /api/sms/campaigns/:id/schedule
const scheduleSchema = z.object({
  scheduledAt: z.string().min(1),
});

router.post(
  '/:id/schedule',
  asyncHandler(async (req, res) => {
    const { scheduledAt } = scheduleSchema.parse(req.body);
    const result = await smsCampaignService.schedule(req.params.id, scheduledAt, req.user!.id, req.ip);
    res.json({ success: true, data: result });
  })
);

// POST /api/sms/campaigns/:id/check-delivery
router.post(
  '/:id/check-delivery',
  asyncHandler(async (req, res) => {
    const result = await smsCampaignService.checkDeliveryStatus(req.params.id);
    res.json({ success: true, data: result });
  })
);

// POST /api/sms/campaigns/:id/cancel
router.post(
  '/:id/cancel',
  asyncHandler(async (req, res) => {
    const result = await smsCampaignService.cancel(req.params.id, req.user!.id, req.ip);
    res.json({ success: true, ...result });
  })
);

// POST /api/sms/campaigns/:id/duplicate — copy any campaign into a fresh draft
router.post(
  '/:id/duplicate',
  asyncHandler(async (req, res) => {
    const campaign = await smsCampaignService.duplicate(req.params.id, req.user!.id, req.ip);
    res.status(201).json({ success: true, data: campaign });
  })
);

// GET /api/sms/campaigns/:id/clicks — link-click report (totals, country, device)
router.get(
  '/:id/clicks',
  asyncHandler(async (req, res) => {
    const result = await smsCampaignService.getClickReport(req.params.id);
    res.json({ success: true, data: result });
  })
);

// GET /api/sms/campaigns/:id/messages
router.get(
  '/:id/messages',
  asyncHandler(async (req, res) => {
    const { page, limit, status } = req.query;
    const result = await smsCampaignService.getMessages(req.params.id, {
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
      status: status as string,
    });
    res.json({ success: true, ...result });
  })
);

export default router;
