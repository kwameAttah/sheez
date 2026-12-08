import { Router } from 'express';
import { z } from 'zod';
import { AppError, asyncHandler } from '../middleware/errorHandler.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { requireRole } from '../middleware/roleGuard.js';
import { requireStaffGrant } from '../middleware/staffGrants.js';
import { smsConfigService } from '../services/sms-config.service.js';
import { settingsService } from '../services/settings.service.js';
import { storefrontPaymentsSchema } from './settings.routes.js';
import { UserRole } from '../constants/enums.js';

/**
 * Online-payment configuration, split by WHO OWNS THE MONEY.
 *
 * SHOP OWNER (`settings.edit`):
 *   - turn online payments / pay-on-delivery on and off. How their customers may
 *     pay is theirs to decide.
 *
 * PLATFORM STAFF ONLY (SYSTEM_ADMIN):
 *   - `onlineProcessingFeePercent` — a surcharge added to the CUSTOMER's bill at
 *     checkout. It is platform revenue, not the shop's money to set. Enforced
 *     per-field inside `PUT /`, because it shares a route with the owner's toggles.
 *   - `PUT /keys` — which account the money is collected into (the shop's OWN
 *     Paystack keys, or Sheez's CENTRAL gateway, which is what enables the
 *     automatic-payout sweep). It decides whose bank account the takings land in,
 *     and getting it wrong takes checkout down.
 */

const router = Router();

// GET /api/payment-settings — combined online-payment status for the admin UI
router.get(
  '/',
  requirePermission('settings.view'),
  asyncHandler(async (_req, res) => {
    const [cfg, settings, storefrontPayments] = await Promise.all([
      smsConfigService.get(),
      settingsService.get(),
      settingsService.getStorefrontPayments(),
    ]);
    res.json({
      success: true,
      data: {
        onlinePayEnabled: (settings as any).onlinePayEnabled ?? false,
        onlineProcessingFeePercent: (settings as any).onlineProcessingFeePercent ?? 0,
        // Pay on delivery / collection (cash). Legacy docs default to enabled.
        payOnDeliveryEnabled: (settings as any).payOnDeliveryEnabled !== false,
        // The per-type matrix the settings page edits, with the masters already folded
        // in and legacy defaults filled — never the raw doc field.
        storefrontPayments,
        paystackMode: (cfg as any).paystackMode ?? 'CENTRAL',
        onlinePaymentsOwnKeys: cfg.onlinePaymentsOwnKeys,
        hasOwnPaystackKeys: (cfg as any).hasOwnPaystackKeys ?? false,
        onlinePaymentsReady: cfg.onlinePaymentsReady,
        paystackGatewayEnabled: cfg.paystackGatewayEnabled,
      },
    });
  }),
);

// PUT /api/payment-settings — online-pay / pay-on-delivery switches + processing fee
//
// `onlineProcessingFeePercent` is PLATFORM REVENUE: a surcharge added to the
// customer's bill at checkout, on top of the cart. It is not the shop's money to
// set, so only platform staff may change it. The payment-method toggles are the
// owner's — they decide how their customers may pay.
//
// Enforced PER FIELD, not per route. A single mixed schema behind one guard is how a
// shop owner ends up able to set the platform's fee to 0 — the same reason the payout
// config is split by ownership rather than by screen.
router.put(
  '/',
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const isPlatformStaff = req.user?.role === UserRole.SYSTEM_ADMIN;
    if (!isPlatformStaff && req.body?.onlineProcessingFeePercent !== undefined) {
      // Reject rather than silently drop: quietly ignoring it would let the caller
      // believe the fee had been changed.
      throw new AppError(
        403,
        'Only platform staff can change the online processing fee.',
      );
    }

    const input = z
      .object({
        onlinePayEnabled: z.boolean().optional(),
        onlineProcessingFeePercent: z.number().min(0).max(100).optional(),
        payOnDeliveryEnabled: z.boolean().optional(),
        storefrontPayments: storefrontPaymentsSchema.optional(),
      })
      .parse(req.body);
    // settingsService.update() derives the master switches from `storefrontPayments`
    // and enforces that every fulfilment type keeps a payment method that can actually
    // take money.
    const settings = await settingsService.update(input);
    res.json({ success: true, data: settings });
  }),
);

// PUT /api/payment-settings/keys — choose OWN vs CENTRAL (+ own keys for OWN)
//
// PLATFORM STAFF ONLY. Which account a store's money is collected into is a
// platform decision, not a shop-owner one: choosing CENTRAL routes the store's
// takings into Sheez's Paystack account, and choosing wrong takes checkout
// down. Shop owners no longer see this control (it moved to the System Console),
// so the route is role-gated to match — `requirePermission` alone is not enough,
// because hasPermission() passes unconditionally for a legacy tenant-side ADMIN.
router.put(
  '/keys',
  requireRole(UserRole.SYSTEM_ADMIN),
  requireStaffGrant('providers'),
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const input = z
      .object({
        mode: z.enum(['OWN', 'CENTRAL']),
        paystackPublicKey: z.string().optional(),
        paystackSecretKey: z.string().optional(),
      })
      .parse(req.body);
    const cfg = await smsConfigService.updateTenantPaystack(input, req.user!.id, req.ip);
    res.json({
      success: true,
      data: {
        paystackMode: (cfg as any).paystackMode ?? 'CENTRAL',
        onlinePaymentsOwnKeys: cfg.onlinePaymentsOwnKeys,
        hasOwnPaystackKeys: (cfg as any).hasOwnPaystackKeys ?? false,
        onlinePaymentsReady: cfg.onlinePaymentsReady,
      },
    });
  }),
);

export default router;
