import axios from 'axios';

/**
 * Minimal Resend email sender. Mirrors hubtel.service.ts: a thin provider
 * wrapper that returns a normalized { success, messageId, errorMessage }.
 * Callers pass the tenant's own decrypted API key + verified from-address
 * (from emailConfigService.getForSend()). No platform-wide key — every tenant
 * sends under their own Resend account, so sending reputation stays isolated.
 */

/** One file attached to an email — content is the raw bytes, base64-encoded by us. */
export interface EmailAttachment {
  filename: string;
  /** File bytes; sent to Resend as base64. */
  content: Buffer;
  /** Optional MIME type (e.g. 'application/pdf'). */
  contentType?: string;
}

interface SendEmailInput {
  apiKey: string;
  /** "Name <you@domain>" or "you@domain" — must be a Resend-verified sender. */
  from: string;
  /** One address or several (e.g. the customer + an admin copy). */
  to: string | string[];
  subject: string;
  html: string;
  replyTo?: string;
  /** Files to attach (e.g. a PDF receipt). */
  attachments?: EmailAttachment[];
}

interface SendEmailResult {
  success: boolean;
  messageId?: string;
  errorMessage?: string;
}

const RESEND_URL = 'https://api.resend.com/emails';

export const resendService = {
  async sendEmail(input: SendEmailInput): Promise<SendEmailResult> {
    try {
      const response = await axios.post(
        RESEND_URL,
        {
          from: input.from,
          to: Array.isArray(input.to) ? input.to : [input.to],
          subject: input.subject,
          html: input.html,
          ...(input.replyTo ? { reply_to: input.replyTo } : {}),
          ...(input.attachments && input.attachments.length
            ? {
                attachments: input.attachments.map((a) => ({
                  filename: a.filename,
                  content: a.content.toString('base64'),
                  ...(a.contentType ? { content_type: a.contentType } : {}),
                })),
              }
            : {}),
        },
        {
          headers: {
            Authorization: `Bearer ${input.apiKey}`,
            'Content-Type': 'application/json',
          },
          timeout: 15000,
        }
      );
      const data = response.data as { id?: string };
      if (data?.id) return { success: true, messageId: data.id };
      return { success: false, errorMessage: 'Resend returned no message id' };
    } catch (err) {
      let msg = 'Email send failed';
      if (axios.isAxiosError(err)) {
        msg = (err.response?.data as { message?: string })?.message || err.message;
      } else if (err instanceof Error) {
        msg = err.message;
      }
      return { success: false, errorMessage: msg };
    }
  },
};
