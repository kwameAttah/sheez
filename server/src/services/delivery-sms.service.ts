import { FieldValue } from 'firebase-admin/firestore';
import { DeliveryOrderStatus } from '../constants/enums.js';
import { getTenantId, getTenantRoot, getTenantPublicBaseUrl } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { billingUnits } from '../lib/message-billing.js';
import { settingsService } from './settings.service.js';
import { smsConfigService } from './sms-config.service.js';
import { smsWalletService } from './sms-wallet.service.js';
import { creditWalletService } from './credit-wallet.service.js';
import { billingContextService } from './billing-context.service.js';
import { smsTemplateService } from './sms-template.service.js';
import { smsSender } from './sms-sender.service.js';

function normalizeGhanaPhone(phone: string): string {
  const cleaned = phone.replace(/\s+/g, '');
  if (cleaned.startsWith('0') && cleaned.length === 10) {
    return '+233' + cleaned.slice(1);
  }
  if (cleaned.startsWith('233') && !cleaned.startsWith('+')) {
    return '+' + cleaned;
  }
  return cleaned;
}

// Only these two transitions notify the customer. Each maps to an editable
// order-template type (custom → built-in default); the defaults live in
// sms-template.service (DELIVERY_DISPATCHED / DELIVERY_DELIVERED).
const STATUS_TEMPLATE_TYPES: Partial<
  Record<DeliveryOrderStatus, 'DELIVERY_DISPATCHED' | 'DELIVERY_DELIVERED'>
> = {
  [DeliveryOrderStatus.DISPATCHED]: 'DELIVERY_DISPATCHED',
  [DeliveryOrderStatus.DELIVERED]: 'DELIVERY_DELIVERED',
};

export const deliverySmsService = {
  /**
   * Notify the customer by SMS that their delivery is on the way / delivered.
   *
   * Gated by the dedicated `deliveryStatusSmsEnabled` admin setting (separate
   * from order-confirmation SMS). Mirrors the order-confirmation billing path:
   * debit the SMS wallet / credits, send via Hubtel, record an `sms_messages`
   * row, and refund on send failure. Intended to be called fire-and-forget — it
   * never throws into the caller (a notification must not break a status update).
   */
  async sendStatusUpdate(
    order: {
      id: string;
      orderNumber: string;
      customerName: string | null;
      customerPhone: string | null;
      totalCents: number;
    },
    status: DeliveryOrderStatus,
    userId: string,
  ): Promise<void> {
    const templateType = STATUS_TEMPLATE_TYPES[status];
    if (!templateType || !order.customerPhone) return;

    // 1. Dedicated admin toggle (off by default).
    const settings = await settingsService.get();
    if (!(settings as { deliveryStatusSmsEnabled?: boolean }).deliveryStatusSmsEnabled) {
      return;
    }

    // 2. Messaging configured for this tenant (WhatsApp when the tenant routes
    // transactional traffic there and a number is connected, else SMS).
    const config = await smsConfigService.resolveTransactionalConfig();
    if (!config.isEnabled || !config.providerReady) {
      return;
    }

    // 3. Render the message.
    const tenantId = getTenantId();
    const storeName = settings.name || 'Sheez';
    const currencySymbol = settings.currencySymbol || 'GH₵';
    const slug = await getTenantRoot()
      .firestore.collection('tenants')
      .doc(tenantId)
      .get()
      .then((s) => (s.exists ? ((s.data() as { slug?: string }).slug ?? null) : null))
      .catch(() => null);
    const baseUrl = getTenantPublicBaseUrl();
    const trackUrl = slug
      ? `${baseUrl}/order/${slug}?track=${encodeURIComponent(order.orderNumber)}`
      : '';
    const customerName = order.customerName || 'Customer';
    const template =
      (await smsTemplateService.getByType(templateType))?.content ||
      smsTemplateService.getDefaultOrderTemplate(templateType);
    const smsText = smsTemplateService.resolveOrderVariables(template, {
      firstName: customerName.split(' ')[0],
      customerName,
      orderNumber: order.orderNumber,
      total: fromCents(order.totalCents).toFixed(2),
      itemCount: 0,
      currency: currencySymbol,
      storeName,
      trackUrl,
      paymentMethod: '',
    });

    // 4. Bill the wallet / credits (parts-based), mirroring order confirmation.
    const resellPrice = Number(config.resellPrice);
    // Channel-aware billable units: SMS segments, or 1 for a WhatsApp message.
    const parts = billingUnits(config.provider, smsText);
    const totalCost = resellPrice * parts;
    const billingModel = await billingContextService.getBillingModel(tenantId);
    const useCredits = billingModel === 'CREDIT';
    const label = `Delivery ${status} SMS: ${order.orderNumber} (${parts} parts)`;

    try {
      if (useCredits) {
        const creditCost = await creditWalletService.getFeatureCost('SMS_SEND');
        await creditWalletService.debit({
          featureType: 'SMS_SEND',
          amount: creditCost * parts,
          description: label,
          featureEntityId: order.id,
          userId,
        });
      } else {
        const wallet = await smsWalletService.getBalance();
        if (Number(wallet.balance) < totalCost) return; // insufficient — skip silently
        await smsWalletService.debit({
          amount: totalCost,
          description: label,
          userId,
        });
      }
    } catch {
      return; // can't debit — skip
    }

    // 5. Record (tenants/{id}/sms_messages), send, then refund on failure.
    const msgRef = getTenantRoot().collection('sms_messages').doc();
    await msgRef.set({
      campaignId: null,
      customerId: null,
      customerName: null,
      customerPhone: order.customerPhone,
      phone: order.customerPhone,
      message: smsText,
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
      to: normalizeGhanaPhone(order.customerPhone),
      content: smsText,
    });

    if (result.success) {
      await msgRef.set(
        {
          status: 'SENT',
          providerMessageId: result.messageId ?? null,
          sentAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
    } else {
      await msgRef.set(
        {
          status: 'FAILED',
          errorMessage: result.errorMessage ?? null,
          failedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
      try {
        if (useCredits) {
          const creditCost = await creditWalletService.getFeatureCost('SMS_SEND');
          await creditWalletService.refund({
            featureType: 'SMS_SEND',
            amount: creditCost * parts,
            description: `Refund - ${label}`,
            featureEntityId: order.id,
            userId,
          });
        } else {
          await smsWalletService.refund({
            amount: totalCost,
            description: `Refund - ${label}`,
            userId,
          });
        }
      } catch {
        // best-effort refund
      }
    }
  },
};
