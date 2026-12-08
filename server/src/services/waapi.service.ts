import axios from 'axios';
import { toWaapiChatId } from '../lib/phone.js';

// waapi.app — an UNOFFICIAL WhatsApp gateway (whatsapp-web.js style). One waapi
// account (Bearer token, platform-owned) holds many "instances"; each instance is
// one connected WhatsApp number (one tenant). Auth is a single Bearer token; the
// instance is addressed by id in the path.
const WAAPI_BASE_URL = 'https://waapi.app/api/v1';

interface SendMessageInput {
  apiToken: string;
  instanceId: string;
  to: string; // raw phone; normalized to a chatId here
  content: string;
}

// Same shape as hubtelService / bmsService so the dispatcher treats them
// interchangeably (see sms-sender.service.ts).
interface SendSmsResult {
  success: boolean;
  messageId?: string;
  status?: string;
  errorMessage?: string;
}

function authHeaders(apiToken: string) {
  // waapi (Laravel) wants Accept: application/json — without it, auth failures can
  // come back as an HTML redirect instead of a clean JSON 401.
  return {
    Authorization: `Bearer ${apiToken}`,
    'Content-Type': 'application/json',
    Accept: 'application/json',
  };
}

/**
 * waapi wraps most responses as `{ status, data: {...} }`. The sent-message id
 * lives at `data.data.message.id._serialized` (whatsapp-web.js serialized id) but
 * has moved between shapes across versions, so pull it defensively — it's what
 * the ack webhook matches on.
 */
function extractMessageId(body: any): string | undefined {
  const d = body?.data ?? body ?? {};
  const candidates = [
    d?.data?.message?.id?._serialized,
    d?.message?.id?._serialized,
    d?.data?.messageId,
    d?.messageId,
    d?.id?._serialized,
    d?.id,
  ];
  const found = candidates.find((c) => typeof c === 'string' && c.length > 0);
  return found ? String(found) : undefined;
}

/**
 * Pull the QR image from waapi's QR response. The real shape (confirmed from a live
 * call) is `{ qrCode: { data: { qr, qr_code } }, status }`, where `qr_code` is a
 * `data:image/png;base64,…` URI (what we render) and `qr` is the raw whatsapp-web.js
 * string. Prefer the PNG data-URI; fall back defensively.
 */
function pickQr(body: any): string | null {
  const candidates = [
    body?.qrCode?.data?.qr_code,
    body?.data?.qrCode?.data?.qr_code,
    body?.qrCode?.qr_code,
    body?.data?.qr_code,
    body?.qr_code,
    body?.qrCode?.data?.qr,
    body?.qrCode?.qrCode,
    body?.data?.qrCode,
    body?.qr,
  ];
  const found = candidates.find((c) => typeof c === 'string' && c.length > 0);
  return found ? String(found) : null;
}

/** waapi "success" — envelope status "success". */
function isWaapiOk(body: any): boolean {
  const s = String(body?.status ?? body?.data?.status ?? '').toLowerCase();
  return s === 'success' || body?.success === true;
}

/**
 * POST one client action and fold the answer into the shared SendSmsResult.
 * waapi answers input errors with HTTP 200 and `status: "error"` in the body, so
 * the HTTP status alone never means the message went.
 */
async function postAction(
  apiToken: string,
  instanceId: string,
  action: string,
  payload: Record<string, unknown>,
  timeout = 30000,
): Promise<SendSmsResult> {
  try {
    const response = await axios.post(
      `${WAAPI_BASE_URL}/instances/${encodeURIComponent(instanceId)}/client/action/${action}`,
      payload,
      { headers: authHeaders(apiToken), timeout },
    );
    const body = response.data ?? {};
    const inner = String(body?.data?.status ?? '').toLowerCase();
    const ok = isWaapiOk(body) && inner !== 'error';
    return {
      success: ok,
      messageId: extractMessageId(body),
      status: String(body?.status ?? ''),
      errorMessage: ok
        ? undefined
        : body?.data?.message || body?.message || 'waapi rejected the message',
    };
  } catch (error: any) {
    const errMsg =
      error.response?.data?.message ||
      error.response?.data?.error ||
      error.message ||
      'Failed to send WhatsApp message via waapi';
    return { success: false, errorMessage: errMsg };
  }
}

