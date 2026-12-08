import { FieldValue } from 'firebase-admin/firestore';
import { getTenantId, getTenantRoot, getTenantSlug, getTenantPublicBaseUrl } from '../lib/tenant-context.js';
import { settingsService } from './settings.service.js';
import { smsTemplateService } from './sms-template.service.js';
import { chargeService } from './charge.service.js';
import { privateOrderConfigService } from './private-order-config.service.js';
import { emailConfigService } from './email-config.service.js';
import { resendService } from './resend.service.js';
import { customerService } from './customer.service.js';

/**
 * Email notifications for private (link-only) pre-orders — the email sibling of
 * private-order-sms.service.ts. Same pipeline (settings gate → template →
 * wallet billing → email_messages record → Resend → refund on failure), but
 * over the tenant's own Resend credentials (email-config.service.ts, entered in
 * the System Console). Metered through chargeService at the tenant's
 * configurable per-email cost — non-blocking: an unfunded/short wallet still
 * sends, it just isn't charged. Gated on the Pre-Orders "Send email
 * confirmation" toggle + the customer having an email.
 */

const SYSTEM_USER = 'PUBLIC';

interface PrivateOrderForEmail {
  id: string;
  orderNumber: string;
  total: unknown;
  items: Array<{ quantity?: number }>;
  deliveryDate: string | null;
  customer?: { id?: string | null; name?: string | null } | null;
}

/** '2026-07-10' → 'Fri, 10 Jul 2026' (falls back to the raw string). */
function formatDeliveryDate(date: string | null): string {
  if (!date) return '';
  const parsed = new Date(`${date}T00:00:00Z`);
  if (Number.isNaN(parsed.getTime())) return date;
  return parsed.toLocaleDateString('en-GB', {
    weekday: 'short',
    day: 'numeric',
    month: 'short',
    year: 'numeric',
    timeZone: 'UTC',
  });
}

async function resolveSlug(): Promise<string | null> {
  const ctxSlug = (() => {
    try {
      return getTenantSlug();
    } catch {
      return null;
    }
  })();
  if (ctxSlug) return ctxSlug;
  const tenantId = getTenantId();
  return getTenantRoot()
    .firestore.collection('tenants')
    .doc(tenantId)
    .get()
    .then((s) => (s.exists ? ((s.data() as { slug?: string }).slug ?? null) : null))
    .catch(() => null);
}

function escapeHtml(s: string): string {
  return s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}

/** A custom (plain-text) template becomes simple HTML, newlines → <br>. */
function customToHtml(text: string): string {
  return `<div style="font-size:15px;line-height:1.55;color:#3d3d3d">${escapeHtml(text).replace(/\n/g, '<br>')}</div>`;
}

interface EmailVars {
  customerName: string;
  orderNumber: string;
  total: string;
  itemCount: number;
  currency: string;
  storeName: string;
  trackUrl: string;
  paymentLabel: string;
  deliveryDate: string;
  refundAmount?: string;
}

