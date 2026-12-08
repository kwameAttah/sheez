import { toCents } from '../lib/money.js';
import { emailConfigService } from './email-config.service.js';
import { smsConfigService } from './sms-config.service.js';
import { smsWalletService, type WalletKey } from './sms-wallet.service.js';
import { platformConfigService } from './super-admin/platform-config.service.js';

/**
 * chargeService — the one façade for metering a service action against the
 * tenant's prepaid (cents) wallet at the SELL price.
 *
 * Invariants (the spec's §12.4 "fail-open, opt-in"):
 *  - **No-op until funded.** A wallet that has never been topped up is never
 *    charged — `{charged:false}` and the action proceeds. A metering bug must
 *    degrade to "not charged", never to "blocked".
 *  - **Non-blocking for EMAIL/AI.** Funded but short ⇒ `{charged:false}` and
 *    the send/action still proceeds. Only SMS/WHATSAPP may hard-block, and
 *    their existing call sites keep their own inline logic — this façade
 *    supports those channels for a later opt-in migration, it does not change
 *    them today.
 *  - **Price resolution:** per-tenant override → central/platform sell price.
 *  - **Ledger rows are channel-tagged** and route to the wallet doc chosen by
 *    the platform `walletMode` (unified: everything on 'wallet'; separate:
 *    EMAIL→'email', AI→'ai'; SMS/WHATSAPP always 'wallet' — they share
 *    pricing, ledger, and send sites).
 *
 * Boundary with the credit wallet: this façade meters CHANNELS against cents;
 * `billingContextService.debitIfCredit` meters feature ACTIONS against integer
 * credits (only for CREDIT-plan tenants). Neither consults the other, so no
 * action is ever double-charged.
 */

export type MeterChannel = 'SMS' | 'WHATSAPP' | 'EMAIL' | 'AI';

export interface ChargeResult {
  charged: boolean;
  amountCents: number;
  walletKey: WalletKey;
}

const NON_BLOCKING: ReadonlySet<MeterChannel> = new Set(['EMAIL', 'AI']);

async function resolveWalletKey(channel: MeterChannel): Promise<WalletKey> {
  const mode = await smsConfigService.getWalletMode();
  if (mode === 'separate') {
    if (channel === 'EMAIL') return 'email';
    if (channel === 'AI') return 'ai';
  }
  return 'wallet';
}

/** Sell price per unit for a channel: tenant override → central/platform. */
async function unitPrice(channel: MeterChannel): Promise<number> {
  switch (channel) {
    case 'SMS': {
      const cfg = await smsConfigService.getCostConfig();
      return cfg.effectiveResellPrice ?? 0;
    }
    case 'WHATSAPP': {
      const cfg = await smsConfigService.getChannelCostConfig();
      return cfg.whatsapp.effectiveResellPrice ?? 0;
    }
    case 'EMAIL': {
      const cfg = await emailConfigService.get();
      return Number(cfg.emailCost) || 0;
    }
    case 'AI': {
      const [channelCfg, ai] = await Promise.all([
        smsConfigService.getChannelCostConfig(),
        platformConfigService.getAiProviderConfig(),
      ]);
      return channelCfg.aiCostOverride ?? ai.sellPrice ?? 0;
    }
  }
}

export const chargeService = {
  /**
   * Debit `quantity` units of `channel` from the tenant wallet. Never throws
   * for a non-blocking channel; for SMS/WHATSAPP an insufficient balance
   * propagates (matching their existing hard-block semantics).
   */
  async charge(input: {
    channel: MeterChannel;
    quantity: number;
    description: string;
    userId: string;
    entityId?: string;
  }): Promise<ChargeResult> {
    const { channel, quantity } = input;
    const walletKey = await resolveWalletKey(channel);

    try {
      const unit = await unitPrice(channel);
      const amount = Math.round(unit * quantity * 100) / 100;
      if (!Number.isFinite(amount) || amount <= 0 || quantity <= 0) {
        return { charged: false, amountCents: 0, walletKey };
      }

      // No-op until funded: never charge a tenant that has never topped up.
      if (!(await smsWalletService.isFunded(walletKey))) {
        return { charged: false, amountCents: 0, walletKey };
      }

      await smsWalletService.debit({
        amount,
        description: input.description,
        userId: input.userId,
        walletKey,
        channel,
      });
      return { charged: true, amountCents: toCents(amount), walletKey };
    } catch (err) {
      if (NON_BLOCKING.has(channel)) {
        // Insufficient funds — or any metering failure at all — must not stop
        // an email/AI action. The action proceeds uncharged.
        return { charged: false, amountCents: 0, walletKey };
      }
      throw err;
    }
  },

  /**
   * Return a previous charge (send failed after the debit). Best-effort and
   * never throws — a refund failure must not break the caller's error path.
   */
  async refundCharge(input: {
    channel: MeterChannel;
    amountCents: number;
    description: string;
    userId: string;
    walletKey: WalletKey;
  }): Promise<void> {
    if (input.amountCents <= 0) return;
    try {
      await smsWalletService.refund({
        amount: input.amountCents / 100,
        description: input.description,
        userId: input.userId,
        walletKey: input.walletKey,
        channel: input.channel,
      });
    } catch (err) {
      console.error('[chargeService] refund failed:', err);
    }
  },
};
