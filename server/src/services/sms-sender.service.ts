import { hubtelService } from './hubtel.service.js';
import { bmsService } from './bms.service.js';
import { waapiService } from './waapi.service.js';
import { SmsProvider } from '../constants/enums.js';

/**
 * The resolved credentials for a single send, produced by BOTH resolvers:
 * `smsConfigService.getRaw()` (tenant-scoped) and
 * `platformConfigService.getSmsConfigRaw()` (central test). The dispatcher reads
 * only the fields the chosen provider needs; the rest may be null.
 */
export interface SmsProviderBundle {
  provider: string;
  senderId: string | null;
  hubtelClientId: string | null;
  hubtelClientSecret: string | null;
  bmsApiKey: string | null;
  // WhatsApp (waapi) — the platform-owned Bearer token and this tenant's instance
  // id. Null for SMS bundles; the dispatcher reads them only for provider WHATSAPP.
  waapiApiToken?: string | null;
  waapiInstanceId?: string | null;
}

export interface SendSmsResult {
  success: boolean;
  messageId?: string;
  status?: string;
  errorMessage?: string;
}

export type DeliveryOutcome = 'DELIVERED' | 'FAILED' | 'PENDING' | 'UNKNOWN';

type StatusResult = {
  success: boolean;
  status?: unknown;
  data?: any;
  errorMessage?: string;
};

/**
 * Map a provider delivery-status token to an outcome. Both Hubtel (GET
 * /v1/messages/{id}) and BMS/mNotify (campaign report) return a short STRING —
 * "Delivered", "Undeliverable", "Submitted", "Failed", "Rejected", "Expired" —
 * so we match on substrings; a few paths also surface numeric codes.
 *
 * Order matters: the failure words are tested BEFORE "deliver" because
 * "undeliverable"/"undelivered" both contain the substring "deliver" and must
 * NOT be read as a delivery.
 */
function normalizeDeliveryStatusText(status: unknown): DeliveryOutcome {
  const s = String(status ?? '').trim().toLowerCase();
  if (!s) return 'PENDING';
  // Numeric codes (Hubtel DLR / legacy): 1 = delivered, negative or >=2 = failed,
  // 0 = submitted/pending.
  if (/^-?\d+$/.test(s)) {
    const n = Number(s);
    if (n === 1) return 'DELIVERED';
    if (n < 0 || n >= 2) return 'FAILED';
    return 'PENDING';
  }
  if (
    s.includes('undeliver') ||
    s.includes('fail') ||
    s.includes('reject') ||
    s.includes('expire') ||
    s.includes('invalid')
  ) {
    return 'FAILED';
  }
  if (s.includes('deliver')) return 'DELIVERED';
  return 'PENDING'; // submitted / sent / queued / pending — re-check next run
}

export const smsSender = {
  /**
   * Send one message through the bundle's active provider. Returns the shared
   * SendSmsResult shape so it is a drop-in for the old direct `hubtelService`
   * call at every site (the caller's billing/row/refund logic is unchanged).
   */
  async send(
    bundle: SmsProviderBundle,
    msg: { to: string; content: string }
  ): Promise<SendSmsResult> {
    if (bundle.provider === SmsProvider.WHATSAPP) {
      return waapiService.sendMessage({
        apiToken: bundle.waapiApiToken ?? '',
        instanceId: bundle.waapiInstanceId ?? '',
        to: msg.to,
        content: msg.content,
      });
    }
    if (bundle.provider === SmsProvider.BMS) {
      return bmsService.sendSms({
        apiKey: bundle.bmsApiKey ?? '',
        sender: bundle.senderId ?? '',
        to: msg.to,
        content: msg.content,
      });
    }
    // Default / HUBTEL.
    return hubtelService.sendSms({
      from: bundle.senderId ?? '',
      to: msg.to,
      content: msg.content,
      clientId: bundle.hubtelClientId ?? '',
      clientSecret: bundle.hubtelClientSecret ?? '',
    });
  },

  /**
   * Delivery status for a previously-sent message, keyed on the provider that
   * ACTUALLY sent it (persisted on the message row). `UNKNOWN` = the status call
   * itself failed — treat as still-pending and try again later.
   */
  async checkDeliveryStatus(
    provider: string,
    messageId: string,
    bundle: SmsProviderBundle
  ): Promise<{ outcome: DeliveryOutcome; errorMessage?: string }> {
    // WhatsApp has no poll-status endpoint — delivery/read arrive via the waapi
    // `message.ack` webhook. Never poll it; treat as still-pending (the campaign
    // poller also excludes WHATSAPP rows entirely).
    if (provider === SmsProvider.WHATSAPP) {
      return { outcome: 'PENDING' };
    }
    if (provider === SmsProvider.BMS) {
      const r = (await bmsService.checkDeliveryStatus(
        messageId,
        bundle.bmsApiKey ?? ''
      )) as StatusResult;
      if (!r.success) return { outcome: 'UNKNOWN', errorMessage: r.errorMessage };
      const outcome = normalizeDeliveryStatusText(r.status);
      return outcome === 'FAILED'
        ? { outcome, errorMessage: 'Delivery failed' }
        : { outcome };
    }

    const r = (await hubtelService.checkDeliveryStatus(
      messageId,
      bundle.hubtelClientId ?? '',
      bundle.hubtelClientSecret ?? ''
    )) as StatusResult;
    if (!r.success) return { outcome: 'UNKNOWN', errorMessage: r.errorMessage };
    // Hubtel's status is a STRING ("Delivered", "Undeliverable", "Submitted", ...),
    // not a numeric code — normalise it the same way as BMS.
    const outcome = normalizeDeliveryStatusText(r.status);
    return outcome === 'FAILED'
      ? { outcome, errorMessage: r.data?.statusMessage || r.data?.StatusMessage || 'Delivery failed' }
      : { outcome };
  },
};
