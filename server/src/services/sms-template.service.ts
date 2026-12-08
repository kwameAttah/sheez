import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { SmsTemplateType } from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { AppError } from '../middleware/errorHandler.js';
import { smsAuditService } from './sms-audit.service.js';

type OrderTemplateType =
  | 'ORDER_CASH'
  | 'ORDER_PAID'
  | 'PRIVATE_ORDER_PAY_LATER'
  | 'PRIVATE_ORDER_PAID'
  | 'PRIVATE_ORDER_CANCELLED'
  | 'PRIVATE_ORDER_BATCH_PAY_LATER'
  | 'PRIVATE_ORDER_BATCH_PAID'
  | 'GIFT'
  | 'POS_RECEIPT'
  | 'DELIVERY_DISPATCHED'
  | 'DELIVERY_DELIVERED';

const DEFAULT_ORDER_TEMPLATES: Record<OrderTemplateType, string> = {
  ORDER_CASH: [
    'Hi {{first_name}}!',
    'Order {{order_number}} confirmed!',
    'Pay on delivery.',
    '{{item_count}} item(s) - {{currency}} {{total}}',
    'Track: {{track_url}}',
  ].join('\n'),
  ORDER_PAID: [
    'Hi {{first_name}}!',
    'Order {{order_number}} confirmed!',
    'Payment received.',
    '{{item_count}} item(s) - {{currency}} {{total}}',
    'Track: {{track_url}}',
  ].join('\n'),
  PRIVATE_ORDER_PAY_LATER: [
    'Hi {{first_name}}!',
    'Pre-order {{order_number}} confirmed for {{delivery_date}}.',
    '{{item_count}} item(s) - {{currency}} {{total}} (pay later)',
    'Tracking code: {{order_number}}',
    'Track: {{track_url}}',
  ].join('\n'),
  PRIVATE_ORDER_PAID: [
    'Hi {{first_name}}!',
    'Pre-order {{order_number}} confirmed for {{delivery_date}}.',
    'Payment received. {{item_count}} item(s) - {{currency}} {{total}}',
    'Tracking code: {{order_number}}',
    'Track: {{track_url}}',
  ].join('\n'),
  PRIVATE_ORDER_CANCELLED: [
    'Hi {{first_name}},',
    'Your pre-order {{order_number}} for {{delivery_date}} has been cancelled.',
    'Refund: {{currency}} {{refund_amount}}.',
    '{{store_name}}',
  ].join('\n'),
  // One summary message per multi-day checkout (each day is its own order, but
  // the customer gets a single confirmation to keep SMS costs down).
  PRIVATE_ORDER_BATCH_PAY_LATER: [
    'Hi {{first_name}}!',
    '{{day_count}} pre-orders confirmed for {{delivery_dates}}.',
    '{{item_count}} item(s) - {{currency}} {{total}} (pay later)',
    'Track: {{track_url}}',
  ].join('\n'),
  PRIVATE_ORDER_BATCH_PAID: [
    'Hi {{first_name}}!',
    '{{day_count}} pre-orders confirmed for {{delivery_dates}}.',
    'Payment received. {{item_count}} item(s) - {{currency}} {{total}}',
    'Track: {{track_url}}',
  ].join('\n'),
  // Gift order — texts the BUYER (the sender). {{recipient_name}} is who it's for.
  GIFT: [
    'Hi {{first_name}}!',
    'Your gift order {{order_number}} is confirmed.',
    '{{item_count}} item(s) - {{currency}} {{total}}',
    "We'll deliver it to {{recipient_name}}.",
    'Track: {{track_url}}',
  ].join('\n'),
  // POS SMS receipt. {{items}} is the itemised block, {{totals}} the
  // subtotal/discount/tax/TOTAL/paid/change block — both computed server-side so
  // conditional lines (discount/tax/change only when > 0) render exactly as the
  // old formatReceiptSms did.
  POS_RECEIPT: [
    '{{store_name}}',
    'Receipt: {{receipt_number}}',
    '{{date}}',
    '---------',
    '{{items}}',
    '---------',
    '{{totals}}',
    '---------',
    'Thank you!',
  ].join('\n'),
  DELIVERY_DISPATCHED: [
    'Hi {{first_name}}!',
    'Your order {{order_number}} is on the way.',
    'Track: {{track_url}}',
  ].join('\n'),
  DELIVERY_DELIVERED: [
    'Hi {{first_name}}!',
    'Your order {{order_number}} has been delivered.',
    'Thank you for shopping with {{store_name}}!',
  ].join('\n'),
};

const ORDER_TEMPLATE_NAMES: Record<OrderTemplateType, string> = {
  ORDER_CASH: 'Order Confirmation - Pay on Delivery',
  ORDER_PAID: 'Order Confirmation - Pay Now',
  PRIVATE_ORDER_PAY_LATER: 'Private Pre-order Confirmation - Pay Later',
  PRIVATE_ORDER_PAID: 'Private Pre-order Confirmation - Paid',
  PRIVATE_ORDER_CANCELLED: 'Private Pre-order Cancelled',
  PRIVATE_ORDER_BATCH_PAY_LATER: 'Private Pre-order Multi-day Confirmation - Pay Later',
  PRIVATE_ORDER_BATCH_PAID: 'Private Pre-order Multi-day Confirmation - Paid',
  GIFT: 'Gift Order Confirmation',
  POS_RECEIPT: 'POS SMS Receipt',
  DELIVERY_DISPATCHED: 'Delivery - On the way',
  DELIVERY_DELIVERED: 'Delivery - Delivered',
};

