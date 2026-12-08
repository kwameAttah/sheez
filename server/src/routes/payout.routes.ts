import { Router } from 'express';
import { z } from 'zod';
import { AppError, asyncHandler } from '../middleware/errorHandler.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { requireRole } from '../middleware/roleGuard.js';
import { requireStaffGrant } from '../middleware/staffGrants.js';
import { UserRole } from '../constants/enums.js';
import { payoutConfigService, MOMO_NETWORKS } from '../services/payout-config.service.js';
import { payoutService, TRANSFER_FEE_CENTS } from '../services/payout.service.js';
import { smsConfigService } from '../services/sms-config.service.js';

/**
 * Tenant admin API for automatic payouts: register the owner's mobile-money
 * destination, set the schedule/fee, view the pending balance + payout history.
 * Auto-payout only works for orders collected on the central gateway, so the
 * enable path guards on `managedCentrally`.
 *
 * The internal sweep endpoint (`internalPayoutRouter`) is mounted separately,
 * OUTSIDE the tenant-scoped chain — it iterates all tenants and is called by the
 * scheduled Cloud Function with a shared secret.
 */

const router = Router();

const scheduleSchema = z.object({
  cadence: z.enum(['DAILY', 'EVERY_N_HOURS']),
  everyHours: z.number().int().min(1).max(168),
  hourOfDay: z.number().int().min(0).max(23),
});

const momoSchema = z.object({
  network: z.enum(MOMO_NETWORKS as unknown as [string, ...string[]]),
  phone: z.string().min(9).max(15),
  accountName: z.string().min(1).max(120),
});

// Split by WHO OWNS THE FIELD, not by which screen it sits on.
//
// The shop owner owns exactly ONE field: the momo destination its money is
// transferred to. That is the shop's own bank detail and platform staff should not
// be typing it for them — so POST /momo (below) stays open to the owner, and it is
// the whole of the owner's write surface.
//
// The platform owns everything else, and sets it from the System console: whether
// payouts run at all, the schedule and minimum (how often and in what size the
// shop's money moves, each transfer costing a Paystack fee), and
// platformFeePercent (the platform's cut of the shop's takings).
//
// PUT /config must therefore stay behind a ROLE gate. Every field it accepts is
// platform-owned, and `settings.edit` alone would not do: owners hold it, and one
// mixed schema behind a permission owners hold is what would let a shop set
// platformFeePercent to 0 and keep 100% of its takings.
const adminUpdateSchema = z.object({
  enabled: z.boolean().optional(),
  schedule: scheduleSchema.optional(),
  platformFeePercent: z.number().min(0).max(100).optional(),
  minPayoutCents: z.number().int().min(0).optional(),
});

/** Whether this tenant's online orders land in the central account (sweepable). */
async function collectsCentrally(): Promise<boolean> {
  const keys = await smsConfigService.getOrderPaystackKeys();
  return keys.managedCentrally && keys.ready;
}

// The reads key off `settings.edit` — the SAME permission as the owner's write below,
// so whoever may set the shop's payout account may also see it. They used to key off
// `finance.view`, which is not a defined permission at all (it is absent from
// permissionDefs, so no role is ever granted it). hasPermission() only returns true
// unconditionally for ADMIN/SYSTEM_ADMIN, so an OWNER was 403'd on every read here and
// their payout page could not load — the shop could never reach its own payout account.
// This widens nothing: MANAGER and CASHIER hold neither key and stay out.

/**
 * Can the central gateway actually fund this tenant's next payout?
 *
 * PLATFORM STAFF ONLY — the central Paystack balance is the platform's own money
 * across every tenant, and `settings.edit` (this route's guard) is held by shop
 * owners too. Never returns for an owner.
 *
 * Never throws: a Paystack outage must not take down the Payouts tab, so an
 * unreadable balance comes back as `readable: false` rather than a 500. The
 * Paystack call is issued CONCURRENTLY with the Firestore reads below — awaiting it
 * after them would add its 15s timeout to every load of the tab.
 */
