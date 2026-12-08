import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';
import { paystackService, type MomoNetwork } from './paystack.service.js';
import { smsConfigService } from './sms-config.service.js';

/**
 * Tenant-level configuration for automatic payouts.
 *
 * Online orders for these tenants are collected into the single central
 * Paystack "platform gateway" account; a scheduled sweep then transfers the
 * tenant's accumulated balance (minus an optional platform fee) to the shop
 * owner's mobile-money account on a fixed cadence. Lives in its own settings
 * doc (`settings/payout`), mirroring `settings/private_ordering`. Opt-in:
 * `enabled` defaults to false so existing tenants are untouched.
 *
 * IMPORTANT: a payout only makes sense for funds collected centrally. If a
 * tenant uses its OWN Paystack keys the money is already theirs — nothing to
 * sweep. The engine (payout.service) and the settings UI both guard on this.
 */

export const MOMO_NETWORKS: readonly MomoNetwork[] = ['MTN', 'VOD', 'ATL'];
export type PayoutCadence = 'DAILY' | 'EVERY_N_HOURS';

export interface PayoutMomo {
  network: MomoNetwork;
  phone: string;
  accountName: string;
  /** Paystack transfer-recipient code created on the central account. */
  recipientCode: string;
}

export interface PayoutSchedule {
  cadence: PayoutCadence;
  /** Interval when cadence === 'EVERY_N_HOURS' (1–168). */
  everyHours: number;
  /** Hour of day (0–23, Africa/Accra == UTC) when cadence === 'DAILY'. */
  hourOfDay: number;
}

export interface PayoutConfig {
  enabled: boolean;
  momo: PayoutMomo | null;
  schedule: PayoutSchedule;
  /** Platform keeps this % of each collected order; the owner gets the rest. */
  platformFeePercent: number;
  /** Skip sweeps while the accrued balance is below this (avoids dust transfers). */
  minPayoutCents: number;
  /** Runtime state written by the sweep engine (null until first sweep). */
  lastSweepAt: Date | null;
  nextSweepAt: Date | null;
}

export interface PayoutBalance {
  pendingCents: number;
  lifetimePaidCents: number;
  updatedAt: Date | null;
}

const DEFAULTS: PayoutConfig = {
  enabled: false,
  momo: null,
  schedule: { cadence: 'DAILY', everyHours: 6, hourOfDay: 0 },
  platformFeePercent: 0,
  minPayoutCents: 1000, // GHS 10 — below this we let the balance keep accruing
  lastSweepAt: null,
  nextSweepAt: null,
};

export function configRef() {
  return getTenantRoot().collection('settings').doc('payout');
}

export function balanceRef() {
  return getTenantRoot().collection('payout_ledger').doc('balance');
}

function toDate(v: unknown): Date | null {
  return v instanceof Timestamp ? v.toDate() : null;
}

function assertNetwork(network: string): asserts network is MomoNetwork {
  if (!MOMO_NETWORKS.includes(network as MomoNetwork)) {
    throw new AppError(400, `Unknown mobile-money network: ${network}`);
  }
}