interface TemplateDoc {
  name: string;
  nameLower: string;
  content: string;
  category: string | null;
  type: SmsTemplateType | OrderTemplateType;
  isSystem: boolean;
  isActive: boolean;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

function templates() {
  return getTenantRoot().collection('sms_templates');
}

function toDto(id: string, data: TemplateDoc) {
  return {
    id,
    name: data.name,
    content: data.content,
    category: data.category,
    type: data.type,
    isSystem: data.isSystem,
    isActive: data.isActive,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
  };
}

async function findByName(name: string) {
  const snap = await templates().where('nameLower', '==', name.toLowerCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

async function findByType(type: string) {
  const snap = await templates()
    .where('type', '==', type)
    .where('isActive', '==', true)
    .limit(1)
    .get();
  return snap.empty ? null : snap.docs[0];
}

export const smsTemplateService = {
  async list() {
    const snap = await templates()
      .where('isActive', '==', true)
      .where('type', '==', 'MARKETING' as SmsTemplateType)
      .orderBy('createdAt', 'desc')
      .get();
    return snap.docs.map((d) => toDto(d.id, d.data() as TemplateDoc));
  },

  async getById(id: string) {
    const doc = await templates().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Template not found');
    return toDto(doc.id, doc.data() as TemplateDoc);
  },

  async getByType(type: OrderTemplateType) {
    const doc = await findByType(type);
    if (!doc) return null;
    return toDto(doc.id, doc.data() as TemplateDoc);
  },

  async getOrderTemplates() {
    const types = Object.keys(DEFAULT_ORDER_TEMPLATES) as OrderTemplateType[];
    const docs = await Promise.all(types.map((t) => this.getByType(t)));
    const result = {} as Record<
      OrderTemplateType,
      {
        template: Awaited<ReturnType<typeof smsTemplateService.getByType>>;
        content: string;
        defaultContent: string;
        isCustomized: boolean;
      }
    >;
    types.forEach((type, i) => {
      result[type] = {
        template: docs[i],
        content: docs[i]?.content || DEFAULT_ORDER_TEMPLATES[type],
        defaultContent: DEFAULT_ORDER_TEMPLATES[type],
        isCustomized: !!docs[i],
      };
    });
    return result;
  },

  async upsertOrderTemplate(
    type: OrderTemplateType,
    content: string,
    userId: string,
    ipAddress?: string
  ) {
    const existing = await templates().where('type', '==', type).limit(1).get();
    if (!existing.empty) {
      const ref = existing.docs[0].ref;
      await ref.update({ content, isActive: true, updatedAt: FieldValue.serverTimestamp() });
      const after = await ref.get();
      await smsAuditService.log({
        action: 'TEMPLATE_UPDATED',
        entityType: 'SmsTemplate',
        entityId: ref.id,
        details: { type, action: 'order_template_updated' },
        userId,
        ipAddress,
      });
      return toDto(ref.id, after.data() as TemplateDoc);
    }
    const ref = templates().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      name: ORDER_TEMPLATE_NAMES[type],
      nameLower: ORDER_TEMPLATE_NAMES[type].toLowerCase(),
      content,
      category: 'Order Notification',
      type,
      isSystem: true,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });
    const after = await ref.get();
    await smsAuditService.log({
      action: 'TEMPLATE_CREATED',
      entityType: 'SmsTemplate',
      entityId: ref.id,
      details: { type, action: 'order_template_created' },
      userId,
      ipAddress,
    });
    return toDto(ref.id, after.data() as TemplateDoc);
  },

  /**
   * Reset an order template to its built-in default by deactivating the custom
   * doc. `findByType` only returns active docs, so the send path then falls back
   * to the default; re-saving reactivates it (upsert finds by type regardless of
   * isActive).
   */
  async deactivateOrderTemplate(type: OrderTemplateType, userId: string, ipAddress?: string) {
    const existing = await templates().where('type', '==', type).limit(1).get();
    if (!existing.empty) {
      await existing.docs[0].ref.update({
        isActive: false,
        updatedAt: FieldValue.serverTimestamp(),
      });
      await smsAuditService.log({
        action: 'TEMPLATE_UPDATED',
        entityType: 'SmsTemplate',
        entityId: existing.docs[0].id,
        details: { type, action: 'order_template_reset' },
        userId,
        ipAddress,
      });
    }
    return { message: 'Reset to default', type };
  },

  getDefaultOrderTemplate(type: OrderTemplateType) {
    return DEFAULT_ORDER_TEMPLATES[type];
  },

  resolveOrderVariables(
    content: string,
    vars: {
      firstName: string;
      customerName: string;
      orderNumber: string;
      total: string;
      itemCount: number;
      currency: string;
      storeName: string;
      trackUrl: string;
      paymentMethod: string;
      // Private pre-order extras (no-ops for the classic order templates).
      deliveryDate?: string;
      refundAmount?: string;
      // Multi-day batch extras.
      deliveryDates?: string;
      dayCount?: number;
      // Gift (texts the buyer; recipient is who it's for).
      recipientName?: string;
      // POS SMS receipt — the item + totals blocks are computed by the receipt
      // service so conditional lines render exactly as before.
      receiptNumber?: string;
      receiptDate?: string;
      items?: string;
      totals?: string;
    }
  ) {
    return content
      .replace(/\{\{first_name\}\}/g, vars.firstName)
      .replace(/\{\{customer_name\}\}/g, vars.customerName)
      .replace(/\{\{order_number\}\}/g, vars.orderNumber)
      .replace(/\{\{total\}\}/g, vars.total)
      .replace(/\{\{item_count\}\}/g, String(vars.itemCount))
      .replace(/\{\{currency\}\}/g, vars.currency)
      .replace(/\{\{store_name\}\}/g, vars.storeName)
      .replace(/\{\{track_url\}\}/g, vars.trackUrl)
      .replace(/\{\{payment_method\}\}/g, vars.paymentMethod)
      .replace(/\{\{delivery_date\}\}/g, vars.deliveryDate ?? '')
      .replace(/\{\{refund_amount\}\}/g, vars.refundAmount ?? '')
      .replace(/\{\{delivery_dates\}\}/g, vars.deliveryDates ?? '')
      .replace(/\{\{day_count\}\}/g, vars.dayCount != null ? String(vars.dayCount) : '')
      .replace(/\{\{recipient_name\}\}/g, vars.recipientName ?? '')
      .replace(/\{\{receipt_number\}\}/g, vars.receiptNumber ?? '')
      .replace(/\{\{date\}\}/g, vars.receiptDate ?? '')
      .replace(/\{\{items\}\}/g, vars.items ?? '')
      .replace(/\{\{totals\}\}/g, vars.totals ?? '');
  },

  async create(
    input: { name: string; content: string; category?: string },
    userId: string,
    ipAddress?: string
  ) {
    if (await findByName(input.name)) {
      throw new AppError(409, 'A template with this name already exists');
    }
    const ref = templates().doc();
    const now = FieldValue.serverTimestamp();
    await ref.set({
      name: input.name,
      nameLower: input.name.toLowerCase(),
      content: input.content,
      category: input.category ?? null,
      type: 'MARKETING' as SmsTemplateType,
      isSystem: false,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    });
    const after = await ref.get();
    await smsAuditService.log({
      action: 'TEMPLATE_CREATED',
      entityType: 'SmsTemplate',
      entityId: ref.id,
      details: { name: input.name },
      userId,
      ipAddress,
    });
    return toDto(ref.id, after.data() as TemplateDoc);
  },

  async update(
    id: string,
    input: { name?: string; content?: string; category?: string; isActive?: boolean },
    userId: string,
    ipAddress?: string
  ) {
    const ref = templates().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Template not found');
    const cur = doc.data() as TemplateDoc;

    if (input.name && input.name !== cur.name) {
      if (await findByName(input.name)) {
        throw new AppError(409, 'A template with this name already exists');
      }
    }

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.content !== undefined) patch.content = input.content;
    if (input.category !== undefined) patch.category = input.category ?? null;
    if (input.isActive !== undefined) patch.isActive = input.isActive;
    await ref.update(patch);
    const after = await ref.get();
    await smsAuditService.log({
      action: 'TEMPLATE_UPDATED',
      entityType: 'SmsTemplate',
      entityId: id,
      details: { fields: Object.keys(input) },
      userId,
      ipAddress,
    });
    return toDto(ref.id, after.data() as TemplateDoc);
  },

  async delete(id: string, userId: string, ipAddress?: string) {
    const ref = templates().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Template not found');
    const cur = doc.data() as TemplateDoc;
    if (cur.isSystem) throw new AppError(400, 'System templates cannot be deleted');
    await ref.update({ isActive: false, updatedAt: FieldValue.serverTimestamp() });
    await smsAuditService.log({
      action: 'TEMPLATE_UPDATED',
      entityType: 'SmsTemplate',
      entityId: id,
      details: { action: 'soft_delete' },
      userId,
      ipAddress,
    });
    return { message: 'Template deleted successfully' };
  },

  resolveVariables(
    content: string,
    customer: { name: string; phone: string },
    storeName: string,
    extras?: { orderUrl?: string; couponCode?: string }
  ) {
    let result = content
      .replace(/\{\{name\}\}/g, customer.name)
      .replace(/\{\{store_name\}\}/g, storeName)
      .replace(/\{\{phone\}\}/g, customer.phone);
    if (extras?.orderUrl) result = result.replace(/\{\{order_url\}\}/g, extras.orderUrl);
    if (extras?.couponCode) result = result.replace(/\{\{coupon_code\}\}/g, extras.couponCode);
    return result;
  },
};
