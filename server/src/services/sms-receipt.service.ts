import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot, getTenantId } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';
import { smsConfigService } from './sms-config.service.js';
import { smsWalletService } from './sms-wallet.service.js';
import { smsSender } from './sms-sender.service.js';
import { smsTemplateService } from './sms-template.service.js';
import { posService } from './pos.service.js';
import { billingContextService } from './billing-context.service.js';
import { creditWalletService } from './credit-wallet.service.js';
import { billingUnits } from '../lib/message-billing.js';

function smsMessages() {
  return getTenantRoot().collection('sms_messages');
}
function smsWalletRef() {
  return getTenantRoot().collection('sms_wallet').doc('wallet');
}
function smsUsageDaily() {
  return getTenantRoot().collection('sms_usage_daily');
}

function dateKey(d: Date) {
  return d.toISOString().split('T')[0].replace(/-/g, '');
}

function startOfDay() {
  const d = new Date();
  d.setHours(0, 0, 0, 0);
  return d;
}

// Build the merge-tag values for the POS SMS receipt. Splits the old
// formatReceiptSms into `items` and `totals` blocks (with the same conditional
// discount/tax/change lines) so the default POS_RECEIPT template renders
// byte-identically, while an owner can rearrange the wording around the blocks.
function buildReceiptVars(
  sale: {
    receiptNumber: string;
    createdAt: Date | string;
    items: Array<{ productName?: string; product?: { name?: string }; quantity: number; total: number }>;
    subtotal: number;
    discount: number;
    tax: number;
    total: number;
    payments?: Array<{ paymentMethod: string; amount: number; amountTendered?: number | null }>;
    paymentMethod: string;
    amountPaid: number;
    change: number;
  },
  store: { name?: string; currencySymbol?: string } | null
) {
  const storeName = store?.name || 'My Store';
  const date = new Date(sale.createdAt);
  const dateStr = date.toLocaleDateString('en-GB', {
    day: '2-digit',
    month: 'short',
    year: 'numeric',
  });
  const timeStr = date.toLocaleTimeString('en-GB', {
    hour: '2-digit',
    minute: '2-digit',
    hour12: false,
  });
  const currency = (store?.currencySymbol || 'GHS').replace('₵', 'S');

  const items = sale.items
    .map((item) => {
      const name = item.productName || item.product?.name || 'Item';
      return `${item.quantity}x ${name}  ${Number(item.total).toFixed(2)}`;
    })
    .join('\n');

  const totalsLines: string[] = [`Subtotal: ${Number(sale.subtotal).toFixed(2)}`];
  if (Number(sale.discount) > 0) totalsLines.push(`Discount: -${Number(sale.discount).toFixed(2)}`);
  if (Number(sale.tax) > 0) totalsLines.push(`Tax: ${Number(sale.tax).toFixed(2)}`);
  totalsLines.push(`TOTAL: ${currency} ${Number(sale.total).toFixed(2)}`);
  if (sale.payments && sale.payments.length > 0) {
    for (const p of sale.payments) {
      const amount = Number(p.amount).toFixed(2);
      if (
        p.paymentMethod === 'CASH' &&
        p.amountTendered != null &&
        Number(p.amountTendered) > Number(p.amount)
      ) {
        totalsLines.push(`Paid: ${p.paymentMethod} ${Number(p.amountTendered).toFixed(2)}`);
      } else {
        totalsLines.push(`Paid: ${p.paymentMethod} ${amount}`);
      }
    }
  } else {
    totalsLines.push(`Paid: ${sale.paymentMethod} ${Number(sale.amountPaid).toFixed(2)}`);
  }
  if (Number(sale.change) > 0) totalsLines.push(`Change: ${Number(sale.change).toFixed(2)}`);

  return {
    storeName,
    receiptNumber: sale.receiptNumber,
    date: `${dateStr} ${timeStr}`,
    currency,
    total: Number(sale.total).toFixed(2),
    items,
    totals: totalsLines.join('\n'),
  };
}

function normalizeGhanaPhone(phone: string): string {
  let cleaned = phone.replace(/\s+/g, '');
  if (cleaned.startsWith('0') && cleaned.length === 10) return '+233' + cleaned.slice(1);
  if (cleaned.startsWith('233') && !cleaned.startsWith('+')) return '+' + cleaned;
  return cleaned;
}