function buildGatewayStatus(
  resolved: Awaited<ReturnType<typeof payoutService.getGatewayFunds>> | null,
  config: Awaited<ReturnType<typeof payoutConfigService.get>>,
  balance: Awaited<ReturnType<typeof payoutConfigService.getBalance>>,
) {
  if (!resolved || !resolved.ok) {
    return { availableCents: 0, currency: 'GHS', requiredCents: 0, funded: false, blocked: false, readable: false };
  }
  const requiredCents = balance.pendingCents + TRANSFER_FEE_CENTS;
  const wouldSweep =
    config.enabled && !!config.momo?.recipientCode && balance.pendingCents >= config.minPayoutCents;
  return {
    availableCents: resolved.funds.availableCents,
    currency: resolved.funds.currency,
    requiredCents,
    funded: resolved.funds.availableCents >= requiredCents,
    // Owed money, due to go out, and the gateway cannot cover it.
    blocked: wouldSweep && resolved.funds.availableCents < requiredCents,
    readable: true,
  };
}

// GET /api/payout/status — config + balance + whether the tenant can use payouts
router.get(
  '/status',
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const isPlatformStaff = req.user!.role === UserRole.SYSTEM_ADMIN;
    const [config, balance, central, funds] = await Promise.all([
      payoutConfigService.get(),
      payoutConfigService.getBalance(),
      collectsCentrally(),
      // Only platform staff see the central balance, so only they pay for the call.
      isPlatformStaff ? payoutService.getGatewayFunds().catch(() => null) : Promise.resolve(null),
    ]);
    const gateway = isPlatformStaff ? buildGatewayStatus(funds, config, balance) : null;
    res.json({ success: true, data: { config, balance, collectsCentrally: central, gateway } });
  }),
);

// GET /api/payout/config
router.get(
  '/config',
  requirePermission('settings.edit'),
  asyncHandler(async (_req, res) => {
    res.json({ success: true, data: await payoutConfigService.get() });
  }),
);

// PUT /api/payout/config — platform staff only. Every field here is platform-owned
// (enabled, schedule, platformFeePercent, minPayoutCents), so this is a plain role
// gate rather than the per-field split it used to need. A shop owner's only write
// is POST /momo below.
router.put(
  '/config',
  requireRole(UserRole.SYSTEM_ADMIN),
  requireStaffGrant('payouts'),
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    // zod's inferred output widens required fields to optional in this toolchain —
    // the same artefact behind tsc's other complaints repo-wide (see
    // createBranchSchema). scheduleSchema really does validate cadence/everyHours/
    // hourOfDay as required at runtime, so the parsed value is sound; only its static
    // type is not. Narrow it to what the service takes rather than widen the service.
    const input = adminUpdateSchema.parse(req.body) as Parameters<
      typeof payoutConfigService.update
    >[0];

    if (input.enabled === true && !(await collectsCentrally())) {
      throw new AppError(
        409,
        'Automatic payouts need your online orders to be collected through the central ' +
          'gateway. This tenant is using its own Paystack keys, so there is nothing to pay out.',
      );
    }
    const config = await payoutConfigService.update(input);
    res.json({ success: true, data: config });
  }),
);

// POST /api/payout/momo — register/replace the owner's momo payout destination
// The momo destination is the SHOP'S OWN bank detail — the owner sets it. Platform
// staff should not be typing a shop's payout number for them.
router.post(
  '/momo',
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const body = momoSchema.parse(req.body);
    const config = await payoutConfigService.registerMomo(body);
    res.json({ success: true, data: config });
  }),
);

// GET /api/payout/payouts — recent payout history
router.get(
  '/payouts',
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const limit = Math.min(Number(req.query.limit) || 20, 100);
    // Self-heal any payout stuck at PENDING because its transfer webhook was never
    // delivered, so simply opening this page — owner or platform staff — settles it
    // from Paystack's own record and the row stops reading "Sending"/"Pending"
    // forever. Best-effort and cheap: it short-circuits with no Paystack call when
    // there is nothing stale to reconcile, and a Paystack hiccup must not stop the
    // history from loading.
    await payoutService.reconcilePendingPayouts(req.tenantId!).catch(() => {});
    const items = await payoutService.listPayouts(limit);
    res.json({ success: true, data: { items } });
  }),
);

// GET /api/payout/pending — the orders that make up the CURRENT pending balance
// (the "what's in my wallet right now" view). Same `settings.edit` guard.
router.get(
  '/pending',
  requirePermission('settings.edit'),
  asyncHandler(async (_req, res) => {
    const pending = await payoutService.getPendingBreakdown();
    res.json({ success: true, data: pending });
  }),
);

