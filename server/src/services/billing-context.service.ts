import { appDb } from '../lib/firestore.js';
import { creditWalletService } from './credit-wallet.service.js';
import { AppError } from '../middleware/errorHandler.js';

// Cache: tenantId -> billingModel, expires after 60s
const billingModelCache = new Map<string, { model: string; expiresAt: number }>();
const CACHE_TTL = 60_000;

export const billingContextService = {
  async getBillingModel(tenantId: string): Promise<string> {
    // Check cache first
    const cached = billingModelCache.get(tenantId);
    if (cached && Date.now() < cached.expiresAt) {
      return cached.model;
    }

    // Latest ACTIVE subscription for the tenant (single-field query + in-memory
    // filter/sort avoids a composite index), then its plan's billingModel.
    const subsSnap = await appDb()
      .collection('platform_subscriptions')
      .where('tenantId', '==', tenantId)
      .get();
    const active = subsSnap.docs
      .map((d) => d.data() as any)
      .filter((s) => s.status === 'ACTIVE')
      .sort((a, b) => (b.createdAt?.toMillis?.() ?? 0) - (a.createdAt?.toMillis?.() ?? 0))[0];

    let model = 'SUBSCRIPTION';
    if (active?.planId) {
      const planDoc = await appDb().collection('platform_plans').doc(active.planId).get();
      model = (planDoc.exists && (planDoc.data() as any).billingModel) || 'SUBSCRIPTION';
    }

    billingModelCache.set(tenantId, {
      model,
      expiresAt: Date.now() + CACHE_TTL,
    });

    return model;
  },

  async requireCredits(tenantId: string, featureType: string, userId: string) {
    const model = await this.getBillingModel(tenantId);
    if (model !== 'CREDIT') return; // no-op for SUBSCRIPTION

    const cost = await creditWalletService.getFeatureCost(featureType);
    if (cost <= 0) return;

    const hasEnough = await creditWalletService.hasCredits(cost);
    if (!hasEnough) {
      throw new AppError(402, 'Insufficient credits. Please purchase more credits.');
    }
  },

  async debitIfCredit(
    tenantId: string,
    featureType: string,
    description: string,
    entityId: string,
    userId: string
  ) {
    const model = await this.getBillingModel(tenantId);
    if (model !== 'CREDIT') return;

    const cost = await creditWalletService.getFeatureCost(featureType);
    if (cost > 0) {
      await creditWalletService.debit({
        featureType,
        amount: cost,
        description,
        featureEntityId: entityId,
        userId,
      });
    }
  },

  async refundIfCredit(
    tenantId: string,
    featureType: string,
    description: string,
    entityId: string,
    userId: string
  ) {
    const model = await this.getBillingModel(tenantId);
    if (model !== 'CREDIT') return;

    const cost = await creditWalletService.getFeatureCost(featureType);
    if (cost > 0) {
      await creditWalletService.refund({
        featureType,
        amount: cost,
        description,
        featureEntityId: entityId,
        userId,
      });
    }
  },
};
