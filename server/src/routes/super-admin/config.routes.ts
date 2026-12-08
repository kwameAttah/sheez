import { Router } from 'express';
import { z } from 'zod';
import { platformConfigService } from '../../services/super-admin/platform-config.service.js';
import { requireSuperAdminRole } from '../../middleware/superAuth.js';
import { asyncHandler } from '../../middleware/errorHandler.js';

const router = Router();

const updateConfigSchema = z.object({
  platformName: z.string().min(1).max(200).optional(),
  defaultCurrency: z.string().min(2).max(10).optional(),
  supportEmail: z.string().email().optional().nullable(),
  smsGatewayKeys: z.any().optional(),
  globalFeatures: z.any().optional(),
  metadata: z.any().optional(),
});

const updateSmsConfigSchema = z.object({
  provider: z.enum(['HUBTEL', 'BMS', 'TWILIO', 'ARKESEL']).optional(),
  isEnabled: z.boolean().optional(),
  hubtelClientId: z.string().optional(),
  hubtelClientSecret: z.string().optional(),
  hubtelSenderId: z.string().max(11).optional(),
  bmsApiKey: z.string().optional(),
  bmsSenderId: z.string().max(11).optional(),
});

const updateSmsPricingSchema = z.object({
  gatewayBaseCost: z.number().min(0),
  resellPrice: z.number().min(0),
  minTopUpAmount: z.number().min(1).optional(),
});

const testSmsSchema = z.object({
  phone: z.string().min(1),
});

// GET /super-admin/config
router.get(
  '/',
  asyncHandler(async (_req, res) => {
    const result = await platformConfigService.get();
    res.json({ success: true, data: result });
  })
);

// PATCH /super-admin/config
router.patch(
  '/',
  requireSuperAdminRole('OWNER'),
  asyncHandler(async (req, res) => {
    const input = updateConfigSchema.parse(req.body);
    const result = await platformConfigService.update(input, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// ==================== SMS Gateway Config ====================

// GET /super-admin/config/sms
router.get(
  '/sms',
  asyncHandler(async (_req, res) => {
    const result = await platformConfigService.getSmsConfig();
    res.json({ success: true, data: result });
  })
);

// PATCH /super-admin/config/sms
router.patch(
  '/sms',
  requireSuperAdminRole('OWNER'),
  asyncHandler(async (req, res) => {
    const input = updateSmsConfigSchema.parse(req.body);
    const result = await platformConfigService.updateSmsConfig(input, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// PATCH /super-admin/config/sms/pricing
router.patch(
  '/sms/pricing',
  requireSuperAdminRole('OWNER'),
  asyncHandler(async (req, res) => {
    const input = updateSmsPricingSchema.parse(req.body);
    const result = await platformConfigService.updateSmsPricing(input, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/config/sms/test
router.post(
  '/sms/test',
  requireSuperAdminRole('OWNER'),
  asyncHandler(async (req, res) => {
    const input = testSmsSchema.parse(req.body);
    const result = await platformConfigService.testSms(input.phone, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// ==================== Paystack Gateway Config ====================

const updatePaystackConfigSchema = z.object({
  isEnabled: z.boolean().optional(),
  publicKey: z.string().optional(),
  secretKey: z.string().optional(),
  webhookSecret: z.string().optional(),
});

// GET /super-admin/config/paystack
router.get(
  '/paystack',
  asyncHandler(async (_req, res) => {
    const result = await platformConfigService.getPaystackConfig();
    res.json({ success: true, data: result });
  })
);

// PATCH /super-admin/config/paystack
router.patch(
  '/paystack',
  requireSuperAdminRole('OWNER'),
  asyncHandler(async (req, res) => {
    const input = updatePaystackConfigSchema.parse(req.body);
    const result = await platformConfigService.updatePaystackConfig(input, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/config/paystack/test
router.post(
  '/paystack/test',
  requireSuperAdminRole('OWNER'),
  asyncHandler(async (req, res) => {
    const result = await platformConfigService.testPaystack(req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// ==================== AI Provider Config ====================

const updateAiProviderConfigSchema = z.object({
  provider: z.enum(['OPENAI', 'ANTHROPIC', 'GEMINI']).optional(),
  isEnabled: z.boolean().optional(),
  apiKey: z.string().optional(),
  model: z.string().max(100).optional(),
});

// GET /super-admin/config/ai-provider
router.get(
  '/ai-provider',
  asyncHandler(async (_req, res) => {
    const result = await platformConfigService.getAiProviderConfig();
    res.json({ success: true, data: result });
  })
);

// PATCH /super-admin/config/ai-provider
router.patch(
  '/ai-provider',
  requireSuperAdminRole('OWNER'),
  asyncHandler(async (req, res) => {
    const input = updateAiProviderConfigSchema.parse(req.body);
    const result = await platformConfigService.updateAiProviderConfig(input, req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

// POST /super-admin/config/ai-provider/test
router.post(
  '/ai-provider/test',
  requireSuperAdminRole('OWNER'),
  asyncHandler(async (req, res) => {
    const result = await platformConfigService.testAiProvider(req.superAdmin!.id);
    res.json({ success: true, data: result });
  })
);

export default router;