// GET /api/payout/payouts/:id/breakdown — the transparency view of one payout: which
// orders composed it and the deduction that produced the net amount the shop received.
// Same `settings.edit` guard as the history, so both the shop owner and platform staff
// can open it.
router.get(
  '/payouts/:id/breakdown',
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const breakdown = await payoutService.getPayoutBreakdown(req.params.id);
    if (!breakdown) throw new AppError(404, 'Payout not found');
    res.json({ success: true, data: breakdown });
  }),
);

// POST /api/payout/run-now — "Retry payout now" for THIS tenant.
//
// A failed transfer never loses money: payoutService._failPayout puts the amount
// back into pendingCents and the next sweep retries it. But lastSweepAt is stamped
// before Paystack is called, so a failure still advances the schedule and the retry
// waits a full cadence (an hour for a tenant on EVERY_N_HOURS=1). Without this, a
// rejecting account burns an hour per attempt, and after fixing the cause (e.g.
// upgrading the Paystack business so Transfers are approved) you would have to sit
// and wait to learn whether it worked.
//
// `force` skips ONLY the due check. Every other guard still applies — payouts
// enabled, a momo recipient on file, the minimum payout, and the atomic
// capture-and-zero transaction — so it cannot double-pay: the capture zeroes the
// balance, and any concurrent sweep finds nothing left to send.
router.post(
  '/run-now',
  requireRole(UserRole.SYSTEM_ADMIN),
  requireStaffGrant('payouts'),
  requirePermission('settings.edit'),
  asyncHandler(async (req, res) => {
    const tenantId = req.tenantId!;
    // Before attempting a fresh sweep, settle anything already sent but stranded at
    // PENDING (a missed transfer webhook), so "Retry payout now" also clears a stuck
    // row rather than only ever kicking off a new transfer. Best-effort.
    await payoutService.reconcilePendingPayouts(tenantId).catch(() => {});
    const result = await payoutService.runSweepForTenant(tenantId, new Date(), {
      force: true,
    });

    // Turn the internal result into something a human can act on.
    const message = (() => {
      switch (result.status) {
        case 'swept':
          return `Payout sent: GH₵${((result.amountCents ?? 0) / 100).toFixed(2)}. ` +
            'Paystack confirms the transfer by webhook — the history will settle to Paid.';
        case 'failed':
          return `Paystack rejected the transfer: ${result.reason}. ` +
            'The money has been returned to the pending balance — nothing was lost.';
        case 'skipped':
          if (result.reason === 'disabled') {
            return 'Payouts are off, or no mobile-money number is set.';
          }
          if (result.reason === 'below_min') {
            return 'Nothing to pay out yet — the pending balance is below the minimum payout.';
          }
          if (result.reason === 'gateway_unfunded') {
            const cur = result.currency ?? 'GHS';
            return (
              `Payouts are blocked: the central Paystack balance is ${cur} ` +
              `${((result.gatewayAvailableCents ?? 0) / 100).toFixed(2)}, but this payout needs ${cur} ` +
              `${((result.requiredCents ?? 0) / 100).toFixed(2)} ` +
              `(${cur} ${((result.amountCents ?? 0) / 100).toFixed(2)} + ${cur} ${(TRANSFER_FEE_CENTS / 100).toFixed(2)} Paystack transfer fee). ` +
              "Nothing was debited — the shop's balance is still pending and goes out on the next sweep once the " +
              'gateway is funded. Fix: ask Paystack to switch the central business to "Manual payouts" so GHS ' +
              'collections settle into the Paystack balance, or top the balance up.'
            );
          }
          if (result.reason === 'no_central_key') {
            return 'The central payment gateway has no secret key on file — set it on the System Console "API keys" tab.';
          }
          return `Skipped: ${result.reason}`;
        default:
          return 'Nothing happened.';
      }
    })();

    res.json({
      success: true,
      data: { ok: result.status === 'swept', status: result.status, message },
    });
  }),
);

export default router;

/**
 * Internal sweep router — mounted before the auth/tenant chain. Guarded by a
 * shared secret so only the scheduler (Cloud Function → Cloud Run) can drive it.
 */
export const internalPayoutRouter = Router();

internalPayoutRouter.post(
  '/sweep',
  asyncHandler(async (req, res) => {
    const secret = process.env.PAYOUT_SWEEP_SECRET;
    if (!secret) {
      return res.status(500).json({ success: false, message: 'Payout sweep not configured' });
    }
    if (req.headers['x-payout-secret'] !== secret) {
      return res.status(403).json({ success: false, message: 'Forbidden' });
    }
    const summary = await payoutService.sweepAllDueTenants();
    res.json({ success: true, data: summary });
  }),
);
