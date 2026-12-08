import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { AppError } from '../middleware/errorHandler.js';
import { encrypt, decrypt, maskSecret } from '../lib/encryption.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { smsAuditService } from './sms-audit.service.js';
import { hubtelService } from './hubtel.service.js';
import { bmsService } from './bms.service.js';
import { waapiService } from './waapi.service.js';
import { WAAPI_WEBHOOK_EVENTS } from '../lib/wa-chat.js';

const CONFIG_DOC = 'config';

interface SmsConfigDoc {
  isEnabled: boolean;
  hubtelSenderId: string | null;
  hubtelClientId: string | null; // encrypted — tenant's own Hubtel account (override)
  hubtelClientSecret: string | null; // encrypted — tenant's own Hubtel account (override)
  // The store's explicit SMS-provider override. null = inherit the central
  // active provider. Keys and this choice are independent concepts, exactly like
  // paystackMode: saving a key must never silently flip the active provider.
  smsProvider?: 'HUBTEL' | 'BMS' | null;
  bmsApiKey: string | null; // encrypted — the store's own BMS/mNotify key (override)
  paystackPublicKey: string | null; // encrypted
  paystackSecretKey: string | null; // encrypted
  // Which account collects this tenant's online orders. 'OWN' = the tenant's own
  // Paystack keys above; 'CENTRAL' = the platform gateway (which enables the
  // automatic-payout sweep). Undefined = legacy behaviour (derived from key
  // presence). An explicit 'CENTRAL' forces central even if own keys are on file.
  paystackMode?: 'OWN' | 'CENTRAL' | null;
  dailySendLimit: number;
  monthlySendLimit: number;
  smsOptOutFooterEnabled?: boolean;
  // Per-tenant SMS resell price (what one SMS part costs from the wallet). Null =
  // use the central price. Set by platform staff (System Console → Message costs).
  resellPriceOverride?: number | null;

  // ── WhatsApp (waapi) channel ────────────────────────────────────────────────
  // The central API token is platform-owned (platform_config/singleton.waapiConfig);
  // only the per-tenant INSTANCE (one connected number) and the routing toggles live
  // here. All default off/null so a tenant without WhatsApp is byte-identical to
  // today.
  whatsappEnabled?: boolean; // module on for this tenant (platform-provisioned)
  whatsappTransactionalEnabled?: boolean; // route transactional msgs via WhatsApp instead of SMS
  waapiInstanceId?: string | null; // this tenant's waapi instance id (not a secret)
  waapiConnectedNumber?: string | null; // cached display of the connected number
  waapiStatus?: 'CONNECTED' | 'DISCONNECTED' | null; // cached connection state
  waapiConnectedAt?: Timestamp | null; // when the number connected — drives warm-up ramp
  whatsappResellPriceOverride?: number | null; // per-tenant WhatsApp per-message price
  // Anti-ban knobs (platform-tunable; safe defaults in whatsapp-guard.ts):
  whatsappDailyCapOverride?: number | null; // hard daily send cap once warmed up
  whatsappQuietHours?: { start: number; end: number } | null; // local hours [start,end) sends allowed
  whatsappMaxFailureRatePercent?: number | null; // auto-pause a campaign above this failure ratio

  // Per-tenant AI action price (what one metered AI action, e.g. an OCR
  // extraction, charges the wallet). Null = the platform sell price
  // (platform_config/singleton.aiProviderKeys.sellPrice). System Console only.
  aiCostOverride?: number | null;

  createdAt: Timestamp;
  updatedAt: Timestamp;
}

const DEFAULT_CONFIG: Omit<SmsConfigDoc, 'createdAt' | 'updatedAt'> = {
  isEnabled: false,
  hubtelSenderId: null,
  hubtelClientId: null,
  hubtelClientSecret: null,
  smsProvider: null,
  bmsApiKey: null,
  paystackPublicKey: null,
  paystackSecretKey: null,
  paystackMode: null,
  dailySendLimit: 1000,
  monthlySendLimit: 10000,
  smsOptOutFooterEnabled: true,
  resellPriceOverride: null,
  whatsappEnabled: false,
  whatsappTransactionalEnabled: false,
  waapiInstanceId: null,
  waapiConnectedNumber: null,
  waapiStatus: null,
  waapiConnectedAt: null,
  whatsappResellPriceOverride: null,
  whatsappDailyCapOverride: null,
  whatsappQuietHours: null,
  whatsappMaxFailureRatePercent: null,
  aiCostOverride: null,
};

function configRef() {
  return getTenantRoot().collection('sms_config').doc(CONFIG_DOC);
}

let centralSmsCache: { data: ReturnType<typeof shapeCentralSms>; expiresAt: number } | null = null;
let centralWaapiCache: { data: ReturnType<typeof shapeCentralWaapi>; expiresAt: number } | null = null;
let centralPaystackCache: {
  data: ReturnType<typeof shapeCentralPaystack>;
  expiresAt: number;
} | null = null;

function shapeCentralSms(keys: Record<string, unknown>) {
  return {
    provider: (keys.provider as string) || 'HUBTEL',
    isEnabled: (keys.isEnabled as boolean) ?? false,
    hubtelClientId: (keys.hubtelClientId as string) || null,
    hubtelClientSecret: (keys.hubtelClientSecret as string) || null,
    hubtelSenderId: (keys.hubtelSenderId as string) || 'Sheez',
    bmsApiKey: (keys.bmsApiKey as string) || null,
    bmsSenderId: (keys.bmsSenderId as string) || 'Sheez',
    gatewayBaseCost: (keys.gatewayBaseCost as number) ?? 0.035,
    resellPrice: (keys.resellPrice as number) ?? 0.05,
    marginPercent: (keys.marginPercent as number) ?? 0,
    minTopUpAmount: (keys.minTopUpAmount as number) ?? 10,
  };
}

/**
 * The platform-owned WhatsApp (waapi) gateway config, at
 * platform_config/singleton.waapiConfig. ONE waapi account (Bearer token) holds an
 * instance per tenant; the token is central and encrypted at rest, exactly like the
 * central Hubtel/BMS keys. `resellPrice` is the per-message wallet charge (WhatsApp
 * has no SMS "parts", so 1 message = 1 unit).
 */
function shapeCentralWaapi(keys: Record<string, unknown>) {
  return {
    apiToken: (keys.apiToken as string) || null, // encrypted
    isEnabled: (keys.isEnabled as boolean) ?? false,
    resellPrice: (keys.resellPrice as number) ?? 0.1,
    baseCost: (keys.baseCost as number) ?? 0,
  };
}

function shapeCentralPaystack(keys: Record<string, unknown>) {
  return {
    isEnabled: (keys.isEnabled as boolean) ?? false,
    publicKey: (keys.publicKey as string) || null,
    secretKey: (keys.secretKey as string) || null,
    webhookSecret: (keys.webhookSecret as string) || null,
  };
}

/**
 * Whether a Paystack key pair is TEST credentials.
 *
 * A VALID key is not the same as a LIVE key: test credentials pass every "are
 * these keys usable?" check — the balance call succeeds, the Test button goes
 * green — but no real money can move through them. Anything that decides
 * whether real money is at stake must ask this, not merely whether keys exist.
 */
function isPaystackTestKey(publicKey: string | null, secretKey: string | null): boolean {
  return !!(publicKey?.startsWith('pk_test_') || secretKey?.startsWith('sk_test_'));
}

/**
 * The provider that ACTUALLY sends for this tenant right now. Mirrors the
 * Paystack `useOwn = hasKeys && mode !== 'CENTRAL'` precedence:
 *   1. the store's explicit override wins;
 *   2. else own keys imply their provider (legacy: own Hubtel keys => Hubtel);
 *   3. else the platform's central active provider.
 */
function computeActiveProvider(tenant: SmsConfigDoc, centralProvider: string): string {
  const tenantHasHubtel = !!(tenant.hubtelClientId && tenant.hubtelClientSecret);
  const tenantHasBms = !!tenant.bmsApiKey;
  const tenantEffective =
    tenant.smsProvider || (tenantHasHubtel ? 'HUBTEL' : tenantHasBms ? 'BMS' : null);
  return tenantEffective || centralProvider || 'HUBTEL';
}

