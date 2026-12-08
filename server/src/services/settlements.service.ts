/**
 * Settlements service — thin wrapper around @hirobase/payments-core.
 *
 * Each Sheez tenant maps 1:1 to a restaurant doc in the asetena-ride
 * "rides" Firestore (same entity Asetena consumers see and order from).
 * `req.tenantId` from our JWT is used as the Firestore doc ID.
 *
 * The feature-flag scope used for `paymentConfig` / `assertPaymentsEnabled`
 * is the Sheez-level "Sheez" tenant — payments are gated at platform
 * level, not per-restaurant. Per-restaurant rate overrides are still
 * supported by writing to `paymentConfig/tenants/{restaurantId}`.
 */
import {
  AppId,
  firestoreAdapter,
  MomoNetwork,
  PaymentConfigService,
  PaystackClient,
  requestInstantPayout,
  RequestInstantPayoutResult,
  SettlementDetails,
  SettlementMethod,
  setupBankSettlement,
  setupMomoSettlement,
  setDefaultSettlementMethod,
  StorageAdapter,
  PaymentsError,
} from '@hirobase/payments-core';
import { FieldValue } from 'firebase-admin/firestore';
import { riderDb } from '../lib/firebase-admin.js';

// Both values below are keys in the SHARED payments system (the
// @hirobase/payments-core library and the rides database it reads), not names
// of ours to choose:
//  - PAYMENTS_TENANT is the platform-level config document that system keeps.
//  - APP must be an app that library knows. Its AppId list does not include
//    Sheez yet, so settlements stay inert until 'SHEEZ' is added there. It is
//    deliberately NOT set to another app's id: that would file Sheez's
//    settlements under that app's records.
const PAYMENTS_TENANT = 'hirobase';
const APP = 'SHEEZ' as AppId;

let _adapter: StorageAdapter | null = null;
let _paystack: PaystackClient | null = null;
let _configService: PaymentConfigService | null = null;

function adapter(): StorageAdapter {
  if (_adapter) return _adapter;
  _adapter = firestoreAdapter({
    db: riderDb() as unknown as Parameters<typeof firestoreAdapter>[0]['db'],
    fieldValue: {
      increment: (n: number) => FieldValue.increment(n),
      serverTimestamp: () => FieldValue.serverTimestamp(),
    },
    recipientDocPath: (type, id) =>
      type === 'rider' ? `riders/${id}` : `restaurants/${id}`,
    tenantFeaturesDocPath: () => `tenants/${PAYMENTS_TENANT}`,
  });
  return _adapter;
}

function paystack(): PaystackClient {
  if (_paystack) return _paystack;
  _paystack = new PaystackClient({
    resolveCredentials: adapter().resolvePaystackSecretKey,
    logger: console,
  });
  return _paystack;
}

function configService(): PaymentConfigService {
  if (_configService) return _configService;
  _configService = new PaymentConfigService(adapter());
  return _configService;
}

export const settlementsService = {
  async getStatus(restaurantId: string) {
    const [settlement, earnings] = await Promise.all([
      adapter().getSettlement('merchant', restaurantId),
      adapter().getEarnings('merchant', restaurantId),
    ]);
    const config = await configService().get(PAYMENTS_TENANT);
    return {
      settlement,
      earnings,
      config: {
        commissionRate: config.commissionRate,
        merchant: config.merchant,
      },
    };
  },

  async listBanks() {
    return paystack().listBanks('ghana');
  },

  async setupBank(params: {
    restaurantId: string;
    businessName: string;
    bankCode: string;
    accountNumber: string;
    expectedAccountName?: string;
    primaryContactEmail?: string;
    primaryContactPhone?: string;
    makeDefault?: boolean;
  }): Promise<SettlementDetails> {
    return setupBankSettlement(
      adapter(),
      paystack(),
      configService(),
      {
        tenantId: PAYMENTS_TENANT,
        app: APP,
        recipientType: 'merchant',
        recipientId: params.restaurantId,
        businessName: params.businessName,
        bankCode: params.bankCode,
        accountNumber: params.accountNumber,
        expectedAccountName: params.expectedAccountName,
        primaryContactEmail: params.primaryContactEmail,
        primaryContactPhone: params.primaryContactPhone,
        makeDefault: params.makeDefault,
      },
      console
    );
  },

  async setupMomo(params: {
    restaurantId: string;
    name: string;
    phone: string;
    network: MomoNetwork;
    makeDefault?: boolean;
  }): Promise<SettlementDetails> {
    return setupMomoSettlement(
      adapter(),
      paystack(),
      configService(),
      {
        tenantId: PAYMENTS_TENANT,
        app: APP,
        recipientType: 'merchant',
        recipientId: params.restaurantId,
        name: params.name,
        phone: params.phone,
        network: params.network,
        makeDefault: params.makeDefault,
      },
      console
    );
  },

  async setDefault(
    restaurantId: string,
    method: SettlementMethod
  ): Promise<SettlementDetails> {
    return setDefaultSettlementMethod(
      adapter(),
      'merchant',
      restaurantId,
      method
    );
  },

  async requestCashOut(params: {
    restaurantId: string;
    amount: number;
  }): Promise<RequestInstantPayoutResult> {
    return requestInstantPayout(
      adapter(),
      paystack(),
      configService(),
      {
        tenantId: PAYMENTS_TENANT,
        app: APP,
        recipientType: 'merchant',
        recipientId: params.restaurantId,
        amount: params.amount,
        initiatedBy: 'merchant',
        reason: 'Sheez merchant cash-out',
      },
      console
    );
  },

  async listPayouts(restaurantId: string, limit = 20) {
    return adapter().listPayouts({ recipientId: restaurantId, limit });
  },

  isPaymentsError(e: unknown): e is PaymentsError {
    return e instanceof PaymentsError;
  },
};
