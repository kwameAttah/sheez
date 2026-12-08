import { Router } from 'express';
import { z } from 'zod';
import { smsWalletService, WALLET_KEYS, type WalletKey } from '../services/sms-wallet.service.js';
import { smsConfigService } from '../services/sms-config.service.js';
import { emailConfigService } from '../services/email-config.service.js';
import { platformConfigService } from '../services/super-admin/platform-config.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler, AppError } from '../middleware/errorHandler.js';

const router = Router();

// All wallet routes require ADMIN
router.use(authenticate, requirePermission('messaging.manage'));

const walletKeySchema = z.enum(['wallet', 'email', 'ai']);

/** Non-default wallets only exist in `separate` mode — 400 otherwise. */
async function resolveRequestedWalletKey(raw: unknown): Promise<WalletKey> {
  const key = walletKeySchema.parse(raw ?? 'wallet');
  if (key !== 'wallet') {
    const mode = await smsConfigService.getWalletMode();
    if (mode !== 'separate') {
      throw new AppError(400, 'Per-service wallets are not enabled (wallet mode is unified)');
    }
  }
  return key;
}

// GET /api/sms/wallet
router.get(
  '/',
  asyncHandler(async (_req, res) => {
    const balance = await smsWalletService.getBalance();
    res.json({ success: true, data: balance });
  })
);

// GET /api/sms/wallet/overview — the Wallet page payload: mode, balances (one
// per wallet in separate mode), and the effective per-unit prices per channel.
router.get(
  '/overview',
  asyncHandler(async (_req, res) => {
    const [mode, smsCost, channelCost, aiCfg, emailCfg] = await Promise.all([
      smsConfigService.getWalletMode(),
      smsConfigService.getCostConfig(),
      smsConfigService.getChannelCostConfig(),
      platformConfigService.getAiProviderConfig(),
      emailConfigService.get(),
    ]);
    const keys: WalletKey[] = mode === 'separate' ? WALLET_KEYS : ['wallet'];
    const labels: Record<WalletKey, string> = {
      wallet: mode === 'separate' ? 'Messaging (SMS + WhatsApp)' : 'Wallet',
      email: 'Email',
      ai: 'AI',
    };
    const wallets = await Promise.all(
      keys.map(async (key) => {
        const b = await smsWalletService.getBalance(key);
        return { key, label: labels[key], ...b };
      })
    );
    res.json({
      success: true,
      data: {
        walletMode: mode,
        wallets,
        prices: {
          sms: smsCost.effectiveResellPrice ?? 0,
          whatsapp: channelCost.whatsapp.effectiveResellPrice ?? 0,
          email: Number(emailCfg.emailCost) || 0,
          ai: channelCost.aiCostOverride ?? aiCfg.sellPrice ?? 0,
        },
      },
    });
  })
);

// GET /api/sms/wallet/transactions
router.get(
  '/transactions',
  asyncHandler(async (req, res) => {
    const { page, limit, type, startDate, endDate, walletKey } = req.query;
    const result = await smsWalletService.getTransactions({
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
      type: type as string,
      startDate: startDate as string,
      endDate: endDate as string,
      walletKey: walletKey ? walletKeySchema.parse(walletKey) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// POST /api/sms/wallet/top-up
const topUpSchema = z.object({
  amount: z.number().positive(),
  email: z.string().email(),
  callbackUrl: z.string().url(),
  // Which wallet to credit — only meaningful (and only allowed) in separate mode.
  walletKey: walletKeySchema.optional(),
});

router.post(
  '/top-up',
  asyncHandler(async (req, res) => {
    const input = topUpSchema.parse(req.body);
    const walletKey = await resolveRequestedWalletKey(input.walletKey);
    const result = await smsWalletService.initTopUp({
      ...input,
      walletKey,
      userId: req.user!.id,
    });
    res.json({ success: true, data: result });
  })
);

// GET /api/sms/wallet/verify/:reference
router.get(
  '/verify/:reference',
  asyncHandler(async (req, res) => {
    const result = await smsWalletService.verifyTopUp(
      req.params.reference,
      req.user!.id,
      req.ip,
    );
    res.json({ success: true, data: result });
  })
);

export default router;