export const payoutConfigService = {
  /** Effective config with defaults filled in for missing/legacy docs. */
  async get(): Promise<PayoutConfig> {
    const snap = await configRef().get();
    const stored = snap.exists ? (snap.data() as Record<string, any>) : {};
    return {
      enabled: stored.enabled === true,
      momo: stored.momo
        ? {
            network: stored.momo.network,
            phone: stored.momo.phone,
            accountName: stored.momo.accountName ?? '',
            recipientCode: stored.momo.recipientCode,
          }
        : null,
      schedule: {
        cadence: stored.schedule?.cadence === 'EVERY_N_HOURS' ? 'EVERY_N_HOURS' : 'DAILY',
        everyHours: stored.schedule?.everyHours ?? DEFAULTS.schedule.everyHours,
        hourOfDay: stored.schedule?.hourOfDay ?? DEFAULTS.schedule.hourOfDay,
      },
      platformFeePercent:
        typeof stored.platformFeePercent === 'number'
          ? stored.platformFeePercent
          : DEFAULTS.platformFeePercent,
      minPayoutCents:
        typeof stored.minPayoutCents === 'number'
          ? stored.minPayoutCents
          : DEFAULTS.minPayoutCents,
      lastSweepAt: toDate(stored.lastSweepAt),
      nextSweepAt: toDate(stored.nextSweepAt),
    };
  },

  async getBalance(): Promise<PayoutBalance> {
    const snap = await balanceRef().get();
    const stored = snap.exists ? (snap.data() as Record<string, any>) : {};
    return {
      pendingCents: stored.pendingCents ?? 0,
      lifetimePaidCents: stored.lifetimePaidCents ?? 0,
      updatedAt: toDate(stored.updatedAt),
    };
  },

  async update(
    input: Partial<
      Pick<
        PayoutConfig,
        'enabled' | 'schedule' | 'platformFeePercent' | 'minPayoutCents'
      >
    >,
  ): Promise<PayoutConfig> {
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };

    if (input.enabled !== undefined) {
      if (input.enabled === true) {
        // Can't enable auto-payout without a destination, and only makes sense
        // when orders collect centrally (checked live in the route).
        const current = await this.get();
        if (!current.momo?.recipientCode) {
          throw new AppError(400, 'Add a mobile-money payout account before enabling payouts');
        }
      }
      patch.enabled = input.enabled;
    }

    if (input.schedule !== undefined) {
      const s = input.schedule;
      if (s.cadence !== 'DAILY' && s.cadence !== 'EVERY_N_HOURS') {
        throw new AppError(400, 'Schedule cadence must be DAILY or EVERY_N_HOURS');
      }
      if (!Number.isInteger(s.everyHours) || s.everyHours < 1 || s.everyHours > 168) {
        throw new AppError(400, 'Payout interval must be between 1 and 168 hours');
      }
      if (!Number.isInteger(s.hourOfDay) || s.hourOfDay < 0 || s.hourOfDay > 23) {
        throw new AppError(400, 'Payout hour must be between 0 and 23');
      }
      patch.schedule = {
        cadence: s.cadence,
        everyHours: s.everyHours,
        hourOfDay: s.hourOfDay,
      };
    }

    if (input.platformFeePercent !== undefined) {
      if (
        !Number.isFinite(input.platformFeePercent) ||
        input.platformFeePercent < 0 ||
        input.platformFeePercent > 100
      ) {
        throw new AppError(400, 'Platform fee must be between 0 and 100');
      }
      patch.platformFeePercent = input.platformFeePercent;
    }

    if (input.minPayoutCents !== undefined) {
      if (!Number.isInteger(input.minPayoutCents) || input.minPayoutCents < 0) {
        throw new AppError(400, 'Minimum payout must be a non-negative whole number of pesewas');
      }
      patch.minPayoutCents = input.minPayoutCents;
    }

    await configRef().set(patch, { merge: true });
    return this.get();
  },

  /**
   * Register (or replace) the owner's mobile-money payout destination. Creates
   * a Paystack transfer recipient on the CENTRAL account and stores its
   * recipient code. Does not enable payouts — the tenant flips `enabled`
   * separately once the destination is confirmed.
   */
  async registerMomo(input: {
    network: string;
    phone: string;
    accountName: string;
  }): Promise<PayoutConfig> {
    assertNetwork(input.network);
    const phone = input.phone.replace(/\s+/g, '');
    if (!/^\d{9,15}$/.test(phone)) {
      throw new AppError(400, 'Enter a valid mobile-money phone number');
    }
    if (!input.accountName.trim()) {
      throw new AppError(400, 'Account name is required');
    }

    const secretKey = await smsConfigService.getCentralPaystackSecret();
    if (!secretKey) {
      throw new AppError(
        409,
        'The central payment gateway is not configured. Contact support to enable payouts.',
      );
    }

    const result = await paystackService.createTransferRecipient({
      name: input.accountName.trim(),
      phone,
      network: input.network,
      secretKey,
    });
    if (!result.success || !result.recipientCode) {
      throw new AppError(400, result.errorMessage || 'Could not verify that mobile-money account');
    }

    await configRef().set(
      {
        momo: {
          network: input.network,
          phone,
          accountName: input.accountName.trim(),
          recipientCode: result.recipientCode,
        },
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
    return this.get();
  },
};