/** The built-in branded HTML used when the tenant hasn't set a custom message. */
function defaultHtml(v: EmailVars, kind: 'CONFIRM' | 'CANCEL'): string {
  const track = v.trackUrl
    ? `<div style="margin:24px 0"><a href="${v.trackUrl}" style="display:inline-block;background:#e04818;color:#fff;text-decoration:none;padding:12px 22px;border-radius:10px;font-weight:600">Track your order</a></div>`
    : '';
  const lead =
    kind === 'CANCEL'
      ? `Your pre-order <strong>${escapeHtml(v.orderNumber)}</strong>${v.deliveryDate ? ` for ${escapeHtml(v.deliveryDate)}` : ''} has been cancelled.` +
        (v.refundAmount ? ` A refund of ${escapeHtml(v.currency)} ${escapeHtml(v.refundAmount)} is on its way.` : '')
      : `Your pre-order <strong>${escapeHtml(v.orderNumber)}</strong> is confirmed${v.deliveryDate ? ` for <strong>${escapeHtml(v.deliveryDate)}</strong>` : ''}.`;
  const summary =
    kind === 'CANCEL'
      ? ''
      : `<p style="margin:8px 0;color:#6d6d6d">${v.itemCount} item(s) · ${escapeHtml(v.currency)} ${escapeHtml(v.total)}${v.paymentLabel ? ` · ${escapeHtml(v.paymentLabel)}` : ''}</p>`;
  return `
  <div style="max-width:520px;margin:0 auto;font-family:-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif;padding:8px">
    <h2 style="color:#3d3d3d;margin:0 0 6px">${escapeHtml(v.storeName)}</h2>
    <p style="font-size:15px;line-height:1.55;color:#3d3d3d;margin:12px 0">Hi ${escapeHtml(v.customerName.split(' ')[0] || 'there')},</p>
    <p style="font-size:15px;line-height:1.55;color:#3d3d3d;margin:12px 0">${lead}</p>
    ${summary}
    ${track}
    <p style="font-size:12px;color:#9a9a9a;margin-top:24px">You're receiving this because you placed a pre-order with ${escapeHtml(v.storeName)}.</p>
  </div>`;
}

async function sendTemplatedEmail(
  order: PrivateOrderForEmail,
  linkToken: string,
  templateType: 'PRIVATE_ORDER_PAY_LATER' | 'PRIVATE_ORDER_PAID' | 'PRIVATE_ORDER_CANCELLED',
  extras: { paymentLabel: string; refundAmount?: string }
) {
  // Resolve the customer's email (stored on the customer record, not the order).
  const customerId = order.customer?.id;
  if (!customerId) return;
  const customer = await customerService.getById(customerId).catch(() => null);
  const email = (customer as { email?: string | null } | null)?.email?.trim();
  if (!email) return;

  // Pre-order email toggle (Settings → Customer notifications).
  const poConfig = await privateOrderConfigService.get();
  if (!poConfig.notifications.email.enabled) return;

  // Needs the tenant's Resend credentials (System Console).
  const emailCfg = await emailConfigService.getForSend();
  if (
    !emailCfg.hasCredentials ||
    !emailCfg.apiKey ||
    !emailCfg.fromEmail ||
    (emailCfg.provider ?? '').toUpperCase() !== 'RESEND'
  ) {
    return;
  }

  const settings = await settingsService.get();
  const customerName = order.customer?.name || 'Customer';
  const storeName = settings.name || 'Sheez';
  const currencySymbol = settings.currencySymbol || 'GH₵';
  const itemCount = order.items.reduce((sum, i) => sum + (i.quantity || 1), 0);
  const total = Number(order.total).toFixed(2);

  const slug = await resolveSlug();
  const baseUrl = getTenantPublicBaseUrl();
  const trackCode = order.orderNumber.replace('#', '');
  const trackUrl = slug
    ? `${baseUrl}/p/${slug}/${linkToken}?track=${encodeURIComponent(trackCode)}`
    : '';

  const vars: EmailVars = {
    customerName,
    orderNumber: order.orderNumber,
    total,
    itemCount,
    currency: currencySymbol,
    storeName,
    trackUrl,
    paymentLabel: extras.paymentLabel,
    deliveryDate: formatDeliveryDate(order.deliveryDate),
    refundAmount: extras.refundAmount,
  };

  const isCancel = templateType === 'PRIVATE_ORDER_CANCELLED';
  // Custom message wins for confirmations (shares the SMS {{variables}}); the
  // built-in branded HTML is the fallback.
  const configTemplate = isCancel ? null : poConfig.notifications.email.template;
  const html =
    configTemplate && configTemplate.trim()
      ? customToHtml(
          smsTemplateService.resolveOrderVariables(configTemplate, {
            firstName: customerName.split(' ')[0],
            customerName,
            orderNumber: order.orderNumber,
            total,
            itemCount,
            currency: currencySymbol,
            storeName,
            trackUrl,
            paymentMethod: extras.paymentLabel,
            deliveryDate: vars.deliveryDate,
            refundAmount: extras.refundAmount,
          })
        )
      : defaultHtml(vars, isCancel ? 'CANCEL' : 'CONFIRM');
  const subject = isCancel
    ? `Pre-order ${order.orderNumber} cancelled — ${storeName}`
    : `Pre-order ${order.orderNumber} confirmed${vars.deliveryDate ? ` for ${vars.deliveryDate}` : ''} — ${storeName}`;

  await dispatchBilledEmail({
    email,
    subject,
    html,
    entityId: order.id,
    label: order.orderNumber,
    emailCfg,
  });
}

