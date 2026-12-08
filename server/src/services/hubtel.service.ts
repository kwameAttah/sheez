import axios from 'axios';
import { toHubtelMsisdn } from '../lib/phone.js';

const HUBTEL_BASE_URL = 'https://smsc.hubtel.com/v1/messages/send';

interface SendSmsInput {
  from: string;
  to: string;
  content: string;
  clientId: string;
  clientSecret: string;
}

interface SendSmsResult {
  success: boolean;
  messageId?: string;
  status?: string;
  errorMessage?: string;
}

export const hubtelService = {
  async sendSms(input: SendSmsInput): Promise<SendSmsResult> {
    try {
      // Hubtel uses Basic Auth with clientId:clientSecret
      const auth = Buffer.from(`${input.clientId}:${input.clientSecret}`).toString('base64');

      const response = await axios.get(HUBTEL_BASE_URL, {
        params: {
          clientid: input.clientId,
          clientsecret: input.clientSecret,
          from: input.from,
          // Normalize to Hubtel's expected MSISDN (233XXXXXXXXX, no '+').
          to: toHubtelMsisdn(input.to),
          content: input.content,
        },
        headers: {
          Authorization: `Basic ${auth}`,
        },
        timeout: 30000,
      });

      const data = response.data;

      return {
        success: data.status === 0,
        messageId: data.messageId || data.MessageId,
        status: String(data.status ?? data.Status),
        errorMessage: data.status !== 0 ? (data.message || data.Message || `Hubtel returned status ${data.status}`) : undefined,
      };
    } catch (error: any) {
      const errMsg = error.response?.data?.message
        || error.response?.data?.Message
        || error.message
        || 'Failed to send SMS via Hubtel';

      return {
        success: false,
        errorMessage: errMsg,
      };
    }
  },

  async checkDeliveryStatus(messageId: string, clientId: string, clientSecret: string) {
    try {
      const auth = Buffer.from(`${clientId}:${clientSecret}`).toString('base64');

      const response = await axios.get(
        `https://smsc.hubtel.com/v1/messages/${messageId}`,
        {
          headers: { Authorization: `Basic ${auth}` },
          timeout: 15000,
        }
      );

      // Hubtel returns the message object either flat or wrapped in `Data`.
      // `Status` is a STRING here ("Delivered", "Undeliverable", "Submitted", ...).
      const body = response.data?.Data ?? response.data?.data ?? response.data ?? {};
      return {
        success: true,
        status: body.Status ?? body.status,
        data: body,
      };
    } catch (error: any) {
      return {
        success: false,
        errorMessage: error.message,
      };
    }
  },
};
