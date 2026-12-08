import { FieldValue } from 'firebase-admin/firestore';
import { getTenantId, getTenantRoot, getTenantSlug, getTenantPublicBaseUrl } from '../lib/tenant-context.js';
import { toCents } from '../lib/money.js';
import { billingUnits } from '../lib/message-billing.js';
import { formatDeliveryDates } from '../lib/private-batch.util.js';
import { settingsService } from './settings.service.js';
import { smsConfigService } from './sms-config.service.js';
import { smsTemplateService } from './sms-template.service.js';
import { privateOrderConfigService } from './private-order-config.service.js';
import { billingContextService } from './billing-context.service.js';
import { creditWalletService } from './credit-wallet.service.js';
import { smsWalletService } from './sms-wallet.service.js';
import { smsSender } from './sms-sender.service.js';

/**
 * SMS notifications for private (link-only) pre-orders. Same pipeline as the
 * public storefront's sendOrderConfirmationSms (settings gate → template →
 * wallet/credit billing → sms_messages record → Hubtel → refund on failure),
 * but with the private templates, the delivery date, and a tracking link that
 * points back into the private page: /p/{slug}/{token}?track={code}.
 */

const SYSTEM_USER = 'PUBLIC';

interface PrivateOrderForSms {
  id: string;
  orderNumber: string;
  total: unknown;
  items: Array<{ quantity?: number }>;
  deliveryDate: string | null;
  customer?: { name?: string | null; phone?: string | null } | null;
}

function normalizeGhanaPhone(phone: string): string {
  const cleaned = phone.replace(/\s+/g, '');
  if (cleaned.startsWith('0') && cleaned.length === 10) return '+233' + cleaned.slice(1);
  if (cleaned.startsWith('233') && !cleaned.startsWith('+')) return '+' + cleaned;
  return cleaned;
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
  // Webhook contexts may carry an empty slug — read it off the tenant doc.
  const tenantId = getTenantId();
  return getTenantRoot()
    .firestore.collection('tenants')
    .doc(tenantId)
    .get()
    .then((s) => (s.exists ? ((s.data() as { slug?: string }).slug ?? null) : null))
    .catch(() => null);
}

async function sendTemplatedSms(
  order: PrivateOrderForSms,
  linkToken: string,
  templateType: 'PRIVATE_ORDER_PAY_LATER' | 'PRIVATE_ORDER_PAID' | 'PRIVATE_ORDER_CANCELLED',
  extras: { paymentLabel: string; refundAmount?: string }
) {
  const phone = order.customer?.phone?.trim();
  if (!phone || phone.startsWith('guest:')) return;

  const settings = await settingsService.get();

  // Pre-order notification toggle — the tenant's on/off switch for link-only
  // pre-order SMS (independent of the public storefront's orderSmsEnabled).
  const poConfig = await privateOrderConfigService.get();
  if (!poConfig.notifications.sms.enabled) return;

  const config = await smsConfigService.resolveTransactionalConfig();
  if (!config.isEnabled || !config.providerReady) return;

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

  // Message: the per-type customization (Settings → Customer notifications, the
  // sms_templates doc) wins, else the built-in default. The old
  // poConfig.notifications.sms.template precedence is retired — pre-order messages
  // now live in the same per-type editor as every other notification (a one-off
  // migration seeds any existing custom message into the PRIVATE_ORDER_* docs).
  const customTemplate = await smsTemplateService.getByType(templateType);
  const templateContent =
    customTemplate?.content || smsTemplateService.getDefaultOrderTemplate(templateType);

  const smsText = smsTemplateService.resolveOrderVariables(templateContent, {
    firstName: customerName.split(' ')[0],
    customerName,
    orderNumber: order.orderNumber,
    total,
    itemCount,
    currency: currencySymbol,
    storeName,
    trackUrl,
    paymentMethod: extras.paymentLabel,
    deliveryDate: formatDeliveryDate(order.deliveryDate),
    refundAmount: extras.refundAmount,
  });

  await dispatchBilledSms({ phone, text: smsText, entityId: order.id, label: order.orderNumber, config });
}

/**
 * The shared billed-send tail: bill per SMS part (credits or SMS wallet) →
 * sms_messages record → Hubtel → refund the billing on send failure. One call
 * = one billed message, whether it confirms a single order or a whole batch.
 */
