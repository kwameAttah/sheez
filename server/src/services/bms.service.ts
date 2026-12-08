import axios from 'axios';
import { toLocalGhanaMsisdn } from '../lib/phone.js';

// BMS Africa runs on the mNotify API. Base host + `/api` prefix; the API key is
// passed as a `?key=` query param (no client id/secret pair like Hubtel).
const BMS_BASE_URL = 'https://api.mnotify.com/api';

interface SendSmsInput {
  apiKey: string;
  sender: string;
  to: string;
  content: string;
}

interface SendSmsResult {
  success: boolean;
  messageId?: string;
  status?: string;
  errorMessage?: string;
}

/** BMS "success" — status "success" and/or the numeric code "2000". */
function isBmsOk(data: any): boolean {
  return data?.status === 'success' || String(data?.code) === '2000';
}

export const bmsService = {
  // Same shape as hubtelService.sendSms so the dispatcher can treat them
  // interchangeably. POST https://api.mnotify.com/api/sms/quick?key=<API_KEY>.
  async sendSms(input: SendSmsInput): Promise<SendSmsResult> {
    try {
      const response = await axios.post(
        `${BMS_BASE_URL}/sms/quick`,
        {
          recipient: [toLocalGhanaMsisdn(input.to)],
          sender: input.sender,
          message: input.content,
          is_schedule: false,
          schedule_date: '',
        },
        {
          params: { key: input.apiKey },
          headers: { 'Content-Type': 'application/json' },
          timeout: 30000,
        }
      );

      const data = response.data ?? {};
      const ok = isBmsOk(data);

      return {
        success: ok,
        // `summary._id` is the campaign/message id used for delivery status.
        messageId: data.summary?._id ? String(data.summary._id) : undefined,
        status: data.status ? String(data.status) : data.code !== undefined ? String(data.code) : undefined,
        errorMessage: ok ? undefined : data.message || `BMS returned ${data.code ?? data.status}`,
      };
    } catch (error: any) {
      // Include the HTTP status. mNotify answers a bad key with a bare 401 and
      // no `message`, which axios renders as "Request failed with status code
      // 401" — a string that tells whoever reads the log nothing about which of
      // the key, the sender or the payload was refused.
      const status = error.response?.status;
      const body = error.response?.data;
      const detail =
        body?.message ||
        (typeof body === 'string' && body.trim() ? body.trim().slice(0, 200) : null);
      const errMsg =
        detail ||
        (status ? `mNotify rejected the request (HTTP ${status})` : null) ||
        error.message ||
        'Failed to send SMS via BMS';
      return { success: false, errorMessage: errMsg };
    }
  },

  // Side-effect-free credential probe (GET /balance/sms). A valid key returns a
  // success envelope; an invalid one errors. Never throws.
  async checkBalance(
    apiKey: string
  ): Promise<{ success: boolean; balance?: number; errorMessage?: string }> {
    try {
      const response = await axios.get(`${BMS_BASE_URL}/balance/sms`, {
        params: { key: apiKey },
        timeout: 15000,
      });
      const data = response.data ?? {};
      const ok = isBmsOk(data);
      const balance = Number(data.balance ?? data.sms_balance ?? data.summary?.balance);
      return {
        success: ok,
        balance: Number.isFinite(balance) ? balance : undefined,
        errorMessage: ok ? undefined : data.message || 'BMS balance check failed',
      };
    } catch (error: any) {
      return {
        success: false,
        errorMessage: error.response?.data?.message || error.message,
      };
    }
  },

  // Delivery status for a previously-sent message. mNotify keys the report on the
  // CAMPAIGN id — the `summary._id` we stored at send — via GET /campaign/{id},
  // NOT /status/{id} (which wants a per-report id we never receive). The per-
  // recipient outcome lives in `report[].status` ("DELIVERED"/"SUBMITTED"/
  // "FAILED"/...); the top-level `status` is only the API envelope ("success").
  // We send one recipient per campaign, so the first report row is this message.
  async checkDeliveryStatus(messageId: string, apiKey: string) {
    try {
      const response = await axios.get(
        `${BMS_BASE_URL}/campaign/${encodeURIComponent(messageId)}`,
        {
          params: { key: apiKey },
          timeout: 15000,
        }
      );
      const data = response.data ?? {};
      const report = Array.isArray(data.report) ? data.report : [];
      return {
        success: true,
        status: report[0]?.status,
        data,
      };
    } catch (error: any) {
      return { success: false, errorMessage: error.message };
    }
  },
};