/**
 * Resolve the DECRYPTED credentials for a SPECIFIC provider, preferring the
 * store's own over the central gateway's. Used both for the active provider
 * (getRaw) and, per historical message, by the delivery poller.
 */
function resolveSmsCreds(
  tenant: SmsConfigDoc,
  central: ReturnType<typeof shapeCentralSms>,
  provider: string
): {
  senderId: string | null;
  hubtelClientId: string | null;
  hubtelClientSecret: string | null;
  bmsApiKey: string | null;
  providerReady: boolean;
  managedCentrally: boolean;
} {
  const tenantSender = tenant.hubtelSenderId || null;

  if (provider === 'BMS') {
    const useOwn = !!tenant.bmsApiKey;
    const bmsApiKey = useOwn
      ? decrypt(tenant.bmsApiKey!)
      : central.bmsApiKey
        ? decrypt(central.bmsApiKey)
        : null;
    return {
      senderId: tenantSender || central.bmsSenderId,
      hubtelClientId: null,
      hubtelClientSecret: null,
      bmsApiKey,
      providerReady: !!bmsApiKey,
      managedCentrally: !useOwn,
    };
  }

  // HUBTEL (default).
  const useOwn = !!(tenant.hubtelClientId && tenant.hubtelClientSecret);
  const hubtelClientId = useOwn
    ? decrypt(tenant.hubtelClientId!)
    : central.hubtelClientId
      ? decrypt(central.hubtelClientId)
      : null;
  const hubtelClientSecret = useOwn
    ? decrypt(tenant.hubtelClientSecret!)
    : central.hubtelClientSecret
      ? decrypt(central.hubtelClientSecret)
      : null;
  return {
    senderId: tenantSender || central.hubtelSenderId,
    hubtelClientId,
    hubtelClientSecret,
    bmsApiKey: null,
    providerReady: !!(hubtelClientId && hubtelClientSecret),
    managedCentrally: !useOwn,
  };
}

async function getCentralSmsConfig() {
  if (centralSmsCache && Date.now() < centralSmsCache.expiresAt) {
    return centralSmsCache.data;
  }
  const snap = await appDb().collection('platform_config').doc('singleton').get();
  const raw = snap.exists ? (snap.data() as Record<string, unknown>).smsGatewayKeys : null;
  const keys =
    typeof raw === 'string' ? (JSON.parse(raw) as Record<string, unknown>) : (raw as Record<string, unknown>) || {};
  const data = shapeCentralSms(keys || {});
  centralSmsCache = { data, expiresAt: Date.now() + 60_000 };
  return data;
}

// Wallet mode (platform-wide): 'unified' = every metered channel debits the
// original sms_wallet/wallet doc (today's behaviour, and the default when the
// field is absent); 'separate' = EMAIL and AI route to their own wallet docs.
export type WalletMode = 'unified' | 'separate';
let walletModeCache: { data: WalletMode; expiresAt: number } | null = null;

async function readWalletMode(): Promise<WalletMode> {
  if (walletModeCache && Date.now() < walletModeCache.expiresAt) {
    return walletModeCache.data;
  }
  const snap = await appDb().collection('platform_config').doc('singleton').get();
  const raw = snap.exists ? (snap.data() as Record<string, unknown>).walletMode : null;
  const data: WalletMode = raw === 'separate' ? 'separate' : 'unified';
  walletModeCache = { data, expiresAt: Date.now() + 60_000 };
  return data;
}

async function getCentralWaapiConfig() {
  if (centralWaapiCache && Date.now() < centralWaapiCache.expiresAt) {
    return centralWaapiCache.data;
  }
  const snap = await appDb().collection('platform_config').doc('singleton').get();
  const raw = snap.exists ? (snap.data() as Record<string, unknown>).waapiConfig : null;
  const keys =
    typeof raw === 'string' ? (JSON.parse(raw) as Record<string, unknown>) : (raw as Record<string, unknown>) || {};
  const data = shapeCentralWaapi(keys || {});
  centralWaapiCache = { data, expiresAt: Date.now() + 60_000 };
  return data;
}

async function getCentralPaystackConfig() {
  if (centralPaystackCache && Date.now() < centralPaystackCache.expiresAt) {
    return centralPaystackCache.data;
  }
  const snap = await appDb().collection('platform_config').doc('singleton').get();
  const raw = snap.exists ? (snap.data() as Record<string, unknown>).paystackGatewayKeys : null;
  const keys =
    typeof raw === 'string' ? (JSON.parse(raw) as Record<string, unknown>) : (raw as Record<string, unknown>) || {};
  const data = shapeCentralPaystack(keys || {});
  centralPaystackCache = { data, expiresAt: Date.now() + 60_000 };
  return data;
}

async function ensureTenantConfig(): Promise<SmsConfigDoc> {
  const ref = configRef();
  const doc = await ref.get();
  if (!doc.exists) {
    const now = FieldValue.serverTimestamp();
    await ref.set({ ...DEFAULT_CONFIG, createdAt: now, updatedAt: now });
    return (await ref.get()).data() as SmsConfigDoc;
  }
  return doc.data() as SmsConfigDoc;
}