export const smsReceiptService = {
  async sendReceipt(input: { saleId: string; phone: string; userId: string }) {
    // Channel-aware: WhatsApp when the tenant routes transactional traffic there
    // and a number is connected; otherwise the normal SMS bundle.
    const config = await smsConfigService.resolveTransactionalConfig();
    if (!config.isEnabled) {
      throw new AppError(400, 'Messaging is not enabled. Please enable it in settings.');
    }
    if (!config.providerReady || !config.senderId) {
      throw new AppError(400, 'Messaging credentials are not configured.');
    }

    const { sale, store } = await posService.getReceipt(input.saleId);
    const rv = buildReceiptVars(sale, store);
    const template =
      (await smsTemplateService.getByType('POS_RECEIPT'))?.content ||
      smsTemplateService.getDefaultOrderTemplate('POS_RECEIPT');
    const smsText = smsTemplateService.resolveOrderVariables(template, {
      firstName: '',
      customerName: '',
      orderNumber: '',
      itemCount: 0,
      trackUrl: '',
      paymentMethod: '',
      storeName: rv.storeName,
      currency: rv.currency,
      total: rv.total,
      receiptNumber: rv.receiptNumber,
      receiptDate: rv.date,
      items: rv.items,
      totals: rv.totals,
    });

    const resellPrice = config.resellPrice;
    // Channel-aware billable units: SMS segments, or 1 for a WhatsApp message.
    const parts = billingUnits(config.provider, smsText);
    const totalCost = resellPrice * parts;

    const wallet = await smsWalletService.getBalance();
    if (wallet.balance < totalCost) {
      throw new AppError(400, 'Insufficient SMS wallet balance. Please top up.');
    }

    const tenantId = getTenantId();
    const billingModel = await billingContextService.getBillingModel(tenantId);
    const useCredits = billingModel === 'CREDIT';

    if (useCredits) {
      const creditCost = await creditWalletService.getFeatureCost('SMS_SEND');
      const totalCreditCost = creditCost * parts;
      await creditWalletService.debit({
        featureType: 'SMS_SEND',
        amount: totalCreditCost,
        description: `SMS Receipt: ${sale.receiptNumber} (${parts} parts)`,
        featureEntityId: sale.id,
        userId: input.userId,
      });
    } else {
      await smsWalletService.debit({
        amount: totalCost,
        description: `SMS Receipt: ${sale.receiptNumber} (${parts} parts)`,
        userId: input.userId,
      });
    }

    const messageRef = smsMessages().doc();
    await messageRef.set({
      campaignId: null,
      customerId: null,
      phone: input.phone,
      message: smsText,
      status: 'QUEUED',
      provider: config.provider,
      providerMessageId: null,
      providerCostCents: null,
      chargedAmountCents: toCents(totalCost),
      messageParts: parts,
      sentAt: null,
      deliveredAt: null,
      failedAt: null,
      errorMessage: null,
      createdAt: FieldValue.serverTimestamp(),
    });

    const result = await smsSender.send(config, {
      to: normalizeGhanaPhone(input.phone),
      content: smsText,
    });

    if (result.success) {
      await messageRef.update({
        status: 'SENT',
        providerMessageId: result.messageId ?? null,
        sentAt: FieldValue.serverTimestamp(),
      });

      // Bump wallet message count.
      await smsWalletRef().update({
        totalMessages: FieldValue.increment(1),
        updatedAt: FieldValue.serverTimestamp(),
      });

      // Daily usage stats.
      const today = startOfDay();
      const usageRef = smsUsageDaily().doc(dateKey(today));
      await usageRef.firestore.runTransaction(async (t) => {
        const snap = await t.get(usageRef);
        if (snap.exists) {
          t.update(usageRef, {
            messagesSent: FieldValue.increment(1),
            totalCostCents: FieldValue.increment(toCents(totalCost)),
            updatedAt: FieldValue.serverTimestamp(),
          });
        } else {
          t.set(usageRef, {
            date: Timestamp.fromDate(today),
            dateKey: dateKey(today),
            messagesSent: 1,
            messagesFailed: 0,
            totalCostCents: toCents(totalCost),
            createdAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
          });
        }
      });
    } else {
      await messageRef.update({
        status: 'FAILED',
        errorMessage: result.errorMessage ?? null,
        failedAt: FieldValue.serverTimestamp(),
      });

      if (useCredits) {
        const creditCost = await creditWalletService.getFeatureCost('SMS_SEND');
        const totalCreditCost = creditCost * parts;
        await creditWalletService.refund({
          featureType: 'SMS_SEND',
          amount: totalCreditCost,
          description: `Refund - SMS Receipt failed: ${sale.receiptNumber} (${parts} parts)`,
          featureEntityId: sale.id,
          userId: input.userId,
        });
      } else {
        await smsWalletService.refund({
          amount: totalCost,
          description: `Refund - SMS Receipt failed: ${sale.receiptNumber} (${parts} parts)`,
          userId: input.userId,
        });
      }
      throw new AppError(400, result.errorMessage || 'SMS delivery failed');
    }

    return { success: true, messageId: result.messageId };
  },
};

// Helper unused outside this module; kept for future symmetry.
void fromCents;