async function dispatchBilledSms(input: {
  phone: string;
  text: string;
  /** Entity the billing is attributed to (order id / first order of a batch). */
  entityId: string;
  /** Human label for wallet statements (order number or batch description). */
  label: string;
  config: Awaited<ReturnType<typeof smsConfigService.resolveTransactionalConfig>>;
}) {
  const { phone, text, entityId, label, config } = input;
  const tenantId = getTenantId();
  const resellPrice = Number(config.resellPrice);
  const parts = billingUnits(config.provider, text);
  const totalCost = resellPrice * parts;
  const useCredits = (await billingContextService.getBillingModel(tenantId)) === 'CREDIT';

  try {
    if (useCredits) {
      const creditCost = await creditWalletService.getFeatureCost('SMS_SEND');
      await creditWalletService.debit({
        featureType: 'SMS_SEND',
        amount: creditCost * parts,
        description: `Private order SMS: ${label} (${parts} parts)`,
        featureEntityId: entityId,
        userId: SYSTEM_USER,
      });
    } else {
      const wallet = await smsWalletService.getBalance();
      if (Number(wallet.balance) < totalCost) return; // Insufficient balance, skip silently
      await smsWalletService.debit({
        amount: totalCost,
        description: `Private order SMS: ${label} (${parts} parts)`,
        userId: SYSTEM_USER,
      });
    }
  } catch {
    return; // Can't debit, skip SMS
  }

  const msgRef = getTenantRoot().collection('sms_messages').doc();
  await msgRef.set({
    campaignId: null,
    customerId: null,
    customerName: null,
    customerPhone: phone,
    phone,
    message: text,
    status: 'QUEUED',
    provider: config.provider,
    providerMessageId: null,
    chargedAmountCents: toCents(totalCost),
    messageParts: parts,
    sentAt: null,
    deliveredAt: null,
    failedAt: null,
    errorMessage: null,
    createdAt: FieldValue.serverTimestamp(),
  });

  const result = await smsSender.send(config, {
    to: normalizeGhanaPhone(phone),
    content: text,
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

  // Refund on failure (parts-based amount)
  try {
    if (useCredits) {
      const creditCost = await creditWalletService.getFeatureCost('SMS_SEND');
      await creditWalletService.refund({
        featureType: 'SMS_SEND',
        amount: creditCost * parts,
        description: `Refund - Private order SMS failed: ${label} (${parts} parts)`,
        featureEntityId: entityId,
        userId: SYSTEM_USER,
      });
    } else {
      await smsWalletService.refund({
        amount: totalCost,
        description: `Refund - Private order SMS failed: ${label} (${parts} parts)`,
        userId: SYSTEM_USER,
      });
    }
  } catch {
    // Best-effort refund
  }
}

export const privateOrderSmsService = {
  /**
   * ONE summary confirmation for a multi-day checkout: lists the booked days,
   * carries the first order's tracking link (its tracking page cross-links the
   * customer's other orders), bills exactly one message. Deliberately skips the
   * tenant's singular custom confirmation message (it's authored around
   * {{delivery_date}}); admins can customize the batch templates instead.
   */
  async sendBatchConfirmation(
    orders: PrivateOrderForSms[],
    linkToken: string,
    kind: 'PAY_LATER' | 'PAID'
  ) {
    const first = orders[0];
    if (!first) return;
    const phone = first.customer?.phone?.trim();
    if (!phone || phone.startsWith('guest:')) return;

    const settings = await settingsService.get();
    const poConfig = await privateOrderConfigService.get();
    if (!poConfig.notifications.sms.enabled) return;

    const config = await smsConfigService.resolveTransactionalConfig();
    if (!config.isEnabled || !config.providerReady) return;

    const customerName = first.customer?.name || 'Customer';
    const currencySymbol = settings.currencySymbol || 'GH₵';
    const itemCount = orders.reduce(
      (sum, o) => sum + o.items.reduce((s, i) => s + (i.quantity || 1), 0),
      0
    );
    const grandTotal = orders
      .reduce((sum, o) => sum + Math.round(Number(o.total) * 100), 0);

    const slug = await resolveSlug();
    const baseUrl = getTenantPublicBaseUrl();
    const trackCode = first.orderNumber.replace('#', '');
    const trackUrl = slug
      ? `${baseUrl}/p/${slug}/${linkToken}?track=${encodeURIComponent(trackCode)}`
      : '';

    const templateType =
      kind === 'PAID' ? ('PRIVATE_ORDER_BATCH_PAID' as const) : ('PRIVATE_ORDER_BATCH_PAY_LATER' as const);
    const customTemplate = await smsTemplateService.getByType(templateType);
    const templateContent =
      customTemplate?.content || smsTemplateService.getDefaultOrderTemplate(templateType);

    const dates = orders.map((o) => o.deliveryDate).filter((d): d is string => !!d);
    const smsText = smsTemplateService.resolveOrderVariables(templateContent, {
      firstName: customerName.split(' ')[0],
      customerName,
      orderNumber: first.orderNumber,
      total: (grandTotal / 100).toFixed(2),
      itemCount,
      currency: currencySymbol,
      storeName: settings.name || 'Sheez',
      trackUrl,
      paymentMethod: kind === 'PAID' ? 'Online Payment' : 'Pay Later',
      deliveryDate: formatDeliveryDate(first.deliveryDate),
      deliveryDates: formatDeliveryDates(dates),
      dayCount: orders.length,
    });

    await dispatchBilledSms({
      phone,
      text: smsText,
      entityId: first.id,
      label: `batch ${first.orderNumber} +${orders.length - 1}`,
      config,
    });
  },

  /** Confirmation with the tracking code + link (pay-later at create; paid after verify/webhook). */
  async sendConfirmation(
    order: PrivateOrderForSms,
    linkToken: string,
    kind: 'PAY_LATER' | 'PAID'
  ) {
    await sendTemplatedSms(
      order,
      linkToken,
      kind === 'PAID' ? 'PRIVATE_ORDER_PAID' : 'PRIVATE_ORDER_PAY_LATER',
      { paymentLabel: kind === 'PAID' ? 'Online Payment' : 'Pay Later' }
    );
  },

  /** Cancellation notice, stating the refund amount granted by the policy. */
  async sendCancellation(order: PrivateOrderForSms, linkToken: string, refundAmount: number) {
    await sendTemplatedSms(order, linkToken, 'PRIVATE_ORDER_CANCELLED', {
      paymentLabel: '',
      refundAmount: refundAmount.toFixed(2),
    });
  },
};
