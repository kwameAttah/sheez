import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { auditService } from './audit.service.js';
import { encrypt, decrypt, maskSecret } from '../../lib/encryption.js';
import { hubtelService } from '../hubtel.service.js';
import { bmsService } from '../bms.service.js';
import { paystackService } from '../paystack.service.js';
import { ocrService } from '../ocr.service.js';
import { AppError } from '../../middleware/errorHandler.js';

interface UpdateConfigInput {
  platformName?: string;
  defaultCurrency?: string;
  supportEmail?: string;
  smsGatewayKeys?: any;
  globalFeatures?: any;
  metadata?: any;
}

interface SmsGatewayConfig {
  provider: string;
  isEnabled: boolean;
  hubtelClientId: string | null;
  hubtelClientSecret: string | null;
  hubtelSenderId: string;
  bmsApiKey: string | null;
  bmsSenderId: string;
  gatewayBaseCost: number;
  resellPrice: number;
  marginPercent: number;
  minTopUpAmount: number;
}

interface PaystackGatewayConfig {
  isEnabled: boolean;
  publicKey: string | null;
  secretKey: string | null;
  webhookSecret: string | null;
}

export type AiProvider = 'OPENAI' | 'ANTHROPIC' | 'GEMINI';

export interface AiProviderConfig {
  provider: AiProvider;
  isEnabled: boolean;
  apiKey: string | null;
  model: string;
  /** What a metered AI action charges the tenant wallet (GHS). 0 = free. */
  sellPrice: number;
  /** What the platform roughly pays the provider per action (GHS) — margin display only. */
  baseCost: number;
}

interface UpdateAiProviderConfigInput {
  provider?: AiProvider;
  isEnabled?: boolean;
  apiKey?: string;
  model?: string;
  sellPrice?: number;
  baseCost?: number;
}

interface UpdatePaystackConfigInput {
  isEnabled?: boolean;
  publicKey?: string;
  secretKey?: string;
  webhookSecret?: string;
}

interface UpdateSmsConfigInput {
  provider?: string;
  isEnabled?: boolean;
  hubtelClientId?: string;
  hubtelClientSecret?: string;
  hubtelSenderId?: string;
  bmsApiKey?: string;
  bmsSenderId?: string;
  // Central SMS pricing (stored on smsGatewayKeys; the default every store's
  // wallet is charged unless it has a per-store override).
  gatewayBaseCost?: number;
  resellPrice?: number;
  minTopUpAmount?: number;
}

interface UpdateSmsPricingInput {
  gatewayBaseCost: number;
  resellPrice: number;
  minTopUpAmount?: number;
}

const PLATFORM_CONFIG_DEFAULTS = {
  platformName: 'Sheez',
  defaultCurrency: 'GHS',
  supportEmail: null as string | null,
  smsGatewayKeys: null as unknown,
  paystackGatewayKeys: null as unknown,
  aiProviderKeys: null as unknown,
  receiptConfig: null as unknown,
  globalFeatures: null as unknown,
  metadata: null as unknown,
};

// ── Subscription receipt template (global hirobase config) ──────────────────
// The PDF receipt emailed to a customer after a successful subscription
// payment, plus the platform email sender that delivers it. One config for all
// stores (subscriptions are collected centrally). The Resend API key is
// encrypted at rest; the "show*" flags toggle which fields render on the PDF.
export interface ReceiptConfig {
  // Platform email sender (Resend).
  resendApiKey: string | null;
  fromEmail: string | null;
  fromName: string;
  /** Copy of every receipt goes here (hirobase staff inbox). */
  adminEmail: string | null;
  // Branding / content the admin controls (colours are fixed hirobase brand).
  logoUrl: string | null;
  businessName: string;
  headerNote: string | null;
  footerNote: string | null;
  // Which fields render on the receipt.
  showLogo: boolean;
  showStoreName: boolean;
  showPlan: boolean;
  showPeriod: boolean;
  showReference: boolean;
  showFooter: boolean;
}

// Singleton platform config in Firestore: platform_config/singleton.
function configRef() {
  return appDb().collection('platform_config').doc('singleton');
}