/**
 * The shared billed-send tail: meter one email from the messaging wallet →
 * email_messages record → Resend → refund on failure. One call = one billed
 * email, whether it confirms a single order or a whole multi-day batch.
 */
async function dispatchBilledEmail(input: {
  email: string;
  subject: string;
  html: string;
  entityId: string;
  label: string;
  emailCfg: Awaited<ReturnType<typeof emailConfigService.getForSend>>;
}) {
  const { email, subject, html, entityId, label, emailCfg } = input;

  // Meter one email through chargeService. Email is a NON-BLOCKING channel:
  // an unfunded or short wallet no longer skips the send — the customer still
  // gets their confirmation, it just isn't charged. (Behaviour change from the
  // old inline debit, which silently dropped the email when short.)
  const charge = await chargeService.charge({
    channel: 'EMAIL',
    quantity: 1,
    description: `Pre-order email: ${label}`,
    userId: SYSTEM_USER,
    entityId,
  });

  const msgRef = getTenantRoot().collection('email_messages').doc();
  await msgRef.set({
    orderId: entityId,
    to: email,
    subject,
    status: 'QUEUED',
    provider: 'RESEND',
    providerMessageId: null,
    chargedAmountCents: charge.amountCents,
    sentAt: null,
    failedAt: null,
    errorMessage: null,
    createdAt: FieldValue.serverTimestamp(),
  });

  const from = emailCfg.fromName
    ? `${emailCfg.fromName} <${emailCfg.fromEmail}>`
    : emailCfg.fromEmail;

  const result = await resendService.sendEmail({
    apiKey: emailCfg.apiKey!,
    from,
    to: email,
    subject,
    html,
  });

  if (result.success) {
    await msgRef.set(
      {
        status: 'SENT',
        providerMessageId: result.messageId ?? null,
        sentAt: FieldValue.serverTimestamp(),
      },
      { merge: true }
    );
    return;
  }

  await msgRef.set(
    {
      status: 'FAILED',
      errorMessage: result.errorMessage ?? null,
      failedAt: FieldValue.serverTimestamp(),
    },
    { merge: true }
  );

  // Refund the wallet on failure (only if the send was actually charged).
  if (charge.charged) {
    await chargeService.refundCharge({
      channel: 'EMAIL',
      amountCents: charge.amountCents,
      description: `Refund - Pre-order email failed: ${label}`,
      userId: SYSTEM_USER,
      walletKey: charge.walletKey,
    });
  }
}

