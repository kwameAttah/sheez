import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { encrypt, decrypt, maskSecret } from '../lib/encryption.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { resendService } from './resend.service.js';

// STORAGE-ONLY for now: nothing on the platform sends email yet (all customer
// notifications are SMS). This service holds a tenant's email-provider
// credentials — entered by platform staff via the System Console — encrypted
// and ready for the day an email-sending feature ships. Mirror of
// sms-config.service.ts conventions: absent field = keep, empty string =
// clear, secrets stored encrypted and returned masked.

const CONFIG_DOC = 'config';

interface EmailConfigDoc {
  provider: string | null; // e.g. SENDGRID | MAILGUN | RESEND | SMTP | OTHER
  apiKey: string | null; // encrypted
  fromEmail: string | null;
  fromName: string | null;
  // Per-tenant cost of one email, billed from the messaging wallet (like SMS).
  // Null = fall back to DEFAULT_EMAIL_COST. Set by platform staff.
  emailCost: number | null;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

/** Wallet cost of one email when the tenant hasn't set a custom price. */
const DEFAULT_EMAIL_COST = 0.05;

const DEFAULT_CONFIG: Omit<EmailConfigDoc, 'createdAt' | 'updatedAt'> = {
  provider: null,
  apiKey: null,
  fromEmail: null,
  fromName: null,
  emailCost: null,
};

function configRef() {
  return getTenantRoot().collection('email_config').doc(CONFIG_DOC);
}

async function ensureTenantConfig(): Promise<EmailConfigDoc> {
  const ref = configRef();
  const doc = await ref.get();
  if (!doc.exists) {
    const now = FieldValue.serverTimestamp();
    await ref.set({ ...DEFAULT_CONFIG, createdAt: now, updatedAt: now });
    return (await ref.get()).data() as EmailConfigDoc;
  }
  return doc.data() as EmailConfigDoc;
}

export const emailConfigService = {
  async get() {
    const config = await ensureTenantConfig();
    return {
      provider: config.provider,
      apiKey: config.apiKey ? maskSecret(decrypt(config.apiKey)) : null,
      fromEmail: config.fromEmail,
      fromName: config.fromName,
      emailCost: config.emailCost ?? DEFAULT_EMAIL_COST,
      hasCredentials: !!(config.provider && config.apiKey && config.fromEmail),
      updatedAt: config.updatedAt?.toDate?.() ?? null,
    };
  },

  /**
   * Config for actually SENDING — the API key is DECRYPTED (never leaves the
   * server). Mirrors smsConfigService.getRaw(). Use only server-side.
   */
  async getForSend() {
    const config = await ensureTenantConfig();
    return {
      provider: config.provider,
      apiKey: config.apiKey ? decrypt(config.apiKey) : null,
      fromEmail: config.fromEmail,
      fromName: config.fromName,
      emailCost: config.emailCost ?? DEFAULT_EMAIL_COST,
      hasCredentials: !!(config.provider && config.apiKey && config.fromEmail),
    };
  },

  async update(input: {
    provider?: string;
    apiKey?: string;
    fromEmail?: string;
    fromName?: string;
    emailCost?: number;
  }) {
    await ensureTenantConfig();
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.provider !== undefined) patch.provider = input.provider.trim() || null;
    if (input.apiKey !== undefined) {
      patch.apiKey = input.apiKey ? encrypt(input.apiKey.trim()) : null;
    }
    if (input.fromEmail !== undefined) patch.fromEmail = input.fromEmail.trim() || null;
    if (input.fromName !== undefined) patch.fromName = input.fromName.trim() || null;
    if (input.emailCost !== undefined) {
      if (!Number.isFinite(input.emailCost) || input.emailCost < 0) {
        throw new Error('emailCost must be a non-negative number');
      }
      patch.emailCost = input.emailCost;
    }
    await configRef().update(patch);
    return this.get();
  },

  /**
   * Connectivity test: sends a REAL test email to `toEmail` through the stored
   * provider credentials. Returns { ok, message } and never throws for a
   * provider failure. Only Resend is wired as a sender today.
   */
  async testEmail(toEmail: string): Promise<{ ok: boolean; message: string }> {
    const cfg = await this.getForSend();
    if (!cfg.provider || !cfg.apiKey || !cfg.fromEmail) {
      return {
        ok: false,
        message: 'Email is not fully configured (needs a provider, API key, and from-email).',
      };
    }
    if (cfg.provider.toUpperCase() !== 'RESEND') {
      return {
        ok: false,
        message: `Test send is only wired for Resend so far (saved provider is ${cfg.provider}).`,
      };
    }
    const from = cfg.fromName ? `${cfg.fromName} <${cfg.fromEmail}>` : cfg.fromEmail;
    const result = await resendService.sendEmail({
      apiKey: cfg.apiKey,
      from,
      to: toEmail,
      subject: 'Sheez test email',
      html:
        '<p>Your Resend email credentials are working. This is a test from the ' +
        'Sheez System Console.</p>',
    });
    if (result.success) {
      return {
        ok: true,
        message: `Resend accepted the test email to ${toEmail}. Check the inbox to confirm delivery.`,
      };
    }
    return { ok: false, message: result.errorMessage || 'Resend rejected the test email.' };
  },
};