export const platformConfigService = {
  async get(): Promise<Record<string, any>> {
    const ref = configRef();
    const snap = await ref.get();
    if (!snap.exists) {
      await ref.set({ ...PLATFORM_CONFIG_DEFAULTS, updatedAt: FieldValue.serverTimestamp() });
      return (await ref.get()).data() as Record<string, any>;
    }
    return snap.data() as Record<string, any>;
  },

  async update(input: UpdateConfigInput, superAdminId?: string) {
    // Get current config for audit
    const current = await this.get();

    const previousValue: any = {};
    const newValue: any = {};

    if (input.platformName !== undefined && input.platformName !== current.platformName) {
      previousValue.platformName = current.platformName;
      newValue.platformName = input.platformName;
    }
    if (input.defaultCurrency !== undefined && input.defaultCurrency !== current.defaultCurrency) {
      previousValue.defaultCurrency = current.defaultCurrency;
      newValue.defaultCurrency = input.defaultCurrency;
    }
    if (input.supportEmail !== undefined && input.supportEmail !== current.supportEmail) {
      previousValue.supportEmail = current.supportEmail;
      newValue.supportEmail = input.supportEmail;
    }
    if (input.globalFeatures !== undefined) {
      previousValue.globalFeatures = current.globalFeatures;
      newValue.globalFeatures = input.globalFeatures;
    }
    if (input.smsGatewayKeys !== undefined) {
      previousValue.smsGatewayKeys = '****';
      newValue.smsGatewayKeys = '****';
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.platformName !== undefined) patch.platformName = input.platformName;
    if (input.defaultCurrency !== undefined) patch.defaultCurrency = input.defaultCurrency;
    if (input.supportEmail !== undefined) patch.supportEmail = input.supportEmail;
    if (input.smsGatewayKeys !== undefined) patch.smsGatewayKeys = input.smsGatewayKeys;
    if (input.globalFeatures !== undefined) patch.globalFeatures = input.globalFeatures;
    if (input.metadata !== undefined) patch.metadata = input.metadata;
    await configRef().set(patch, { merge: true });
    const config = (await configRef().get()).data() as Record<string, any>;

    if (superAdminId && Object.keys(newValue).length > 0) {
      await auditService.log(
        'PLATFORM_CONFIG',
        'UPDATE',
        superAdminId,
        undefined,
        previousValue,
        newValue,
      );
    }

    return config;
  },

  // ==================== SMS Gateway Config ====================

  _parseSmsKeys(raw: any): SmsGatewayConfig {
    const keys = (typeof raw === 'string' ? JSON.parse(raw) : raw) || {};
    return {
      provider: keys.provider || 'HUBTEL',
      isEnabled: keys.isEnabled ?? false,
      hubtelClientId: keys.hubtelClientId || null,
      hubtelClientSecret: keys.hubtelClientSecret || null,
      hubtelSenderId: keys.hubtelSenderId || 'Sheez',
      bmsApiKey: keys.bmsApiKey || null,
      bmsSenderId: keys.bmsSenderId || 'Sheez',
      gatewayBaseCost: keys.gatewayBaseCost ?? 0.035,
      resellPrice: keys.resellPrice ?? 0.05,
      marginPercent: keys.marginPercent ?? 0,
      minTopUpAmount: keys.minTopUpAmount ?? 10,
    };
  },

  async getSmsConfig() {
    const config = await this.get();
    const sms = this._parseSmsKeys(config.smsGatewayKeys);

    return {
      provider: sms.provider,
      isEnabled: sms.isEnabled,
      hubtelClientId: sms.hubtelClientId ? maskSecret(decrypt(sms.hubtelClientId)) : null,
      hubtelClientSecret: sms.hubtelClientSecret ? maskSecret(decrypt(sms.hubtelClientSecret)) : null,
      hubtelSenderId: sms.hubtelSenderId,
      bmsApiKey: sms.bmsApiKey ? maskSecret(decrypt(sms.bmsApiKey)) : null,
      bmsSenderId: sms.bmsSenderId,
      gatewayBaseCost: sms.gatewayBaseCost,
      resellPrice: sms.resellPrice,
      marginPercent: sms.marginPercent,
      minTopUpAmount: sms.minTopUpAmount,
      // `hasCredentials` stays Hubtel-scoped for the legacy super-admin portal;
      // the per-provider flags are what the new gateway card reads.
      hasCredentials: !!(sms.hubtelClientId && sms.hubtelClientSecret),
      hasHubtelCredentials: !!(sms.hubtelClientId && sms.hubtelClientSecret),
      hasBmsCredentials: !!sms.bmsApiKey,
    };
  },

  async getSmsConfigRaw(): Promise<SmsGatewayConfig> {
    const config = await this.get();
    const sms = this._parseSmsKeys(config.smsGatewayKeys);

    return {
      ...sms,
      hubtelClientId: sms.hubtelClientId ? decrypt(sms.hubtelClientId) : null,
      hubtelClientSecret: sms.hubtelClientSecret ? decrypt(sms.hubtelClientSecret) : null,
      bmsApiKey: sms.bmsApiKey ? decrypt(sms.bmsApiKey) : null,
    };
  },

  async updateSmsConfig(input: UpdateSmsConfigInput, superAdminId: string) {
    const config = await this.get();
    const current = this._parseSmsKeys(config.smsGatewayKeys);

    const updated = { ...current };
    if (input.provider !== undefined) updated.provider = input.provider;
    if (input.isEnabled !== undefined) updated.isEnabled = input.isEnabled;
    if (input.hubtelSenderId !== undefined) updated.hubtelSenderId = input.hubtelSenderId;
    if (input.hubtelClientId !== undefined) {
      updated.hubtelClientId = input.hubtelClientId ? encrypt(input.hubtelClientId.trim()) : null;
    }
    if (input.hubtelClientSecret !== undefined) {
      updated.hubtelClientSecret = input.hubtelClientSecret ? encrypt(input.hubtelClientSecret.trim()) : null;
    }
    if (input.bmsSenderId !== undefined) updated.bmsSenderId = input.bmsSenderId;
    if (input.bmsApiKey !== undefined) {
      updated.bmsApiKey = input.bmsApiKey ? encrypt(input.bmsApiKey.trim()) : null;
    }
    if (input.gatewayBaseCost !== undefined) updated.gatewayBaseCost = input.gatewayBaseCost;
    if (input.resellPrice !== undefined) updated.resellPrice = input.resellPrice;
    if (input.minTopUpAmount !== undefined) updated.minTopUpAmount = input.minTopUpAmount;

    // Valid != usable: refuse to leave the gateway ENABLED on a provider that has
    // no credentials — switching the platform to it would silently stop all SMS.
    // (Mirrors the Paystack central-switch guard.)
    if (updated.isEnabled) {
      const activeReady =
        updated.provider === 'BMS'
          ? !!updated.bmsApiKey
          : !!(updated.hubtelClientId && updated.hubtelClientSecret);
      if (!activeReady) {
        throw new AppError(
          409,
          updated.provider === 'BMS'
            ? 'The BMS gateway has no API key, so making BMS the active provider would stop all SMS. Add a BMS API key first.'
            : 'The Hubtel gateway has no credentials, so making Hubtel the active provider would stop all SMS. Add Hubtel keys first.',
        );
      }
    }

    await configRef().set(
      { smsGatewayKeys: updated as any, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );

    await auditService.log(
      'PLATFORM_CONFIG',
      'UPDATE',
      superAdminId,
      undefined,
      { smsGatewayKeys: '****' },
      { smsGatewayKeys: '****', fields: Object.keys(input) },
    );

    return this.getSmsConfig();
  },

  async updateSmsPricing(input: UpdateSmsPricingInput, superAdminId: string) {
    if (input.resellPrice < input.gatewayBaseCost) {
      throw new AppError(400, 'Resell price cannot be less than gateway base cost');
    }

    const config = await this.get();
    const current = this._parseSmsKeys(config.smsGatewayKeys);

    const marginPercent = input.gatewayBaseCost > 0
      ? ((input.resellPrice - input.gatewayBaseCost) / input.gatewayBaseCost) * 100
      : 0;

    const updated = {
      ...current,
      gatewayBaseCost: input.gatewayBaseCost,
      resellPrice: input.resellPrice,
      marginPercent: Math.round(marginPercent * 100) / 100,
      ...(input.minTopUpAmount !== undefined && { minTopUpAmount: input.minTopUpAmount }),
    };

    await configRef().set(
      { smsGatewayKeys: updated as any, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );

    await auditService.log(
      'PLATFORM_CONFIG',
      'UPDATE',
      superAdminId,
      undefined,
      { gatewayBaseCost: current.gatewayBaseCost, resellPrice: current.resellPrice },
      { gatewayBaseCost: input.gatewayBaseCost, resellPrice: input.resellPrice, marginPercent },
    );

    return this.getSmsConfig();
  },

  async testSms(phone: string, superAdminId: string) {
    const sms = await this.getSmsConfigRaw();

    if (!sms.isEnabled) {
      throw new AppError(400, 'SMS gateway is not enabled');
    }

    let result;
    if (sms.provider === 'BMS') {
      if (!sms.bmsApiKey || !sms.bmsSenderId) {
        throw new AppError(400, 'BMS credentials are not configured');
      }
      result = await bmsService.sendSms({
        apiKey: sms.bmsApiKey,
        sender: sms.bmsSenderId,
        to: phone,
        content: 'This is a test message from Sheez platform.',
      });
    } else {
      if (!sms.hubtelClientId || !sms.hubtelClientSecret || !sms.hubtelSenderId) {
        throw new AppError(400, 'Hubtel credentials are not configured');
      }
      result = await hubtelService.sendSms({
        from: sms.hubtelSenderId,
        to: phone,
        content: 'This is a test message from Sheez platform.',
        clientId: sms.hubtelClientId,
        clientSecret: sms.hubtelClientSecret,
      });
    }

    await auditService.log(
      'PLATFORM_CONFIG',
      'UPDATE',
      superAdminId,
      undefined,
      {},
      { action: 'test_sms', phone, success: result.success },
    );

    return result;
  },

  // ==================== Paystack Gateway Config ====================

  _parsePaystackKeys(raw: any): PaystackGatewayConfig {
    const keys = (typeof raw === 'string' ? JSON.parse(raw) : raw) || {};
    return {
      isEnabled: keys.isEnabled ?? false,
      publicKey: keys.publicKey || null,
      secretKey: keys.secretKey || null,
      webhookSecret: keys.webhookSecret || null,
    };
  },

  async getPaystackConfig() {
    const config = await this.get();
    const ps = this._parsePaystackKeys(config.paystackGatewayKeys);

    return {
      isEnabled: ps.isEnabled,
      publicKey: ps.publicKey ? maskSecret(decrypt(ps.publicKey)) : null,
      secretKey: ps.secretKey ? maskSecret(decrypt(ps.secretKey)) : null,
      webhookSecret: ps.webhookSecret ? maskSecret(decrypt(ps.webhookSecret)) : null,
      hasCredentials: !!(ps.publicKey && ps.secretKey),
    };
  },

  async getPaystackConfigRaw(): Promise<PaystackGatewayConfig> {
    const config = await this.get();
    const ps = this._parsePaystackKeys(config.paystackGatewayKeys);

    return {
      ...ps,
      publicKey: ps.publicKey ? decrypt(ps.publicKey) : null,
      secretKey: ps.secretKey ? decrypt(ps.secretKey) : null,
      webhookSecret: ps.webhookSecret ? decrypt(ps.webhookSecret) : null,
    };
  },

  async updatePaystackConfig(input: UpdatePaystackConfigInput, superAdminId: string) {
    const config = await this.get();
    const current = this._parsePaystackKeys(config.paystackGatewayKeys);

    const updated = { ...current };
    if (input.isEnabled !== undefined) updated.isEnabled = input.isEnabled;
    if (input.publicKey !== undefined) {
      updated.publicKey = input.publicKey ? encrypt(input.publicKey.trim()) : null;
    }
    if (input.secretKey !== undefined) {
      updated.secretKey = input.secretKey ? encrypt(input.secretKey.trim()) : null;
    }
    if (input.webhookSecret !== undefined) {
      updated.webhookSecret = input.webhookSecret ? encrypt(input.webhookSecret.trim()) : null;
    }

    await configRef().set(
      { paystackGatewayKeys: updated as any, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );

    await auditService.log(
      'PLATFORM_CONFIG',
      'UPDATE',
      superAdminId,
      undefined,
      { paystackGatewayKeys: '****' },
      { paystackGatewayKeys: '****', fields: Object.keys(input) },
    );

    return this.getPaystackConfig();
  },

  async testPaystack(superAdminId: string) {
    const ps = await this.getPaystackConfigRaw();

    if (!ps.isEnabled) {
      throw new AppError(400, 'Paystack gateway is not enabled');
    }

    if (!ps.secretKey) {
      throw new AppError(400, 'Paystack secret key is not configured');
    }

    try {
      const response = await fetch('https://api.paystack.co/balance', {
        headers: {
          Authorization: `Bearer ${ps.secretKey}`,
        },
      });

      const data = await response.json();

      const result = {
        success: data.status === true,
        message: data.status ? 'Paystack credentials are valid' : (data.message || 'Invalid credentials'),
      };

      await auditService.log(
        'PLATFORM_CONFIG',
        'UPDATE',
        superAdminId,
        undefined,
        {},
        { action: 'test_paystack', success: result.success },
      );

      return result;
    } catch (error: any) {
      return {
        success: false,
        message: error.message || 'Failed to connect to Paystack',
      };
    }
  },

  // ==================== Subscription Receipt Config ====================

  _parseReceipt(raw: any): ReceiptConfig {
    const r = (typeof raw === 'string' ? JSON.parse(raw) : raw) || {};
    return {
      resendApiKey: r.resendApiKey || null,
      fromEmail: r.fromEmail || null,
      fromName: r.fromName || 'hirobase',
      adminEmail: r.adminEmail || null,
      logoUrl: r.logoUrl || null,
      businessName: r.businessName || 'hirobase',
      headerNote: r.headerNote ?? null,
      footerNote: r.footerNote ?? null,
      // Default every field ON so a freshly-configured receipt is complete.
      showLogo: r.showLogo ?? true,
      showStoreName: r.showStoreName ?? true,
      showPlan: r.showPlan ?? true,
      showPeriod: r.showPeriod ?? true,
      showReference: r.showReference ?? true,
      showFooter: r.showFooter ?? true,
    };
  },

  /** Masked view for the console (Resend key never returned raw). */
  async getReceiptConfig() {
    const config = await this.get();
    const r = this._parseReceipt(config.receiptConfig);
    return {
      ...r,
      resendApiKey: r.resendApiKey ? maskSecret(decrypt(r.resendApiKey)) : null,
      hasResendKey: !!r.resendApiKey,
      // The sender can actually deliver mail (key + verified from-address).
      canSend: !!(r.resendApiKey && r.fromEmail),
    };
  },

  /** Decrypted view for the sender (never leaves the server). */
  async getReceiptConfigForSend(): Promise<ReceiptConfig> {
    const config = await this.get();
    const r = this._parseReceipt(config.receiptConfig);
    return { ...r, resendApiKey: r.resendApiKey ? decrypt(r.resendApiKey) : null };
  },

  async updateReceiptConfig(
    input: Partial<{
      resendApiKey: string; // '' clears, absent keeps
      fromEmail: string;
      fromName: string;
      adminEmail: string;
      logoUrl: string;
      businessName: string;
      headerNote: string;
      footerNote: string;
      showLogo: boolean;
      showStoreName: boolean;
      showPlan: boolean;
      showPeriod: boolean;
      showReference: boolean;
      showFooter: boolean;
    }>,
    superAdminId: string,
  ) {
    const config = await this.get();
    const current = this._parseReceipt(config.receiptConfig);
    const updated: ReceiptConfig = { ...current };

    if (input.resendApiKey !== undefined) {
      updated.resendApiKey = input.resendApiKey ? encrypt(input.resendApiKey.trim()) : null;
    }
    if (input.fromEmail !== undefined) updated.fromEmail = input.fromEmail.trim() || null;
    if (input.fromName !== undefined) updated.fromName = input.fromName.trim() || 'hirobase';
    if (input.adminEmail !== undefined) updated.adminEmail = input.adminEmail.trim() || null;
    if (input.logoUrl !== undefined) updated.logoUrl = input.logoUrl.trim() || null;
    if (input.businessName !== undefined) {
      updated.businessName = input.businessName.trim() || 'hirobase';
    }
    if (input.headerNote !== undefined) updated.headerNote = input.headerNote.trim() || null;
    if (input.footerNote !== undefined) updated.footerNote = input.footerNote.trim() || null;
    for (const k of [
      'showLogo',
      'showStoreName',
      'showPlan',
      'showPeriod',
      'showReference',
      'showFooter',
    ] as const) {
      if (input[k] !== undefined) updated[k] = input[k]!;
    }

    await configRef().set(
      { receiptConfig: updated as any, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );

    await auditService.log(
      'PLATFORM_CONFIG',
      'UPDATE',
      superAdminId,
      undefined,
      { receiptConfig: '****' },
      { receiptConfig: '****', fields: Object.keys(input) },
    );

    return this.getReceiptConfig();
  },

  // ==================== AI Provider Config ====================

  _parseAiKeys(raw: any): AiProviderConfig {
    const keys = (typeof raw === 'string' ? JSON.parse(raw) : raw) || {};
    return {
      provider: (keys.provider as AiProvider) || 'OPENAI',
      isEnabled: keys.isEnabled ?? false,
      apiKey: keys.apiKey || null,
      model: keys.model || '',
      // Pricing defaults to 0 (= free / unmetered) so pre-existing configs
      // behave exactly as before until a price is deliberately set.
      sellPrice: typeof keys.sellPrice === 'number' ? keys.sellPrice : 0,
      baseCost: typeof keys.baseCost === 'number' ? keys.baseCost : 0,
    };
  },

  async getAiProviderConfig() {
    const config = await this.get();
    const ai = this._parseAiKeys(config.aiProviderKeys);

    return {
      provider: ai.provider,
      isEnabled: ai.isEnabled,
      apiKey: ai.apiKey ? maskSecret(decrypt(ai.apiKey)) : null,
      model: ai.model,
      hasCredentials: !!ai.apiKey,
      sellPrice: ai.sellPrice,
      baseCost: ai.baseCost,
    };
  },

  async getAiProviderConfigRaw(): Promise<AiProviderConfig> {
    const config = await this.get();
    const ai = this._parseAiKeys(config.aiProviderKeys);

    return {
      ...ai,
      apiKey: ai.apiKey ? decrypt(ai.apiKey) : null,
    };
  },

  async updateAiProviderConfig(input: UpdateAiProviderConfigInput, superAdminId: string) {
    const config = await this.get();
    const current = this._parseAiKeys(config.aiProviderKeys);

    const updated = { ...current };
    if (input.provider !== undefined) updated.provider = input.provider;
    if (input.isEnabled !== undefined) updated.isEnabled = input.isEnabled;
    if (input.model !== undefined) updated.model = input.model;
    if (input.apiKey !== undefined) {
      updated.apiKey = input.apiKey ? encrypt(input.apiKey.trim()) : null;
    }
    if (input.sellPrice !== undefined) updated.sellPrice = input.sellPrice;
    if (input.baseCost !== undefined) updated.baseCost = input.baseCost;

    await configRef().set(
      { aiProviderKeys: updated as any, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );

    await auditService.log(
      'PLATFORM_CONFIG',
      'UPDATE',
      superAdminId,
      undefined,
      { aiProviderKeys: '****' },
      { aiProviderKeys: '****', fields: Object.keys(input) },
    );

    return this.getAiProviderConfig();
  },

  async testAiProvider(superAdminId: string) {
    const ai = await this.getAiProviderConfigRaw();

    if (!ai.isEnabled) {
      throw new AppError(400, 'AI provider is not enabled');
    }
    if (!ai.apiKey) {
      throw new AppError(400, 'AI provider API key is not configured');
    }
    if (!ai.model) {
      throw new AppError(400, 'AI provider model is not configured');
    }

    const result = await ocrService.testProvider(ai);

    await auditService.log(
      'PLATFORM_CONFIG',
      'UPDATE',
      superAdminId,
      undefined,
      {},
      { action: 'test_ai_provider', provider: ai.provider, success: result.success },
    );

    return result;
  },
};