export const privateOrderEmailService = {
  /**
   * ONE summary email for a multi-day checkout: a row per booked day, one
   * Track button (first order's link — its tracking page cross-links the
   * rest), one metered email.
   */
  async sendBatchConfirmation(
    orders: PrivateOrderForEmail[],
    linkToken: string,
    kind: 'PAY_LATER' | 'PAID'
  ) {
    const first = orders[0];
    if (!first) return;
    const customerId = first.customer?.id;
    if (!customerId) return;
    const customer = await customerService.getById(customerId).catch(() => null);
    const email = (customer as { email?: string | null } | null)?.email?.trim();
    if (!email) return;

    const poConfig = await privateOrderConfigService.get();
    if (!poConfig.notifications.email.enabled) return;

    const emailCfg = await emailConfigService.getForSend();
    if (
      !emailCfg.hasCredentials ||
      !emailCfg.apiKey ||
      !emailCfg.fromEmail ||
      (emailCfg.provider ?? '').toUpperCase() !== 'RESEND'
    ) {
      return;
    }

    const settings = await settingsService.get();
    const customerName = first.customer?.name || 'Customer';
    const storeName = settings.name || 'Sheez';
    const currencySymbol = settings.currencySymbol || 'GH₵';
    const grandTotalCents = orders.reduce(
      (sum, o) => sum + Math.round(Number(o.total) * 100),
      0
    );

    const slug = await resolveSlug();
    const baseUrl = getTenantPublicBaseUrl();
    const trackCode = first.orderNumber.replace('#', '');
    const trackUrl = slug
      ? `${baseUrl}/p/${slug}/${linkToken}?track=${encodeURIComponent(trackCode)}`
      : '';

    const dayRows = orders
      .map(
        (o) =>
          `<tr><td style="padding:6px 0;color:#3d3d3d">${escapeHtml(formatDeliveryDate(o.deliveryDate))}</td>` +
          `<td style="padding:6px 0;color:#9a9a9a">${escapeHtml(o.orderNumber)}</td>` +
          `<td style="padding:6px 0;color:#3d3d3d;text-align:right">${escapeHtml(currencySymbol)} ${Number(o.total).toFixed(2)}</td></tr>`
      )
      .join('');
    const track = trackUrl
      ? `<div style="margin:24px 0"><a href="${trackUrl}" style="display:inline-block;background:#e04818;color:#fff;text-decoration:none;padding:12px 22px;border-radius:10px;font-weight:600">Track your orders</a></div>`
      : '';
    const html = `
  <div style="max-width:520px;margin:0 auto;font-family:-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif;padding:8px">
    <h2 style="color:#3d3d3d;margin:0 0 6px">${escapeHtml(storeName)}</h2>
    <p style="font-size:15px;line-height:1.55;color:#3d3d3d;margin:12px 0">Hi ${escapeHtml(customerName.split(' ')[0] || 'there')},</p>
    <p style="font-size:15px;line-height:1.55;color:#3d3d3d;margin:12px 0">Your <strong>${orders.length} pre-orders</strong> are confirmed${kind === 'PAID' ? ' and paid' : ' (pay later)'}.</p>
    <table style="width:100%;border-collapse:collapse;font-size:14px">${dayRows}</table>
    <p style="margin:10px 0;font-weight:600;color:#3d3d3d">Total: ${escapeHtml(currencySymbol)} ${(grandTotalCents / 100).toFixed(2)}</p>
    ${track}
    <p style="font-size:12px;color:#9a9a9a;margin-top:24px">You're receiving this because you placed a pre-order with ${escapeHtml(storeName)}.</p>
  </div>`;

    const subject = `${orders.length} pre-orders confirmed — ${storeName}`;
    await dispatchBilledEmail({
      email,
      subject,
      html,
      entityId: first.id,
      label: `batch ${first.orderNumber} +${orders.length - 1}`,
      emailCfg,
    });
  },

  /** Order confirmation (pay-later at create; paid after verify/webhook). */
  async sendConfirmation(
    order: PrivateOrderForEmail,
    linkToken: string,
    kind: 'PAY_LATER' | 'PAID'
  ) {
    await sendTemplatedEmail(
      order,
      linkToken,
      kind === 'PAID' ? 'PRIVATE_ORDER_PAID' : 'PRIVATE_ORDER_PAY_LATER',
      { paymentLabel: kind === 'PAID' ? 'Online Payment' : 'Pay Later' }
    );
  },

  /** Cancellation notice, stating the refund amount granted by the policy. */
  async sendCancellation(order: PrivateOrderForEmail, linkToken: string, refundAmount: number) {
    await sendTemplatedEmail(order, linkToken, 'PRIVATE_ORDER_CANCELLED', {
      paymentLabel: '',
      refundAmount: refundAmount.toFixed(2),
    });
  },
};