export const waapiService = {
  /**
   * Send a WhatsApp text message through the instance. Returns the shared
   * SendSmsResult so it is a drop-in at the dispatcher. `messageId` (the serialized
   * WhatsApp id) is what the `message.ack` webhook later matches to advance the row
   * to DELIVERED/READ. 409 = instance not ready (number not connected).
   */
  async sendMessage(input: SendMessageInput): Promise<SendSmsResult> {
    return this.sendToChat({
      apiToken: input.apiToken,
      instanceId: input.instanceId,
      chatId: toWaapiChatId(input.to),
      message: input.content,
    });
  },

  /**
   * Send a text to an explicit WhatsApp chat id (`233…@c.us`, or a `…@lid`
   * privacy alias that has no phone number to normalize). The inbox replies with
   * this so an answer goes back to exactly the chat the message came from.
   */
  async sendToChat(input: {
    apiToken: string;
    instanceId: string;
    chatId: string;
    message: string;
  }): Promise<SendSmsResult> {
    return postAction(input.apiToken, input.instanceId, 'send-message', {
      chatId: input.chatId,
      message: input.message,
    });
  },

  /**
   * Send a file (image, document, audio) to a chat, with an optional caption.
   * The bytes travel as base64, so `mediaName` is required — waapi derives the
   * type the recipient sees from its extension.
   */
  async sendMedia(input: {
    apiToken: string;
    instanceId: string;
    chatId: string;
    mediaBase64: string;
    mediaName: string;
    caption?: string;
    asDocument?: boolean;
  }): Promise<SendSmsResult> {
    return postAction(input.apiToken, input.instanceId, 'send-media', {
      chatId: input.chatId,
      mediaBase64: input.mediaBase64,
      mediaName: input.mediaName,
      ...(input.caption ? { mediaCaption: input.caption } : {}),
      ...(input.asDocument ? { asDocument: true } : {}),
    }, 60000);
  },

  /**
   * Point this instance's webhook at [url] for [events]. waapi signs nothing, so
   * the URL itself carries the secret (see waapi-webhooks.routes.ts). Replaces
   * whatever webhook was set in the waapi dashboard.
   */
  async setWebhook(
    apiToken: string,
    instanceId: string,
    url: string,
    events: string[],
  ): Promise<{ success: boolean; status: number; errorMessage?: string }> {
    try {
      const response = await axios.put(
        `${WAAPI_BASE_URL}/instances/${encodeURIComponent(instanceId)}`,
        { webhook: { url, events } },
        { headers: authHeaders(apiToken), timeout: 20000, validateStatus: () => true },
      );
      const body = response.data ?? {};
      const ok = response.status < 400 && String(body?.status ?? 'success').toLowerCase() !== 'error';
      return {
        success: ok,
        status: response.status,
        errorMessage: ok ? undefined : body?.message || body?.error || `HTTP ${response.status}`,
      };
    } catch (error: any) {
      return { success: false, status: 0, errorMessage: error.message || 'Could not reach waapi' };
    }
  },

  /**
   * Create a new instance (one connected number). POST /instances. Returns the
   * numeric/string instance id to persist on the tenant. Costs the platform the
   * flat monthly fee, so only SYSTEM_ADMIN triggers this.
   */
  async createInstance(
    apiToken: string,
    name = 'Sheez',
  ): Promise<{ success: boolean; instanceId?: string; errorMessage?: string }> {
    try {
      const response = await axios.post(
        `${WAAPI_BASE_URL}/instances`,
        { name },
        { headers: authHeaders(apiToken), timeout: 20000, validateStatus: () => true },
      );
      const body = response.data ?? {};
      if (response.status >= 400) {
        return {
          success: false,
          errorMessage: `waapi ${response.status}: ${body?.message || body?.error || 'create instance failed'}`,
        };
      }
      const id =
        body?.instance?.id ??
        body?.data?.instance?.id ??
        body?.data?.id ??
        body?.id;
      if (id === undefined || id === null) {
        return { success: false, errorMessage: 'waapi did not return an instance id' };
      }
      return { success: true, instanceId: String(id) };
    } catch (error: any) {
      return {
        success: false,
        errorMessage: error.response?.data?.message || error.message || 'Failed to create waapi instance',
      };
    }
  },

  /**
   * Side-effect-free token probe: GET /instances lists the account's instances.
   * Used by the "Test token" button — it proves the Bearer token authenticates
   * WITHOUT creating a (billable) instance, and distinguishes a bad token (this
   * fails) from an account that simply can't create instances (this succeeds but
   * createInstance fails).
   */
  async listInstances(
    apiToken: string,
  ): Promise<{
    success: boolean;
    status: number;
    count?: number;
    instances?: Array<{ id: string; name?: string; status?: string }>;
    errorMessage?: string;
  }> {
    try {
      const response = await axios.get(`${WAAPI_BASE_URL}/instances`, {
        headers: authHeaders(apiToken),
        timeout: 15000,
        validateStatus: () => true,
      });
      const body = response.data ?? {};
      if (response.status >= 400) {
        return {
          success: false,
          status: response.status,
          errorMessage: body?.message || body?.error || `HTTP ${response.status}`,
        };
      }
      const raw = Array.isArray(body?.instances)
        ? body.instances
        : Array.isArray(body?.data)
          ? body.data
          : Array.isArray(body?.data?.instances)
            ? body.data.instances
            : [];
      const instances = raw
        .map((it: any) => {
          const id = it?.id ?? it?.instanceId ?? it?.instance?.id;
          return id == null
            ? null
            : { id: String(id), name: it?.name, status: it?.status ?? it?.instance?.status };
        })
        .filter(Boolean) as Array<{ id: string; name?: string; status?: string }>;
      return { success: true, status: response.status, count: instances.length, instances };
    } catch (error: any) {
      return {
        success: false,
        status: 0,
        errorMessage: error.message || 'Could not reach waapi',
      };
    }
  },

  /**
   * Fetch the pairing QR for connecting a number. Returns a data-URI / base64 PNG
   * (or raw string) the client renders for the shop owner to scan. Empty when the
   * instance is already connected.
   */
  async getQr(
    apiToken: string,
    instanceId: string,
  ): Promise<{ success: boolean; qr?: string | null; status?: number; errorMessage?: string }> {
    try {
      const response = await axios.get(
        `${WAAPI_BASE_URL}/instances/${encodeURIComponent(instanceId)}/client/qr`,
        { headers: authHeaders(apiToken), timeout: 20000, validateStatus: () => true },
      );
      const body = response.data ?? {};
      if (response.status >= 400) {
        return {
          success: false,
          status: response.status,
          errorMessage: body?.message || body?.error || `HTTP ${response.status}`,
        };
      }
      const qr = pickQr(body);
      console.log(`[waapi] getQr HTTP ${response.status} qr=${qr ? 'present' : 'empty'}`);
      return { success: true, status: response.status, qr };
    } catch (error: any) {
      return {
        success: false,
        errorMessage: error.response?.data?.message || error.message || 'Failed to fetch waapi QR',
      };
    }
  },

  /**
   * Reboot the instance client. On an unpaired instance this (re)starts the
   * whatsapp-web.js client so it generates a fresh pairing QR — the fix for a
   * 409 "instance not ready" when fetching the QR of an idle/adopted instance.
   */
  async reboot(
    apiToken: string,
    instanceId: string,
  ): Promise<{ success: boolean; status: number; errorMessage?: string }> {
    try {
      const response = await axios.post(
        `${WAAPI_BASE_URL}/instances/${encodeURIComponent(instanceId)}/client/action/reboot`,
        {},
        { headers: authHeaders(apiToken), timeout: 20000, validateStatus: () => true },
      );
      console.log(
        `[waapi] reboot HTTP ${response.status} body=${JSON.stringify(response.data ?? {}).slice(0, 300)}`,
      );
      return {
        success: response.status < 400,
        status: response.status,
        errorMessage:
          response.status >= 400
            ? response.data?.message || response.data?.error || `HTTP ${response.status}`
            : undefined,
      };
    } catch (error: any) {
      return { success: false, status: 0, errorMessage: error.message };
    }
  },

  /**
   * Instance connection status. waapi reports a client status such as "ready" /
   * "qr" / "loading" / "disconnected"; we map "ready"/"authenticated" -> CONNECTED,
   * everything else -> DISCONNECTED. Also returns the connected number when known.
   */
  async getStatus(
    apiToken: string,
    instanceId: string,
  ): Promise<{
    success: boolean;
    connected?: boolean;
    rawStatus?: string;
    phone?: string | null;
    errorMessage?: string;
  }> {
    try {
      const response = await axios.get(
        `${WAAPI_BASE_URL}/instances/${encodeURIComponent(instanceId)}/client/status`,
        { headers: authHeaders(apiToken), timeout: 15000, validateStatus: () => true },
      );
      const body = response.data ?? {};
      if (response.status >= 400) {
        return { success: false, errorMessage: body?.message || `HTTP ${response.status}` };
      }
      // Real shape: { clientStatus: { instanceStatus: 'qr'|'ready'|..., data }, status }.
      // `status`/`clientStatus.status` is only the envelope ("success") — the live
      // client state is `clientStatus.instanceStatus`.
      const cs = body?.clientStatus ?? body?.data ?? {};
      const raw = String(
        cs?.instanceStatus ?? body?.instanceStatus ?? cs?.status ?? '',
      ).toLowerCase();
      const connected =
        raw === 'ready' || raw === 'authenticated' || raw === 'connected' || raw === 'paired';
      const info = cs?.data ?? {};
      const phone =
        info?.me?.user ?? info?.phone ?? info?.wid?.user ?? info?.wid ?? null;
      console.log(`[waapi] getStatus HTTP ${response.status} instanceStatus=${raw}`);
      return { success: true, connected, rawStatus: raw, phone: phone ? String(phone) : null };
    } catch (error: any) {
      return {
        success: false,
        errorMessage: error.response?.data?.message || error.message || 'Failed to fetch waapi status',
      };
    }
  },

  /** Disconnect (log out) the connected number so a different one can be paired. */
  async logout(
    apiToken: string,
    instanceId: string,
  ): Promise<{ success: boolean; errorMessage?: string }> {
    try {
      await axios.post(
        `${WAAPI_BASE_URL}/instances/${encodeURIComponent(instanceId)}/client/action/logout`,
        {},
        { headers: authHeaders(apiToken), timeout: 15000 },
      );
      return { success: true };
    } catch (error: any) {
      return {
        success: false,
        errorMessage: error.response?.data?.message || error.message || 'Failed to log out waapi instance',
      };
    }
  },

  /**
   * Whether a number is registered on WhatsApp. Used by the anti-ban guard to skip
   * non-WhatsApp numbers before a campaign send (bouncing sends hurt reputation).
   * Returns `undefined` on a probe failure so callers can choose to send anyway
   * rather than silently dropping a real recipient.
   */
  async isRegistered(
    apiToken: string,
    instanceId: string,
    to: string,
  ): Promise<boolean | undefined> {
    try {
      const response = await axios.post(
        `${WAAPI_BASE_URL}/instances/${encodeURIComponent(instanceId)}/client/action/is-registered-user`,
        { contactId: toWaapiChatId(to) },
        { headers: authHeaders(apiToken), timeout: 15000 },
      );
      const body = response.data ?? {};
      const d = body?.data ?? body ?? {};
      const val = d?.isRegistered ?? d?.registered ?? d?.exists ?? d?.result;
      if (typeof val === 'boolean') return val;
      if (typeof val === 'string') return val.toLowerCase() === 'true';
      return undefined;
    } catch {
      return undefined;
    }
  },
};