export const smsConfigService = {
  async get() {
    const [central, tenant, centralPaystack, centralWaapi] = await Promise.all([
      getCentralSmsConfig(),
      ensureTenantConfig(),
      getCentralPaystackConfig(),
      getCentralWaapiConfig(),
    ]);

    // A tenant may override the central Hubtel account with its own credentials
    // (both must be set to activate); otherwise fall back to the central gateway.
    const tenantHasHubtel = !!(tenant.hubtelClientId && tenant.hubtelClientSecret);
    const effHubtelClientId = tenantHasHubtel ? tenant.hubtelClientId : central.hubtelClientId;
    const effHubtelClientSecret = tenantHasHubtel
      ? tenant.hubtelClientSecret
      : central.hubtelClientSecret;
    const hubtelClientId = effHubtelClientId
      ? maskSecret(decrypt(effHubtelClientId))
      : null;
    const hubtelClientSecret = effHubtelClientSecret
      ? maskSecret(decrypt(effHubtelClientSecret))
      : null;

    // BMS (mNotify): same "tenant's own overrides central" rule, single API key.
    const tenantHasBms = !!tenant.bmsApiKey;
    const effBmsApiKey = tenantHasBms ? tenant.bmsApiKey : central.bmsApiKey;
    const bmsApiKeyMasked = effBmsApiKey ? maskSecret(decrypt(effBmsApiKey)) : null;
    const activeProvider = computeActiveProvider(tenant, central.provider);

    // See getRaw(): tenant's own key pair works independently of the central
    // switch; central keys count only when the central gateway is enabled.
    const tenantHasPaystackKeys = !!(
      tenant.paystackPublicKey && tenant.paystackSecretKey
    );
    // Effective mode: an explicit 'CENTRAL' forces the platform gateway even
    // when own keys are on file; otherwise own keys (when present) win.
    const effectiveOwn = tenantHasPaystackKeys && tenant.paystackMode !== 'CENTRAL';

    return {
      provider: central.provider,
      // The provider that actually sends for this store right now (override, else
      // own-keys-derived, else the central switch), and the store's explicit
      // override (null = follow the platform).
      activeProvider,
      smsProvider: tenant.smsProvider ?? null,
      bmsApiKey: bmsApiKeyMasked,
      hasBmsCredentials: !!effBmsApiKey,
      tenantHasBmsCredentials: tenantHasBms,
      bmsManagedCentrally: !tenantHasBms,
      hubtelSenderId: tenant.hubtelSenderId || central.hubtelSenderId,
      tenantSenderId: tenant.hubtelSenderId || null,
      hubtelClientId,
      hubtelClientSecret,
      hasHubtelCredentials: !!(effHubtelClientId && effHubtelClientSecret),
      tenantHasHubtelCredentials: tenantHasHubtel,
      hubtelManagedCentrally: !tenantHasHubtel,
      gatewayManagedCentrally: !tenantHasHubtel,
      gatewayBaseCost: central.gatewayBaseCost,
      resellPrice: tenant.resellPriceOverride ?? central.resellPrice,
      marginPercent: central.marginPercent,
      minTopUpAmount: central.minTopUpAmount,
      isEnabled: central.isEnabled && tenant.isEnabled,
      tenantSmsEnabled: tenant.isEnabled,
      platformSmsEnabled: central.isEnabled,
      paystackGatewayEnabled: centralPaystack.isEnabled,
      // Whether a messaging-wallet TOP-UP can transact. Top-ups buy platform
      // credit and therefore always collect into the central Sheez account
      // (see getWalletPaystackKeys) — so a tenant's OWN keys must never make
      // this true. They used to, which is precisely how a store with its own
      // keys ended up topping up its SMS wallet on its own Paystack account.
      hasPaystackCredentials: !!(
        centralPaystack.isEnabled && centralPaystack.publicKey && centralPaystack.secretKey
      ),
      // The central gateway is holding Paystack TEST keys. Top-ups still work
      // (so the platform can be exercised end to end), but no real money moves —
      // the top-up sheet says so loudly and the wallet transaction is tagged.
      paystackGatewayTestMode:
        centralPaystack.isEnabled &&
        isPaystackTestKey(
          centralPaystack.publicKey ? decrypt(centralPaystack.publicKey) : null,
          centralPaystack.secretKey ? decrypt(centralPaystack.secretKey) : null,
        ),
      paystackManagedCentrally:
        !(tenant.paystackPublicKey && tenant.paystackSecretKey) &&
        !!(centralPaystack.publicKey && centralPaystack.secretKey),
      // Order-payment readiness (hybrid): the tenant's own keys work regardless
      // of the central switch; otherwise the central gateway when it is enabled.
      // Kept distinct from `hasPaystackCredentials`, which is the central-gated
      // view the SMS/credit wallet top-up flow uses.
      onlinePaymentsReady: effectiveOwn
        ? true
        : !!(
            centralPaystack.isEnabled &&
            centralPaystack.publicKey &&
            centralPaystack.secretKey
          ),
      // Whether online orders currently route to the tenant's OWN account.
      onlinePaymentsOwnKeys: effectiveOwn,
      // Whether own keys are on file at all (independent of the active mode, so
      // the UI can show "keys saved" even while routing centrally).
      hasOwnPaystackKeys: tenantHasPaystackKeys,
      // The chosen mode surfaced to the tenant UI.
      paystackMode: (effectiveOwn ? 'OWN' : 'CENTRAL') as 'OWN' | 'CENTRAL',
      dailySendLimit: tenant.dailySendLimit,
      monthlySendLimit: tenant.monthlySendLimit,
      smsOptOutFooterEnabled: tenant.smsOptOutFooterEnabled ?? true,

      // ── WhatsApp (waapi) channel, for the settings UI ──────────────────────
      whatsappPlatformEnabled: centralWaapi.isEnabled && !!centralWaapi.apiToken,
      whatsappEnabled: tenant.whatsappEnabled ?? false,
      whatsappTransactionalEnabled: tenant.whatsappTransactionalEnabled ?? false,
      whatsappProvisioned: !!tenant.waapiInstanceId,
      whatsappStatus: tenant.waapiStatus ?? 'DISCONNECTED',
      whatsappConnectedNumber: tenant.waapiConnectedNumber ?? null,
      whatsappResellPrice: tenant.whatsappResellPriceOverride ?? centralWaapi.resellPrice,
      whatsappResellPriceOverride: tenant.whatsappResellPriceOverride ?? null,
      whatsappDailyCapOverride: tenant.whatsappDailyCapOverride ?? null,
      whatsappQuietHours: tenant.whatsappQuietHours ?? null,
      whatsappMaxFailureRatePercent: tenant.whatsappMaxFailureRatePercent ?? null,
    };
  },

  /**
   * The tenant's resolved SMS-SENDING config (Hubtel account, price, limits).
   *
   * Deliberately carries NO Paystack keys. It used to, resolved as
   * `tenant.key ?? central.key` — right for a store's own storefront orders and
   * exactly wrong for the two callers that actually used it (the SMS wallet and
   * credit wallet top-ups), which buy PLATFORM credit and must therefore collect
   * into Sheez's account. Every Paystack consumer now has to name the
   * account it means: getOrderPaystackKeys (storefront orders),
   * getWalletPaystackKeys (platform credit), getCentralPaystackSecret (payouts
   * and the platform webhook).
   */
  async getRaw() {
    const [central, tenant] = await Promise.all([
      getCentralSmsConfig(),
      ensureTenantConfig(),
    ]);

    // Resolve the active provider and ITS credentials. `provider` is now the
    // RESOLVED active provider (it used to always be central.provider). The
    // hubtel* fields stay for back-compat and carry creds only when Hubtel is
    // active; `bmsApiKey` / `senderId` / `providerReady` are the generic seam the
    // dispatcher (smsSender.send) reads. With no override, no own BMS key, and a
    // central provider of HUBTEL, this is byte-identical to the old behaviour.
    const provider = computeActiveProvider(tenant, central.provider);
    const creds = resolveSmsCreds(tenant, central, provider);

    return {
      provider,
      senderId: creds.senderId,
      providerReady: creds.providerReady,
      hubtelSenderId: creds.senderId,
      hubtelClientId: creds.hubtelClientId,
      hubtelClientSecret: creds.hubtelClientSecret,
      bmsApiKey: creds.bmsApiKey,
      // Null on SMS bundles; present so getRaw() and getWhatsappBundle() share ONE
      // shape (the dispatcher reads these only for provider WHATSAPP).
      waapiApiToken: null as string | null,
      waapiInstanceId: null as string | null,
      hubtelManagedCentrally: creds.managedCentrally,
      gatewayBaseCost: central.gatewayBaseCost,
      resellPrice: tenant.resellPriceOverride ?? central.resellPrice,
      marginPercent: central.marginPercent,
      minTopUpAmount: central.minTopUpAmount,
      isEnabled: central.isEnabled && tenant.isEnabled,
      dailySendLimit: tenant.dailySendLimit,
      monthlySendLimit: tenant.monthlySendLimit,
      smsOptOutFooterEnabled: tenant.smsOptOutFooterEnabled ?? true,
    };
  },

  /**
   * The resolved WhatsApp (waapi) send bundle for this tenant. Same SHAPE as
   * getRaw() (so transactional/campaign callers are channel-agnostic) but with
   * `provider: 'WHATSAPP'`, the platform token + this tenant's instance, and the
   * WhatsApp per-message price. `providerReady`/`isEnabled` require the central
   * gateway on, the module on, an instance, and a CONNECTED number.
   */
  async getWhatsappBundle() {
    const [central, tenant] = await Promise.all([
      getCentralWaapiConfig(),
      ensureTenantConfig(),
    ]);
    const apiToken = central.apiToken ? decrypt(central.apiToken) : null;
    const connected = tenant.waapiStatus === 'CONNECTED';
    const ready = !!(central.isEnabled && apiToken && tenant.waapiInstanceId && connected);
    return {
      provider: 'WHATSAPP',
      senderId: tenant.waapiConnectedNumber ?? null,
      providerReady: ready,
      hubtelSenderId: tenant.waapiConnectedNumber ?? null,
      hubtelClientId: null as string | null,
      hubtelClientSecret: null as string | null,
      bmsApiKey: null as string | null,
      waapiApiToken: apiToken,
      waapiInstanceId: tenant.waapiInstanceId ?? null,
      hubtelManagedCentrally: true,
      gatewayBaseCost: central.baseCost,
      resellPrice: tenant.whatsappResellPriceOverride ?? central.resellPrice,
      marginPercent: 0,
      minTopUpAmount: 0,
      isEnabled: !!(central.isEnabled && tenant.whatsappEnabled && connected),
      dailySendLimit: tenant.dailySendLimit,
      monthlySendLimit: tenant.monthlySendLimit,
      // WhatsApp carries no telco STOP footer (opt-out is app-side + inbound STOP).
      smsOptOutFooterEnabled: false,
    };
  },

  /**
   * The send config for a TRANSACTIONAL message: WhatsApp when the tenant has
   * opted its transactional traffic to WhatsApp AND a number is connected;
   * otherwise the normal SMS bundle. This is the single seam transactional call
   * sites switch to (from getRaw()).
   */
  async resolveTransactionalConfig() {
    const tenant = await ensureTenantConfig();
    if (tenant.whatsappTransactionalEnabled && tenant.waapiStatus === 'CONNECTED') {
      const wa = await this.getWhatsappBundle();
      // Both must hold: technically reachable (token+instance+connected) AND the
      // module/gateway enabled. Otherwise fall back to SMS so a misconfig never
      // drops a store's order confirmations into a dead channel.
      if (wa.providerReady && wa.isEnabled) return wa;
    }
    return this.getRaw();
  },

  /** The send config for an explicit channel (used by the campaign batcher). */
  async getSendConfigForChannel(channel: 'SMS' | 'WHATSAPP') {
    return channel === 'WHATSAPP' ? this.getWhatsappBundle() : this.getRaw();
  },

  /**
   * The resolved (decrypted) send bundle for a SPECIFIC provider, independent of
   * which one is currently active. The delivery poller uses this to re-check a
   * historical message via the provider that actually sent it, and the per-
   * provider Test buttons use it to test one provider's keys directly.
   */
  async getBundleForProvider(provider: string) {
    const [central, tenant] = await Promise.all([
      getCentralSmsConfig(),
      ensureTenantConfig(),
    ]);
    const creds = resolveSmsCreds(tenant, central, provider);
    return {
      provider,
      senderId: creds.senderId,
      hubtelClientId: creds.hubtelClientId,
      hubtelClientSecret: creds.hubtelClientSecret,
      bmsApiKey: creds.bmsApiKey,
      providerReady: creds.providerReady,
      managedCentrally: creds.managedCentrally,
    };
  },

  // ── WhatsApp (waapi) management ─────────────────────────────────────────────

  /**
   * Give this tenant a waapi INSTANCE (one connectable number) and turn the module
   * on. SYSTEM_ADMIN only.
   *
   * waapi accounts have a FIXED number of paid instance slots — creating a new one
   * 403s ("create instance failed") when none are free. So we ADOPT an existing
   * account instance that isn't already assigned to another store, and only fall
   * back to creating one when the account genuinely has none. Idempotent: returns
   * the tenant's instance if it already has one. The owner then connects a number
   * with getWhatsappQr().
   */
  async provisionWhatsappInstance() {
    const [central, tenant] = await Promise.all([
      getCentralWaapiConfig(),
      ensureTenantConfig(),
    ]);
    if (tenant.waapiInstanceId) {
      return { instanceId: tenant.waapiInstanceId, alreadyProvisioned: true };
    }
    const apiToken = central.apiToken ? decrypt(central.apiToken) : null;
    if (!central.isEnabled || !apiToken) {
      throw new AppError(
        409,
        'The WhatsApp gateway is not configured yet. A platform admin must add the waapi token in the System Console first.',
      );
    }

    // Which account instances are already claimed by other stores (so we never
    // hand two stores the same number).
    const usedSnap = await appDb().collectionGroup('sms_config').get();
    const claimed = new Set<string>();
    for (const d of usedSnap.docs) {
      const id = (d.data() as { waapiInstanceId?: string | null }).waapiInstanceId;
      if (id) claimed.add(String(id));
    }

    const list = await waapiService.listInstances(apiToken);
    let instanceId: string | undefined;
    if (list.success && list.instances && list.instances.length) {
      const free = list.instances.find((i) => !claimed.has(i.id));
      if (free) {
        instanceId = free.id;
      } else {
        throw new AppError(
          409,
          `All ${list.instances.length} WhatsApp instance(s) on the waapi account are already assigned to other stores. Add another instance in the waapi.app dashboard, then Provision again.`,
        );
      }
    } else {
      // No instances on the account — try to create one (works only if a slot is free).
      const created = await waapiService.createInstance(apiToken);
      if (!created.success || !created.instanceId) {
        throw new AppError(
          502,
          `${created.errorMessage || 'waapi could not create an instance'}. Buy a WhatsApp instance in the waapi.app dashboard, then Provision again.`,
        );
      }
      instanceId = created.instanceId;
    }

    await configRef().update({
      waapiInstanceId: instanceId,
      whatsappEnabled: true,
      waapiStatus: 'DISCONNECTED',
      waapiConnectedNumber: null,
      waapiConnectedAt: null,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return { instanceId, alreadyProvisioned: false };
  },

  /** The pairing QR for the shop owner to scan (connect their number). */
  async getWhatsappQr(): Promise<{ qr: string | null; connected: boolean; message?: string }> {
    const [central, tenant] = await Promise.all([
      getCentralWaapiConfig(),
      ensureTenantConfig(),
    ]);
    const apiToken = central.apiToken ? decrypt(central.apiToken) : null;
    if (!apiToken || !tenant.waapiInstanceId) {
      return { qr: null, connected: false, message: 'WhatsApp is not set up for this store yet.' };
    }
    // Refresh status first — a connected instance returns no QR.
    const status = await waapiService.getStatus(apiToken, tenant.waapiInstanceId);
    if (status.success && status.connected) {
      await this._persistWaapiStatus(true, status.phone ?? null);
      return { qr: null, connected: true, message: 'Number already connected.' };
    }
    let qr = await waapiService.getQr(apiToken, tenant.waapiInstanceId);
    // Only reboot when the client genuinely isn't ready (HTTP error), not merely
    // when the QR is momentarily empty — rebooting on every empty read would reset
    // the client and never settle.
    if (!qr.qr && qr.status && qr.status >= 400) {
      await waapiService.reboot(apiToken, tenant.waapiInstanceId);
      await new Promise((r) => setTimeout(r, 3500));
      qr = await waapiService.getQr(apiToken, tenant.waapiInstanceId);
    }
    if (qr.qr) return { qr: qr.qr, connected: false };
    return {
      qr: null,
      connected: false,
      message:
        qr.errorMessage ||
        'The WhatsApp client is still starting — wait a few seconds and tap "Refresh code".',
    };
  },

  /** Poll and persist the connection status (used by the settings screen). */
  async refreshWhatsappStatus(): Promise<{
    connected: boolean;
    number: string | null;
    message?: string;
  }> {
    const [central, tenant] = await Promise.all([
      getCentralWaapiConfig(),
      ensureTenantConfig(),
    ]);
    const apiToken = central.apiToken ? decrypt(central.apiToken) : null;
    if (!apiToken || !tenant.waapiInstanceId) {
      return { connected: false, number: null, message: 'WhatsApp is not set up for this store yet.' };
    }
    const status = await waapiService.getStatus(apiToken, tenant.waapiInstanceId);
    if (!status.success) {
      return { connected: false, number: tenant.waapiConnectedNumber ?? null, message: status.errorMessage };
    }
    await this._persistWaapiStatus(!!status.connected, status.phone ?? null);
    return {
      connected: !!status.connected,
      number: status.phone ?? tenant.waapiConnectedNumber ?? null,
    };
  },

  /** Disconnect the connected number so a different one can be paired. */
  async logoutWhatsapp() {
    const [central, tenant] = await Promise.all([
      getCentralWaapiConfig(),
      ensureTenantConfig(),
    ]);
    const apiToken = central.apiToken ? decrypt(central.apiToken) : null;
    if (apiToken && tenant.waapiInstanceId) {
      await waapiService.logout(apiToken, tenant.waapiInstanceId);
    }
    await this._persistWaapiStatus(false, null);
    return this.get();
  },

  /** Persist a resolved connection status (also called from the webhook path). */
  async _persistWaapiStatus(connected: boolean, phone: string | null) {
    const patch: Record<string, unknown> = {
      waapiStatus: connected ? 'CONNECTED' : 'DISCONNECTED',
      updatedAt: FieldValue.serverTimestamp(),
    };
    if (connected) {
      patch.waapiConnectedNumber = phone;
      patch.waapiConnectedAt = FieldValue.serverTimestamp();
    } else {
      patch.waapiConnectedNumber = null;
    }
    await configRef().set(patch, { merge: true });
  },

  /**
   * Tenant OWNER: set the WhatsApp routing toggles. Enabling transactional routing
   * is guarded on a CONNECTED number (like the SMS provider switch) so we never
   * silently drop a store's order confirmations into a dead channel.
   */
  async setWhatsappToggles(
    input: { whatsappEnabled?: boolean; whatsappTransactionalEnabled?: boolean },
    userId: string,
    ipAddress?: string,
  ) {
    const tenant = await ensureTenantConfig();
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.whatsappEnabled !== undefined) patch.whatsappEnabled = input.whatsappEnabled;
    if (input.whatsappTransactionalEnabled !== undefined) {
      if (input.whatsappTransactionalEnabled && tenant.waapiStatus !== 'CONNECTED') {
        throw new AppError(
          409,
          'Connect a WhatsApp number first — otherwise transactional messages would have nowhere to go.',
        );
      }
      patch.whatsappTransactionalEnabled = input.whatsappTransactionalEnabled;
    }
    await configRef().update(patch);
    await smsAuditService.log({
      action: 'CONFIG_UPDATED',
      entityType: 'SmsConfig',
      entityId: CONFIG_DOC,
      details: { fields: Object.keys(input) },
      userId,
      ipAddress,
    });
    return this.get();
  },

  /** SYSTEM_ADMIN: per-tenant WhatsApp per-message price (null = central price). */
  async setWhatsappResellPriceOverride(value: number | null) {
    if (value !== null && (!Number.isFinite(value) || value < 0)) {
      throw new Error('WhatsApp cost must be a non-negative number');
    }
    await ensureTenantConfig();
    await configRef().update({
      whatsappResellPriceOverride: value,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return this.getCostConfig();
  },

  /** SYSTEM_ADMIN: per-tenant anti-ban knobs (null = library defaults). */
  async setWhatsappGuardConfig(input: {
    whatsappDailyCapOverride?: number | null;
    whatsappQuietHours?: { start: number; end: number } | null;
    whatsappMaxFailureRatePercent?: number | null;
  }) {
    await ensureTenantConfig();
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.whatsappDailyCapOverride !== undefined) patch.whatsappDailyCapOverride = input.whatsappDailyCapOverride;
    if (input.whatsappQuietHours !== undefined) patch.whatsappQuietHours = input.whatsappQuietHours;
    if (input.whatsappMaxFailureRatePercent !== undefined) {
      patch.whatsappMaxFailureRatePercent = input.whatsappMaxFailureRatePercent;
    }
    await configRef().update(patch);
    return this.get();
  },

  /** The resolved anti-ban knobs + instance handle, for whatsapp-guard.ts. */
  async getWhatsappGuardContext() {
    const [central, tenant] = await Promise.all([
      getCentralWaapiConfig(),
      ensureTenantConfig(),
    ]);
    return {
      apiToken: central.apiToken ? decrypt(central.apiToken) : null,
      instanceId: tenant.waapiInstanceId ?? null,
      connected: tenant.waapiStatus === 'CONNECTED',
      connectedAt: tenant.waapiConnectedAt ?? null,
      dailyCapOverride: tenant.whatsappDailyCapOverride ?? null,
      quietHours: tenant.whatsappQuietHours ?? null,
      maxFailureRatePercent: tenant.whatsappMaxFailureRatePercent ?? null,
    };
  },

  /**
   * SYSTEM_ADMIN: prove the saved waapi token authenticates, WITHOUT creating a
   * billable instance (GET /instances). Never throws — returns { ok, message } so
   * the console can show the exact reason. This is the button that turns a cryptic
   * "provision failed: Unauthenticated" into "your waapi token is rejected".
   */
  async testWhatsappToken(): Promise<{ ok: boolean; message: string }> {
    const central = await getCentralWaapiConfig();
    const apiToken = central.apiToken ? decrypt(central.apiToken) : null;
    if (!apiToken) {
      return { ok: false, message: 'No waapi token saved yet — add one and save first.' };
    }
    const r = await waapiService.listInstances(apiToken);
    if (r.success) {
      return {
        ok: true,
        message: `Token works — ${r.count ?? 0} instance(s) on the waapi account.`,
      };
    }
    if (r.status === 401) {
      return {
        ok: false,
        message:
          'waapi rejected the token (401 Unauthenticated). Re-copy your API token from waapi.app → User API Tokens.',
      };
    }
    return { ok: false, message: r.errorMessage || 'waapi rejected the token.' };
  },

  /**
   * SYSTEM_ADMIN: the platform-wide waapi gateway (token + price). Stored at
   * platform_config/singleton.waapiConfig with the token encrypted at rest. Keys
   * are merged, so passing only `isEnabled` leaves the token untouched.
   */
  /**
   * The System Console's WhatsApp tab payload: the central waapi gateway
   * (token MASKED, never raw) + the current tenant's instance/routing state
   * and per-tenant overrides. SYSTEM_ADMIN surface only.
   */
  async getWhatsappAdminBundle() {
    const [central, tenant] = await Promise.all([
      getCentralWaapiConfig(),
      ensureTenantConfig(),
    ]);
    return {
      central: {
        isEnabled: central.isEnabled,
        resellPrice: central.resellPrice,
        baseCost: central.baseCost,
        hasToken: !!central.apiToken,
        apiToken: central.apiToken ? maskSecret(decrypt(central.apiToken)) : null,
      },
      tenant: {
        whatsappEnabled: tenant.whatsappEnabled ?? false,
        whatsappTransactionalEnabled: tenant.whatsappTransactionalEnabled ?? false,
        waapiInstanceId: tenant.waapiInstanceId ?? null,
        waapiConnectedNumber: tenant.waapiConnectedNumber ?? null,
        waapiStatus: tenant.waapiStatus ?? null,
        whatsappResellPriceOverride: tenant.whatsappResellPriceOverride ?? null,
        whatsappDailyCapOverride: tenant.whatsappDailyCapOverride ?? null,
        whatsappQuietHours: tenant.whatsappQuietHours ?? null,
        whatsappMaxFailureRatePercent: tenant.whatsappMaxFailureRatePercent ?? null,
      },
    };
  },

  async setCentralWaapiConfig(input: {
    apiToken?: string | null;
    isEnabled?: boolean;
    resellPrice?: number;
    baseCost?: number;
  }) {
    const ref = appDb().collection('platform_config').doc('singleton');
    const snap = await ref.get();
    const raw = snap.exists ? (snap.data() as Record<string, unknown>).waapiConfig : null;
    const existing =
      typeof raw === 'string' ? (JSON.parse(raw) as Record<string, unknown>) : (raw as Record<string, unknown>) || {};
    const next: Record<string, unknown> = { ...(existing || {}) };
    if (input.apiToken !== undefined) {
      next.apiToken = input.apiToken ? encrypt(input.apiToken.trim()) : null;
    }
    if (input.isEnabled !== undefined) next.isEnabled = input.isEnabled;
    if (input.resellPrice !== undefined) next.resellPrice = input.resellPrice;
    if (input.baseCost !== undefined) next.baseCost = input.baseCost;
    await ref.set({ waapiConfig: next }, { merge: true });
    centralWaapiCache = null;
    return shapeCentralWaapi(next);
  },

  /**
   * Point this tenant's waapi instance at the secret webhook address with the
   * events the WhatsApp inbox needs. Refuses, rather than registering an address
   * that would then reject every call, when no secret is configured.
   */
  async registerWaapiWebhook(): Promise<{ registered: boolean; events: string[]; host: string }> {
    const secret = (process.env.WAAPI_WEBHOOK_SECRET ?? '')
      .split(',')
      .map((v) => v.trim())
      .find((v) => v.length >= 16);
    if (!secret) {
      throw new AppError(409, 'WAAPI_WEBHOOK_SECRET is not set on the server, so there is no secure address to register.');
    }
    const [central, tenant] = await Promise.all([getCentralWaapiConfig(), ensureTenantConfig()]);
    const apiToken = central.apiToken ? decrypt(central.apiToken) : null;
    if (!apiToken) throw new AppError(409, 'The platform WhatsApp gateway is not configured.');
    if (!tenant.waapiInstanceId) throw new AppError(409, 'This store has no WhatsApp number set up yet.');

    // Always the app's own host — never a tenant custom domain (same rule as the
    // subscription renewal link): this address is the platform's, not the shop's.
    const base = (process.env.WAAPI_WEBHOOK_BASE_URL || 'https://sheez-app.web.app').replace(/\/+$/, '');
    const result = await waapiService.setWebhook(
      apiToken,
      tenant.waapiInstanceId,
      `${base}/api/webhooks/waapi/${encodeURIComponent(secret)}`,
      WAAPI_WEBHOOK_EVENTS,
    );
    if (!result.success) {
      throw new AppError(502, `waapi did not accept the webhook: ${result.errorMessage ?? 'unknown error'}`);
    }
    await configRef().set(
      { waapiWebhookRegisteredAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
    return { registered: true, events: WAAPI_WEBHOOK_EVENTS, host: new URL(base).host };
  },

  /**
   * Context-less: flip a tenant's cached WhatsApp connection status by instance id.
   * The waapi status webhook has no tenant context, so it finds the owning
   * sms_config doc by `waapiInstanceId` via a collection-group query.
   */
  async applyWaapiStatusByInstanceId(
    instanceId: string,
    input: { connected: boolean; phone?: string | null },
  ): Promise<boolean> {
    const snap = await appDb()
      .collectionGroup('sms_config')
      .where('waapiInstanceId', '==', instanceId)
      .limit(1)
      .get();
    if (snap.empty) return false;
    const ref = snap.docs[0].ref;
    const patch: Record<string, unknown> = {
      waapiStatus: input.connected ? 'CONNECTED' : 'DISCONNECTED',
      updatedAt: FieldValue.serverTimestamp(),
    };
    if (input.connected) {
      if (input.phone !== undefined) patch.waapiConnectedNumber = input.phone;
      patch.waapiConnectedAt = FieldValue.serverTimestamp();
    } else {
      patch.waapiConnectedNumber = null;
    }
    await ref.set(patch, { merge: true });
    return true;
  },

  /**
   * The decrypted CENTRAL Paystack secret key, independent of any tenant.
   * Payouts move money that was collected into the central "platform gateway"
   * account, so recipient creation, transfers, and transfer-webhook signature
   * checks must always use this key — never a tenant's own key (which
   * getRaw()/getOrderPaystackKeys() would return when the tenant has its own).
   * Returns null when the central gateway is disabled or unconfigured. Needs no
   * tenant context, so it is safe on the (context-less) webhook route.
   */
  async getCentralPaystackSecret(): Promise<string | null> {
    const central = await getCentralPaystackConfig();
    return central.secretKey ? decrypt(central.secretKey) : null;
  },

  /**
   * Resolve the Paystack keys for MESSAGING-WALLET TOP-UPS (SMS credit and the
   * credit wallet) — ALWAYS the central Sheez account, never a tenant's own.
   *
   * A top-up buys platform credit: Sheez is the one who then pays Hubtel for
   * the sends, so the money has to land in Sheez's account. This used to
   * resolve through getRaw(), which preferred the tenant's own keys, with two
   * consequences: a store with its own keys collected its own SMS-credit top-ups
   * (the platform gave away credit for money it never received), and a store whose
   * own keys were TEST keys minted real, spendable credit from a fake test
   * payment — which is what put a TEST badge on the top-up checkout.
   *
   * `testMode` means the central keys themselves are test credentials: the top-up
   * is allowed to proceed (so the platform stays exercisable end to end) but no
   * real money moves, so callers must label it and tag the ledger entry.
   */
  async getWalletPaystackKeys(): Promise<{
    publicKey: string | null;
    secretKey: string | null;
    ready: boolean;
    testMode: boolean;
  }> {
    const central = await getCentralPaystackConfig();
    if (!central.isEnabled) {
      return { publicKey: null, secretKey: null, ready: false, testMode: false };
    }
    const publicKey = central.publicKey ? decrypt(central.publicKey) : null;
    const secretKey = central.secretKey ? decrypt(central.secretKey) : null;
    return {
      publicKey,
      secretKey,
      ready: !!(publicKey && secretKey),
      testMode: isPaystackTestKey(publicKey, secretKey),
    };
  },

  /**
   * Resolve the Paystack keys for STOREFRONT ORDER payments (hybrid): a tenant
   * that has set BOTH its own keys transacts on its own account regardless of
   * the central switch; otherwise fall back to the central gateway when it is
   * enabled. Distinct from getWalletPaystackKeys(), which is platform money.
   */
  async getOrderPaystackKeys(): Promise<{
    publicKey: string | null;
    secretKey: string | null;
    ready: boolean;
    managedCentrally: boolean;
  }> {
    const [tenant, centralPaystack] = await Promise.all([
      ensureTenantConfig(),
      getCentralPaystackConfig(),
    ]);
    const tenantHasKeys = !!(
      tenant.paystackPublicKey && tenant.paystackSecretKey
    );
    // Honour an explicit mode: 'CENTRAL' forces the platform gateway even when
    // the tenant has own keys on file; otherwise (mode 'OWN' or legacy undefined)
    // use the tenant's own keys when present. Own mode still needs the keys.
    const useOwn = tenantHasKeys && tenant.paystackMode !== 'CENTRAL';
    const publicKey = useOwn
      ? decrypt(tenant.paystackPublicKey!)
      : centralPaystack.isEnabled && centralPaystack.publicKey
        ? decrypt(centralPaystack.publicKey)
        : null;
    const secretKey = useOwn
      ? decrypt(tenant.paystackSecretKey!)
      : centralPaystack.isEnabled && centralPaystack.secretKey
        ? decrypt(centralPaystack.secretKey)
        : null;
    return {
      publicKey,
      secretKey,
      ready: !!(publicKey && secretKey),
      managedCentrally: !useOwn,
    };
  },

  /**
   * Per-tenant SMS cost for the System Console. `effectiveResellPrice` is what a
   * send actually charges the wallet (the override, else the central price).
   */
  async getCostConfig() {
    const [central, tenant] = await Promise.all([
      getCentralSmsConfig(),
      ensureTenantConfig(),
    ]);
    return {
      centralResellPrice: central.resellPrice,
      resellPriceOverride: tenant.resellPriceOverride ?? null,
      effectiveResellPrice: tenant.resellPriceOverride ?? central.resellPrice,
    };
  },

  /** Set (or clear, with null) the per-tenant SMS resell price. SYSTEM_ADMIN. */
  async setResellPriceOverride(value: number | null) {
    if (value !== null && (!Number.isFinite(value) || value < 0)) {
      throw new Error('SMS cost must be a non-negative number');
    }
    await ensureTenantConfig();
    await configRef().update({
      resellPriceOverride: value,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return this.getCostConfig();
  },

  /** Platform-wide wallet mode ('unified' default; absent field = unified). */
  async getWalletMode(): Promise<WalletMode> {
    return readWalletMode();
  },

  /** SYSTEM_ADMIN: flip the platform-wide wallet mode. */
  async setWalletMode(mode: WalletMode): Promise<WalletMode> {
    await appDb()
      .collection('platform_config')
      .doc('singleton')
      .set({ walletMode: mode, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    walletModeCache = null;
    return mode;
  },

  /** Set (or clear, with null) the per-tenant AI action price. SYSTEM_ADMIN. */
  async setAiCostOverride(value: number | null) {
    if (value !== null && (!Number.isFinite(value) || value < 0)) {
      throw new Error('AI cost must be a non-negative number');
    }
    await ensureTenantConfig();
    await configRef().update({
      aiCostOverride: value,
      updatedAt: FieldValue.serverTimestamp(),
    });
  },

  /**
   * WhatsApp + AI cost blocks for the System Console costs card (the SMS block
   * stays `getCostConfig`, byte-identical for existing callers). WhatsApp's
   * central price lives in `platform_config/singleton.waapiConfig`; the AI
   * central sell price lives in `aiProviderKeys` (composed by the route).
   */
  async getChannelCostConfig() {
    const [centralWaapi, tenant] = await Promise.all([
      getCentralWaapiConfig(),
      ensureTenantConfig(),
    ]);
    return {
      whatsapp: {
        centralResellPrice: centralWaapi.resellPrice,
        resellPriceOverride: tenant.whatsappResellPriceOverride ?? null,
        effectiveResellPrice:
          tenant.whatsappResellPriceOverride ?? centralWaapi.resellPrice,
      },
      aiCostOverride: tenant.aiCostOverride ?? null,
    };
  },

  async update(
    input: {
      isEnabled?: boolean;
      hubtelSenderId?: string;
      smsOptOutFooterEnabled?: boolean;
      smsProvider?: 'HUBTEL' | 'BMS' | null;
    },
    userId: string,
    ipAddress?: string
  ) {
    const existing = await ensureTenantConfig();
    const ref = configRef();
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.isEnabled !== undefined) patch.isEnabled = input.isEnabled;
    if (input.hubtelSenderId !== undefined) patch.hubtelSenderId = input.hubtelSenderId?.trim() || null;
    if (input.smsOptOutFooterEnabled !== undefined) patch.smsOptOutFooterEnabled = input.smsOptOutFooterEnabled;

    // Store SMS-provider override. Choosing a concrete provider makes it the
    // active one for this store, so it is gated like the central switch: refuse
    // when that provider has no resolvable credentials (neither the store's own
    // nor the central gateway's) — which would silently stop this store's SMS.
    // null clears the override (follow the platform) and needs no guard.
    if (input.smsProvider !== undefined) {
      if (input.smsProvider) {
        const central = await getCentralSmsConfig();
        const creds = resolveSmsCreds(existing, central, input.smsProvider);
        if (!creds.providerReady) {
          throw new AppError(
            409,
            input.smsProvider === 'BMS'
              ? 'No BMS key resolves for this store yet (neither its own nor the platform gateway), so switching to BMS would stop its SMS. Add a BMS key first.'
              : 'No Hubtel keys resolve for this store yet (neither its own nor the platform gateway), so switching to Hubtel would stop its SMS. Add Hubtel keys first.'
          );
        }
      }
      patch.smsProvider = input.smsProvider;
    }
    await ref.update(patch);

    await smsAuditService.log({
      action: 'CONFIG_UPDATED',
      entityType: 'SmsConfig',
      entityId: CONFIG_DOC,
      details: { fields: Object.keys(input) },
      userId,
      ipAddress,
    });

    return this.get();
  },

  async updatePaystackKeys(
    input: { paystackPublicKey?: string; paystackSecretKey?: string },
    userId: string,
    ipAddress?: string
  ) {
    const existing = await ensureTenantConfig();
    const ref = configRef();
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.paystackPublicKey !== undefined) {
      patch.paystackPublicKey = input.paystackPublicKey
        ? encrypt(input.paystackPublicKey.trim())
        : null;
    }
    if (input.paystackSecretKey !== undefined) {
      patch.paystackSecretKey = input.paystackSecretKey
        ? encrypt(input.paystackSecretKey.trim())
        : null;
    }

    // KEYS AND MODE ARE SEPARATE CONCEPTS. This System Console card manages the
    // store's OWN Paystack *keys*; the collecting *mode* is the tenant's own choice
    // on /settings/payments (updateTenantPaystack). So this must never overwrite an
    // explicit mode.
    //
    // It used to force 'OWN' whenever both keys were on file. Because willHave*
    // falls back to the keys already stored — and choosing CENTRAL deliberately
    // leaves them on file — that condition was permanently true, so every save here
    // silently clobbered a tenant's explicit CENTRAL back to OWN, and the card has no
    // mode selector to undo it. That is the "it keeps reverting to my own Paystack"
    // bug.
    //
    // Only two narrow, safe derivations remain:
    //   * legacy tenants with no mode stored yet (null/undefined) get promoted to
    //     'OWN' once both keys are on file — the case this derivation was actually
    //     added for (a stale CENTRAL kept fresh keys from ever resolving);
    //   * an 'OWN' tenant whose keys are both cleared falls back to 'CENTRAL',
    //     because OWN without keys cannot resolve.
    // An explicit 'OWN' or 'CENTRAL' is otherwise left exactly as the tenant set it.
    const willHavePublic =
      input.paystackPublicKey !== undefined
        ? !!input.paystackPublicKey.trim()
        : !!existing.paystackPublicKey;
    const willHaveSecret =
      input.paystackSecretKey !== undefined
        ? !!input.paystackSecretKey.trim()
        : !!existing.paystackSecretKey;
    const storedMode = existing.paystackMode; // raw stored value (ensureTenantConfig → doc.data())

    if (willHavePublic && willHaveSecret) {
      if (storedMode !== 'OWN' && storedMode !== 'CENTRAL') {
        patch.paystackMode = 'OWN'; // legacy: no explicit choice on file yet
      }
    } else if (!willHavePublic && !willHaveSecret && storedMode === 'OWN') {
      patch.paystackMode = 'CENTRAL'; // OWN with no keys can't resolve
    }

    await ref.update(patch);

    await smsAuditService.log({
      action: 'CONFIG_UPDATED',
      entityType: 'SmsConfig',
      entityId: CONFIG_DOC,
      details: {
        fields: Object.keys(input),
        ...(patch.paystackMode ? { paystackMode: patch.paystackMode } : {}),
      },
      userId,
      ipAddress,
    });

    return this.get();
  },

  /**
   * Tenant self-service: choose the online-payment account and (for OWN) store
   * the tenant's own Paystack keys. 'CENTRAL' routes online orders through the
   * platform gateway (which enables automatic payouts); 'OWN' uses the tenant's
   * own keys and keeps their money. Guarded by `settings.edit` at the route
   * (tenant OWNER) — distinct from the SYSTEM_ADMIN-only `updatePaystackKeys`.
   */
  async updateTenantPaystack(
    input: { mode: 'OWN' | 'CENTRAL'; paystackPublicKey?: string; paystackSecretKey?: string },
    userId: string,
    ipAddress?: string,
  ) {
    const existing = await ensureTenantConfig();
    const ref = configRef();
    const patch: Record<string, unknown> = {
      paystackMode: input.mode,
      updatedAt: FieldValue.serverTimestamp(),
    };
    if (input.paystackPublicKey !== undefined) {
      patch.paystackPublicKey = input.paystackPublicKey
        ? encrypt(input.paystackPublicKey.trim())
        : null;
    }
    if (input.paystackSecretKey !== undefined) {
      patch.paystackSecretKey = input.paystackSecretKey
        ? encrypt(input.paystackSecretKey.trim())
        : null;
    }

    if (input.mode === 'CENTRAL') {
      // The mirror of the OWN guard below, and it is not academic: switching to
      // CENTRAL while the platform gateway has no usable keys resolves order
      // payments to nothing, and if pay-on-delivery is off the store can then take
      // NO payment at all. That took smoovie's checkout down for 11 minutes on
      // 2026-07-11. Refuse it with an explanation instead of silently breaking
      // the money path.
      const central = await getCentralPaystackConfig();
      const centralUsable = !!(central.isEnabled && central.publicKey && central.secretKey);
      if (!centralUsable) {
        throw new AppError(
          409,
          "The Sheez account isn't set up to collect payments yet, so switching to it " +
            'would stop your online payments. Keep using your own Paystack account until a ' +
            'platform admin configures the Sheez gateway.',
        );
      }

      // A VALID key is not the same as a LIVE key. Paystack test credentials pass
      // every "are these keys usable?" check — the balance call succeeds, the test
      // button goes green — but a store collecting through them cannot take a real
      // card or momo payment. On 2026-07-12 smoovie was switched to CENTRAL while
      // the platform gateway held pk_test_ keys and, with pay-on-delivery off, spent
      // the morning unable to collect a single real cedi while looking perfectly
      // healthy. Presence + enabled is not enough; check the keys are live.
      const centralPublic = central.publicKey ? decrypt(central.publicKey) : null;
      const centralSecret = central.secretKey ? decrypt(central.secretKey) : null;
      if (isPaystackTestKey(centralPublic, centralSecret)) {
        throw new AppError(
          409,
          'The Sheez gateway is set up with Paystack TEST keys, so this store ' +
            'would not be able to take real payments. Add live keys (pk_live_… / ' +
            'sk_live_…) to the platform gateway first.',
        );
      }
    }

    if (input.mode === 'OWN') {
      // Own mode needs both keys to resolve after this write (provided now, or
      // already on file). Guard so a tenant can't route to a broken own account.
      const willHavePublic =
        input.paystackPublicKey !== undefined
          ? !!input.paystackPublicKey.trim()
          : !!existing.paystackPublicKey;
      const willHaveSecret =
        input.paystackSecretKey !== undefined
          ? !!input.paystackSecretKey.trim()
          : !!existing.paystackSecretKey;
      if (!willHavePublic || !willHaveSecret) {
        throw new AppError(
          400,
          'Enter both your Paystack public and secret keys to use your own account',
        );
      }
    }

    await ref.update(patch);

    await smsAuditService.log({
      action: 'CONFIG_UPDATED',
      entityType: 'SmsConfig',
      entityId: CONFIG_DOC,
      details: { fields: ['paystackMode'], mode: input.mode },
      userId,
      ipAddress,
    });

    return this.get();
  },

  async updateHubtelKeys(
    input: { hubtelClientId?: string; hubtelClientSecret?: string },
    userId: string,
    ipAddress?: string
  ) {
    await ensureTenantConfig();
    const ref = configRef();
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.hubtelClientId !== undefined) {
      patch.hubtelClientId = input.hubtelClientId
        ? encrypt(input.hubtelClientId.trim())
        : null;
    }
    if (input.hubtelClientSecret !== undefined) {
      patch.hubtelClientSecret = input.hubtelClientSecret
        ? encrypt(input.hubtelClientSecret.trim())
        : null;
    }
    await ref.update(patch);

    await smsAuditService.log({
      action: 'CONFIG_UPDATED',
      entityType: 'SmsConfig',
      entityId: CONFIG_DOC,
      details: { fields: Object.keys(input) },
      userId,
      ipAddress,
    });

    return this.get();
  },

  /**
   * The store's own BMS/mNotify API key. When set it overrides the central BMS
   * gateway for this store; clearing it (empty string) falls back to central.
   * SYSTEM_ADMIN-only, exactly like updateHubtelKeys.
   */
  async updateBmsKey(
    input: { bmsApiKey?: string },
    userId: string,
    ipAddress?: string
  ) {
    await ensureTenantConfig();
    const ref = configRef();
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.bmsApiKey !== undefined) {
      patch.bmsApiKey = input.bmsApiKey ? encrypt(input.bmsApiKey.trim()) : null;
    }
    await ref.update(patch);

    await smsAuditService.log({
      action: 'CONFIG_UPDATED',
      entityType: 'SmsConfig',
      entityId: CONFIG_DOC,
      details: { fields: Object.keys(input) },
      userId,
      ipAddress,
    });

    return this.get();
  },

  /**
   * Connectivity test for the tenant's storefront-order Paystack keys: hits
   * Paystack's authenticated GET /balance with the RESOLVED secret key (own
   * keys when active, else the central gateway). Proves the key authenticates
   * without moving any money. Never throws for a provider failure — returns
   * { ok:false, message } so the console can show the reason.
   */
  async testPaystackKeys(): Promise<{ ok: boolean; message: string }> {
    const keys = await this.getOrderPaystackKeys();
    if (!keys.secretKey) {
      return { ok: false, message: 'No Paystack secret key on file yet — save your keys first.' };
    }
    const scope = keys.managedCentrally ? 'platform gateway' : "this store's own";
    try {
      const response = await fetch('https://api.paystack.co/balance', {
        headers: { Authorization: `Bearer ${keys.secretKey}` },
      });
      const data = (await response.json()) as {
        status?: boolean;
        message?: string;
        data?: Array<{ currency?: string; balance?: number }>;
      };
      if (data.status === true) {
        const first = Array.isArray(data.data) ? data.data[0] : undefined;
        const bal =
          first && typeof first.balance === 'number'
            ? ` — balance ${(first.balance / 100).toFixed(2)} ${first.currency ?? ''}`.trimEnd()
            : '';
        return { ok: true, message: `Paystack ${scope} keys are valid${bal}.` };
      }
      return { ok: false, message: data.message || 'Paystack rejected the secret key.' };
    } catch (err) {
      return { ok: false, message: (err as Error).message || 'Could not reach Paystack.' };
    }
  },

  /**
   * Connectivity test for the tenant's SMS setup: sends a REAL test SMS to the
   * given number through the RESOLVED Hubtel account. Hubtel can "accept" a
   * message it never delivers (unapproved sender id), so `ok` means Hubtel
   * accepted it — the admin must confirm the handset actually received it.
   */
  async testHubtelKeys(toPhone: string): Promise<{ ok: boolean; message: string }> {
    const bundle = await this.getBundleForProvider('HUBTEL');
    if (!bundle.hubtelClientId || !bundle.hubtelClientSecret || !bundle.senderId) {
      return {
        ok: false,
        message:
          'Hubtel is not fully configured (needs client id, client secret, and a sender id).',
      };
    }
    const result = await hubtelService.sendSms({
      from: bundle.senderId,
      to: toPhone,
      content: 'Sheez test SMS — your Hubtel keys are working.',
      clientId: bundle.hubtelClientId,
      clientSecret: bundle.hubtelClientSecret,
    });
    const scope = bundle.managedCentrally ? 'central gateway' : "this store's own account";
    if (result.success) {
      return {
        ok: true,
        message: `Hubtel (${scope}) accepted the test SMS to ${toPhone}. Confirm the handset received it — an accepted send can still fail to deliver if the sender id isn't telco-approved.`,
      };
    }
    return { ok: false, message: result.errorMessage || 'Hubtel rejected the test SMS.' };
  },

  /**
   * Connectivity test for the tenant's BMS setup: sends a REAL test SMS through
   * the RESOLVED BMS account (own key if set, else central). Like Hubtel, an
   * accepted send isn't a guaranteed delivery — confirm the handset.
   */
  async testBmsKey(toPhone: string): Promise<{ ok: boolean; message: string }> {
    const bundle = await this.getBundleForProvider('BMS');
    if (!bundle.bmsApiKey || !bundle.senderId) {
      return {
        ok: false,
        message: 'BMS is not fully configured (needs an API key and a sender id).',
      };
    }
    const result = await bmsService.sendSms({
      apiKey: bundle.bmsApiKey,
      sender: bundle.senderId,
      to: toPhone,
      content: 'Sheez test SMS — your BMS keys are working.',
    });
    const scope = bundle.managedCentrally ? 'central gateway' : "this store's own account";
    if (result.success) {
      return {
        ok: true,
        message: `BMS (${scope}) accepted the test SMS to ${toPhone}. Confirm the handset received it.`,
      };
    }
    return { ok: false, message: result.errorMessage || 'BMS rejected the test SMS.' };
  },

  /**
   * TEST ONLY. The central SMS/Paystack configs are cached for 60s, which is right
   * in production but makes a test that flips `platform_config` mid-run read stale
   * data. Drops both caches so the next read hits Firestore.
   */
  __resetCentralCachesForTests() {
    centralSmsCache = null;
    centralWaapiCache = null;
    centralPaystackCache = null;
  },
};
