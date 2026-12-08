import { Router } from 'express';
import { z } from 'zod';
import {
  deliveryOrderService,
  PAYMENT_ABANDONED_REASON,
} from '../services/delivery-order.service.js';
import { customerService } from '../services/customer.service.js';
import { feedbackService } from '../services/feedback.service.js';
import {
  settingsService,
  STOREFRONT_FULFILLMENTS,
  type StorefrontFulfillment,
} from '../services/settings.service.js';
import {
  publicOrderTypeError,
  publicPaymentMethodError,
} from '../services/storefront-rules.js';
import { couponService } from '../services/coupon.service.js';
import { giftPackageService } from '../services/gift-package.service.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { billingContextService } from '../services/billing-context.service.js';
import { creditWalletService } from '../services/credit-wallet.service.js';
import { smsWalletService } from '../services/sms-wallet.service.js';
import { smsConfigService } from '../services/sms-config.service.js';
import { payoutService } from '../services/payout.service.js';
import { smsTemplateService } from '../services/sms-template.service.js';
import { smsSender } from '../services/sms-sender.service.js';
import { paystackService } from '../services/paystack.service.js';
import { featureService } from '../services/super-admin/feature.service.js';
import { getTenantId, getTenantSlug, getTenantRoot, setBranchContext, getTenantPublicBaseUrl } from '../lib/tenant-context.js';
import { FieldValue } from 'firebase-admin/firestore';
import { toCents } from '../lib/money.js';
import { publicLinkService } from '../services/public-link.service.js';
import { billingUnits } from '../lib/message-billing.js';
import { branchService } from '../services/branch.service.js';
import { deliveryZoneService } from '../services/delivery-zone.service.js';
import { buildCategorizedMenu } from '../services/public-menu.util.js';
import { storefrontTermsService } from '../services/storefront-terms.service.js';
import { storefrontDesignService, filterCustomMenu } from '../services/storefront-design.service.js';

// Constant takenById used for orders placed via the public storefront —
// avoids a Postgres User table read on every order.
export const PUBLIC_ORDER_TAKEN_BY = 'PUBLIC';

// ==================== Helpers ====================

// The "may this shop take this order?" backstops now live in
// services/storefront-rules.ts, because orders no longer arrive only from this
// storefront: Asetena pushes WhatsApp orders in over MCP and must clear exactly
// the same gates. Behaviour is unchanged — the functions moved verbatim.

function normalizeGhanaPhone(phone: string): string {
  let cleaned = phone.replace(/\s+/g, '');
  if (cleaned.startsWith('0') && cleaned.length === 10) {
    return '+233' + cleaned.slice(1);
  }
  if (cleaned.startsWith('233') && !cleaned.startsWith('+')) {
    return '+' + cleaned;
  }
  return cleaned;
}

export async function sendOrderConfirmationSms(
  order: { id: string; orderNumber: string; total: any; items: any[] },
  customerPhone: string,
  customerName: string,
  systemUserId: string,
  paymentMethod: 'CASH' | 'PAYSTACK' = 'CASH',
  // When set, this is a GIFT order (the SMS goes to the buyer/sender; this is who
  // it's FOR) — use the editable GIFT template instead of the order-confirmation one.
  giftRecipientName?: string,
) {
  // 1. Check settings
  const settings = await settingsService.get();
  if (!(settings as any).orderSmsEnabled) return;

  // 2. Check messaging config — WhatsApp when the tenant routes transactional
  // traffic there and a number is connected, else the SMS bundle.
  const config = await smsConfigService.resolveTransactionalConfig();
  if (!config.isEnabled || !config.providerReady) return;

  // 3. Build SMS text from template
  const storeName = settings.name || 'Sheez';
  const currencySymbol = settings.currencySymbol || 'GH₵';
  const itemCount = order.items.reduce((sum: number, i: any) => sum + (i.quantity || 1), 0);
  const total = Number(order.total).toFixed(2);

  const tenantId = getTenantId();
  // Build a tracking URL — read the tenant slug from the platform-managed
  // Firestore tenant doc.
  const slug = await getTenantRoot()
    .firestore.collection('tenants')
    .doc(tenantId)
    .get()
    .then((s) => (s.exists ? ((s.data() as { slug?: string }).slug ?? null) : null))
    .catch(() => null);

  const baseUrl = getTenantPublicBaseUrl();
  const trackUrl = slug ? `${baseUrl}/order/${slug}?track=${encodeURIComponent(order.orderNumber)}` : '';

  const firstName = customerName.split(' ')[0];
  const templateType = giftRecipientName
    ? ('GIFT' as const)
    : paymentMethod === 'PAYSTACK'
      ? ('ORDER_PAID' as const)
      : ('ORDER_CASH' as const);
  const paymentLabel = paymentMethod === 'PAYSTACK' ? 'Online Payment' : 'Cash on Delivery';

  // Look up custom template, fall back to default
  const customTemplate = await smsTemplateService.getByType(templateType);
  const templateContent = customTemplate?.content || smsTemplateService.getDefaultOrderTemplate(templateType);

  const smsText = smsTemplateService.resolveOrderVariables(templateContent, {
    firstName,
    customerName,
    orderNumber: order.orderNumber,
    total,
    itemCount,
    currency: currencySymbol,
    storeName,
    trackUrl,
    paymentMethod: paymentLabel,
    recipientName: giftRecipientName ?? '',
  });

  // 4. Channel-aware billable units for accurate billing (SMS segments, or 1 for
  // a WhatsApp message).
  const resellPrice = Number(config.resellPrice);
  const parts = billingUnits(config.provider, smsText);
  const totalCost = resellPrice * parts;
  const billingModel = await billingContextService.getBillingModel(tenantId);
  const useCredits = billingModel === 'CREDIT';

  try {
    if (useCredits) {
      const creditCost = await creditWalletService.getFeatureCost('SMS_SEND');
      const totalCreditCost = creditCost * parts;
      await creditWalletService.debit({
        featureType: 'SMS_SEND',
        amount: totalCreditCost,
        description: `Order SMS: ${order.orderNumber} (${parts} parts)`,
        featureEntityId: order.id,
        userId: systemUserId,
      });
    } else {
      const wallet = await smsWalletService.getBalance();
      if (Number(wallet.balance) < totalCost) return; // Insufficient balance, skip silently
      await smsWalletService.debit({
        amount: totalCost,
        description: `Order SMS: ${order.orderNumber} (${parts} parts)`,
        userId: systemUserId,
      });
    }
  } catch {
    return; // Can't debit, skip SMS
  }

  // 5. Create SmsMessage record (Firestore — tenants/{id}/sms_messages).
  const msgRef = getTenantRoot().collection('sms_messages').doc();
  await msgRef.set({
    campaignId: null,
    customerId: null,
    customerName: null,
    customerPhone,
    phone: customerPhone,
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

  // 6. Send via the active provider (Hubtel or BMS).
  const result = await smsSender.send(config, {
    to: normalizeGhanaPhone(customerPhone),
    content: smsText,
  });

  // 7. Update SmsMessage status
  if (result.success) {
    await msgRef.set(
      { status: 'SENT', providerMessageId: result.messageId ?? null, sentAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
  } else {
    await msgRef.set(
      { status: 'FAILED', errorMessage: result.errorMessage ?? null, failedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );

    // Refund on failure (parts-based amount)
    try {
      if (useCredits) {
        const creditCost = await creditWalletService.getFeatureCost('SMS_SEND');
        const totalCreditCost = creditCost * parts;
        await creditWalletService.refund({
          featureType: 'SMS_SEND',
          amount: totalCreditCost,
          description: `Refund - Order SMS failed: ${order.orderNumber} (${parts} parts)`,
          featureEntityId: order.id,
          userId: systemUserId,
        });
      } else {
        await smsWalletService.refund({
          amount: totalCost,
          description: `Refund - Order SMS failed: ${order.orderNumber} (${parts} parts)`,
          userId: systemUserId,
        });
      }
    } catch {
      // Best-effort refund
    }
  }
}

const router = Router();

// Validation schemas
const orderTypeEnum = z.enum(['DELIVERY', 'PICKUP', 'DINE_IN']);

const orderItemSchema = z.object({
  productId: z.string().min(1),
  quantity: z.number().int().min(1),
  notes: z.string().optional(),
  modifiers: z.array(z.object({
    modifierId: z.string().min(1),
    groupId: z.string().min(1),
  })).optional(),
});

// Field-level requiredness is enforced against the tenant's storefront config in
// the handler (admins choose which fields are shown/required), so the schema here
// only validates shape/format. Empty email is coerced to "absent".
const customerSchema = z.object({
  name: z.string().trim().optional(),
  phone: z.string().trim().optional(),
  email: z.union([z.string().trim().email('Invalid email address'), z.literal('')]).optional(),
  address: z.string().trim().optional(),
});

const createPublicOrderSchema = z.object({
  orderType: orderTypeEnum,
  customer: customerSchema,
  items: z.array(orderItemSchema).min(1, 'At least one item is required'),
  notes: z.string().optional(),
  couponCode: z.string().optional(),
  sessionId: z.string().optional(),
  paymentMethod: z.enum(['CASH', 'PAYSTACK']).optional().default('CASH'),
  // Delivery zone chosen at checkout — drives the delivery fee. Required for
  // DELIVERY orders when the tenant has active zones (enforced in the handler).
  deliveryZoneId: z.string().optional(),
  // Branch routing for multi-branch tenants: the storefront sends the chosen
  // branch (checkout picker) or the branch from a per-branch link. Ignored when
  // the tenant is single-branch. Either id or code may be supplied.
  branchId: z.string().optional(),
  branchCode: z.string().optional(),
  // Customer's acceptance of the storefront Terms of Service + Refund Policy.
  // Required (and enforced) only when the tenant has terms enabled; `version` is
  // the policy version the customer agreed to, stamped onto the order.
  termsAcceptance: z
    .object({ accepted: z.boolean(), version: z.number().int().nonnegative().optional() })
    .optional(),
});

// POST /api/public/track
// Fire-and-forget visit tracking
router.post(
  '/track',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      sessionId: z.string().min(1),
      eventType: z.enum(['PAGE_VIEW', 'MENU_VIEW', 'CHECKOUT_START', 'ORDER_PLACED']),
    });
    const input = schema.parse(req.body);
    const ip = (req.headers['x-forwarded-for'] as string)?.split(',')[0]?.trim() || req.ip || '';
    const userAgent = req.headers['user-agent'] || '';
    const referrer = req.headers['referer'] || req.headers['referrer'] || undefined;
    const city = decodeURIComponent((req.headers['x-vercel-ip-city'] as string) || '') || undefined;
    const region = (req.headers['x-vercel-ip-country-region'] as string) || undefined;
    const country = (req.headers['x-vercel-ip-country'] as string) || undefined;

    // Fire and forget
    publicLinkService.trackEvent({
      sessionId: input.sessionId,
      eventType: input.eventType as any,
      ip,
      userAgent,
      referrer: referrer as string | undefined,
      city,
      region,
      country,
    }).catch((err) => console.error('Track event error:', err));

    res.status(202).json({ success: true });
  })
);

// GET /api/public/menu
// Returns active products grouped by category. Buckets categories are included
// only when the tenant is entitled (soup_buckets) AND has the storefront toggle
// on (publicShowBuckets); otherwise buildCategorizedMenu drops them.
router.get(
  '/menu',
  asyncHandler(async (_req, res) => {
    const tenantId = getTenantId();
    const settings = (await settingsService.get()) as any;
    const features = await featureService.resolveFeaturesForTenant(tenantId);
    const includeBuckets =
      (features['soup_buckets'] ?? false) && settings.publicShowBuckets === true;
    const [data, design] = await Promise.all([
      buildCategorizedMenu({ includeBuckets }),
      storefrontDesignService.get(),
    ]);
    // Showcase featured row + the shop's own "Menu sections" tree, each loaded
    // only for the layout that shows it, and resolved against the products that
    // are actually on sale — so a visitor never meets a dead entry.
    const sellable = new Set<string>([
      ...data.categories.flatMap((c) => c.products.map((p: any) => p.id as string)),
      ...data.uncategorized.map((p: any) => p.id as string),
    ]);
    // LIST reuses both: the featured items carry its "Popular" badge, and its
    // tabs follow the custom menu when the shop built one.
    const featuredIds =
      design.layout === 'SHOWCASE' || design.layout === 'LIST'
        ? design.showcase.featuredIds.filter((id) => sellable.has(id))
        : [];
    const customMenu =
      (design.layout === 'MENU' || design.layout === 'LIST') && design.menuSource === 'CUSTOM'
        ? filterCustomMenu(await storefrontDesignService.getMenu(), sellable)
        : [];
    res.json({ success: true, data: { ...data, featuredIds, customMenu } });
  })
);

// POST /api/public/orders
// Create a guest order (auto-creates customer if needed)
router.post(
  '/orders',
  asyncHandler(async (req, res) => {
    // Browse-only store: the menu is online, ordering is by phone. Checked before
    // anything else — the storefront shows no cart at all, so only a crafted or
    // stale request reaches here, and it must hear THIS, not a validation error.
    if (!(await storefrontDesignService.get()).takeOrders) {
      return res.status(403).json({
        success: false,
        code: 'STORE_BROWSE_ONLY',
        message: 'This store shows its menu online but takes orders by phone.',
      });
    }

    const input = createPublicOrderSchema.parse(req.body);

    // Reject a fulfilment type the tenant has switched off before any customer/order work
    // — the storefront already hides it, so only a crafted/stale request reaches here.
    const typeErr = await publicOrderTypeError(input.orderType);
    if (typeErr) {
      return res.status(400).json({
        success: false,
        message: typeErr,
        fields: ['orderType'],
      });
    }

    // Reject a payment method the tenant has disabled (mirrors the private
    // pre-order gate) before doing any customer/order work.
    const payErr = await publicPaymentMethodError(input.paymentMethod, input.orderType);
    if (payErr) {
      return res.status(400).json({
        success: false,
        message: payErr,
        fields: ['paymentMethod'],
      });
    }

    // Terms of Service + Refund Policy gate. When the tenant has terms enabled,
    // the customer must have accepted them — enforced server-side so the UI
    // checkbox can't be bypassed by a crafted request. Off = unchanged.
    const terms = await storefrontTermsService.get();
    if (terms.enabled && input.termsAcceptance?.accepted !== true) {
      return res.status(400).json({
        success: false,
        code: 'TERMS_NOT_ACCEPTED',
        message: 'Please accept the Terms of Service & Refund Policy to place your order.',
        fields: ['terms'],
      });
    }

    const name = input.customer.name?.trim() ?? '';
    const phone = input.customer.phone?.trim() ?? '';
    const email =
      input.customer.email && input.customer.email.trim()
        ? input.customer.email.trim()
        : undefined;
    const address = input.customer.address?.trim() ?? '';

    // Validate customer fields against the tenant's storefront config — admins
    // choose which fields are shown + required. Enforced server-side, not just in
    // the storefront, so the rules can't be bypassed by a crafted request.
    const { fields } = await settingsService.getStorefrontConfig();
    const missing: string[] = [];
    if (fields.name.enabled && fields.name.required && !name) missing.push('name');
    if (fields.phone.enabled && fields.phone.required && !phone) missing.push('phone');
    if (fields.email.enabled && fields.email.required && !email) missing.push('email');
    // A delivery order always needs an address while the address field is shown.
    const addressRequired =
      fields.address.enabled && (fields.address.required || input.orderType === 'DELIVERY');
    if (addressRequired && !address) missing.push('address');
    if (fields.notes.enabled && fields.notes.required && !input.notes?.trim()) missing.push('notes');
    if (missing.length > 0) {
      return res.status(400).json({
        success: false,
        message: `Please fill the required field(s): ${missing.join(', ')}`,
        fields: missing,
      });
    }

    // A delivery order must carry a zone whenever the tenant has active ones: the
    // zone IS the delivery fee (deliveryOrderService.create only charges a fee when
    // one is present), so accepting a DELIVERY order without it ships a free
    // delivery. This requirement used to be dropped, on the grounds that "the
    // Flutter storefront sends no zone" — it does now (checkout_view.dart:212), and
    // its checkout already blocks on picking one (checkout_view.dart:174-186), so
    // the server can hold the same line the client does.
    let deliveryZoneId: string | undefined;
    if (input.orderType === 'DELIVERY') {
      const activeZones = await deliveryZoneService.listActivePublic();
      // No active zones = the tenant doesn't zone its deliveries; fee stays 0.
      if (activeZones.length > 0) {
        if (!input.deliveryZoneId) {
          return res.status(400).json({
            success: false,
            message: 'Please choose a delivery zone.',
            fields: ['deliveryZone'],
          });
        }
        if (!activeZones.some((zone) => zone.id === input.deliveryZoneId)) {
          return res.status(400).json({
            success: false,
            message: 'Selected delivery zone is not available.',
            fields: ['deliveryZone'],
          });
        }
        deliveryZoneId = input.deliveryZoneId;
      }
    }

    // Branch routing (multi-branch tenants only): the storefront sends the chosen
    // branch (picker) or the per-branch-link branch. Validate it is an ACTIVE
    // branch of THIS tenant, then set it on the request context so the order is
    // stamped to it (deliveryOrderService.create reads getBranchId()). When
    // omitted or single-branch, the existing default-branch behaviour applies.
    const branchingCfg = await branchService.getConfig();
    if (branchingCfg.multiBranchEnabled && (input.branchId || input.branchCode)) {
      const branch = input.branchId
        ? await branchService.getActive(input.branchId)
        : await branchService.getActiveByCode(input.branchCode!);
      if (!branch) {
        return res.status(400).json({
          success: false,
          message: 'Selected location is not available.',
          fields: ['branch'],
        });
      }
      setBranchContext({
        branchId: branch.id,
        branchCode: branch.code,
        branchIds: [],
        allBranches: false,
      });
    }

    // Find or create the customer (deduped by phone). When phone is disabled by
    // config, a one-off guest customer is created with a unique sentinel so the
    // order still places; no confirmation SMS is sent in that case.
    const customer = await customerService.findOrCreateByPhone({
      phone: phone || `guest:${Date.now()}:${Math.random().toString(36).slice(2, 8)}`,
      name: name || 'Guest',
      email,
      defaultAddress: address || undefined,
    });

    // Create the delivery order. Public orders use a fixed PUBLIC sentinel
    // for takenById so we don't need a Postgres User lookup.
    const order = await deliveryOrderService.create({
      customerId: customer.id,
      deliveryAddress: input.orderType === 'DELIVERY'
        ? (address || 'DELIVERY')
        : input.orderType === 'DINE_IN' ? 'DINE_IN' : 'PICKUP',
      deliveryZoneId,
      channel: 'ONLINE',
      paymentMethod: input.paymentMethod === 'PAYSTACK' ? 'MOBILE_MONEY' : 'CASH',
      customerNotes: input.notes,
      internalNotes: `Order Type: ${input.orderType}${input.orderType === 'PICKUP' ? ' - Customer will pick up' : input.orderType === 'DINE_IN' ? ' - Dine-in order' : ''}`,
      items: input.items,
      takenById: PUBLIC_ORDER_TAKEN_BY,
      couponCode: input.couponCode,
      // Paying online: the order stays invisible to staff — POS, kitchen,
      // delivery, and the cashier's new-order alarm — until Paystack confirms
      // the money. Abandoned ones are auto-cancelled by the sweep.
      awaitingPayment: input.paymentMethod === 'PAYSTACK',
      // Snapshot the customer's terms acceptance for the dispute/audit trail
      // (only when terms are enabled — otherwise nothing is stamped).
      termsAcceptance: terms.enabled
        ? { version: input.termsAcceptance?.version ?? terms.version }
        : undefined,
    });

    // Link visit session to order & track ORDER_PLACED event (fire-and-forget)
    if (input.sessionId) {
      const ip = (req.headers['x-forwarded-for'] as string)?.split(',')[0]?.trim() || req.ip || '';
      const userAgent = req.headers['user-agent'] || '';
      const city = decodeURIComponent((req.headers['x-vercel-ip-city'] as string) || '') || undefined;
      const region = (req.headers['x-vercel-ip-country-region'] as string) || undefined;
      const country = (req.headers['x-vercel-ip-country'] as string) || undefined;

      publicLinkService.linkSessionToOrder(input.sessionId, order.id).catch((err) =>
        console.error('Link session error:', err)
      );
      publicLinkService.trackEvent({
        sessionId: input.sessionId,
        eventType: 'ORDER_PLACED',
        ip,
        userAgent,
        deliveryOrderId: order.id,
        city,
        region,
        country,
      }).catch((err) => console.error('Track ORDER_PLACED error:', err));
    }

    // Fire-and-forget order confirmation SMS (skip for PAYSTACK — sent after
    // payment verification; skip entirely when no phone was collected).
    if (phone && input.paymentMethod !== 'PAYSTACK') {
      sendOrderConfirmationSms(order, phone, name || 'Customer', PUBLIC_ORDER_TAKEN_BY, 'CASH').catch(err =>
        console.error('Order SMS error:', err)
      );
    }

    res.status(201).json({
      success: true,
      data: {
        orderId: order.id,
        orderNumber: order.orderNumber,
        status: order.status,
        orderType: input.orderType,
        total: Number(order.total),
        items: order.items.map((item) => ({
          name: item.productName,
          quantity: item.quantity,
          unitPrice: Number(item.unitPrice),
          total: Number(item.total),
        })),
        createdAt: order.createdAt,
      },
    });
  })
);

// GET /api/public/orders/:orderNumber
// Track order status
router.get(
  '/orders/:orderNumber',
  asyncHandler(async (req, res) => {
    const { orderNumber } = req.params;

    const order = await deliveryOrderService.getByOrderNumber(orderNumber);

    // Determine order type from deliveryAddress / internalNotes
    const isDineIn = order.deliveryAddress === 'DINE_IN' ||
                     order.internalNotes?.includes('DINE_IN');
    const isPickup = order.deliveryAddress === 'PICKUP' ||
                     order.internalNotes?.includes('PICKUP');

    res.json({
      success: true,
      data: {
        orderNumber: order.orderNumber,
        status: order.status,
        paymentStatus: order.paymentStatus,
        orderType: isDineIn ? 'DINE_IN' : isPickup ? 'PICKUP' : 'DELIVERY',
        customer: {
          name: order.customer?.name,
        },
        items: order.items.map((item) => ({
          name: item.productName,
          quantity: item.quantity,
          unitPrice: Number(item.unitPrice),
          total: Number(item.total),
        })),
        subtotal: Number(order.subtotal),
        deliveryFee: Number(order.deliveryFee),
        tax: Number(order.tax),
        total: Number(order.total),
        createdAt: order.createdAt,
        confirmedAt: order.confirmedAt,
        preparingAt: order.preparingAt,
        readyAt: order.readyAt,
        deliveredAt: order.deliveredAt,
      },
    });
  })
);

// ==================== Branding ====================

// GET /api/public/branding
// Returns store name and logo without auth (for login page)
router.get(
  '/branding',
  asyncHandler(async (_req, res) => {
    const [settings, payments, terms, orderTypes, design] = await Promise.all([
      settingsService.get(),
      settingsService.getStorefrontPayments(),
      storefrontTermsService.get(),
      settingsService.getStorefrontOrderTypes(),
      storefrontDesignService.get(),
    ]);
    const onlinePayEnabled = (settings as any).onlinePayEnabled || false;

    // Resolve the effective Paystack keys (tenant-own keys, or the central
    // gateway as fallback — see smsConfigService.getRaw hybrid logic). Expose the
    // PUBLIC key to the storefront only when the tenant has switched online pay on
    // AND a usable public+secret pair actually resolves. The secret key is never
    // returned. `paystackGatewayEnabled` here means "payment is available for this
    // tenant", decoupled from the super-admin central switch.
    let paystackPublicKey: string | null = null;
    let paystackReady = false;
    try {
      const keys = await smsConfigService.getOrderPaystackKeys();
      paystackReady = keys.ready;
      if (onlinePayEnabled && paystackReady) {
        paystackPublicKey = keys.publicKey;
      }
    } catch {
      // If config fails, just don't expose Paystack
    }

    // What each fulfilment type can actually be paid with, right now. Key-readiness is
    // folded into `online` here (and NOT in getStorefrontPayments) so the customer is
    // never offered a "Pay now" button that no gateway can honour.
    const storefrontPayments = Object.fromEntries(
      STOREFRONT_FULFILLMENTS.map((t) => [
        t,
        { online: payments[t].online && paystackReady, payLater: payments[t].payLater },
      ])
    );

    res.json({
      success: true,
      data: {
        name: settings.name,
        phone: settings.phone,
        logo: settings.logo,
        primaryColor: settings.primaryColor,
        // Landing-page background image (legacy docs lack the key → null).
        storefrontBackgroundUrl: (settings as any).storefrontBackgroundUrl ?? null,
        currencySymbol: settings.currencySymbol,
        // The two masters, kept for older clients that predate the per-type matrix. A
        // client that reads only these still gets exactly today's behaviour.
        onlinePayEnabled,
        // Whether the storefront offers pay-on-delivery / collection (cash). Legacy
        // docs without the field default to enabled, so behaviour is unchanged.
        payOnDeliveryEnabled: (settings as any).payOnDeliveryEnabled !== false,
        // What is payable per fulfilment type — the shape the current storefront reads.
        storefrontPayments,
        // Which fulfilment types the storefront offers. Legacy docs without the field
        // default every type to on, so behaviour is unchanged; the checkout hides any
        // type set false here (and POST /orders rejects it as a backstop).
        storefrontOrderTypes: orderTypes,
        paystackGatewayEnabled: paystackReady,
        paystackPublicKey,
        // Customer-facing online processing fee (%) — the storefront shows a
        // notice and adds it to the total before an online payment.
        onlineProcessingFeePercent: (settings as any).onlineProcessingFeePercent || 0,
        // Storefront Terms of Service + Refund Policy. The full text is only
        // exposed when the tenant has switched it on (the storefront gates the
        // Pay button on `termsEnabled`); off = unchanged checkout, no text sent.
        termsEnabled: terms.enabled,
        termsText: terms.enabled ? terms.termsText : null,
        termsVersion: terms.enabled ? terms.version : 0,
        // Storefront design. Unknown/missing → CLASSIC + takes orders + POS menus,
        // so a store that never chose looks exactly as it always did.
        layout: design.layout,
        address: settings.address ?? null,
        takeOrders: design.takeOrders,
        menuSource: design.menuSource,
        itemStyle: design.itemStyle,
        categoryStyle: design.categoryStyle,
        showcase: {
          bannerUrl: design.showcase.bannerUrl,
          headline: design.showcase.headline,
          subline: design.showcase.subline,
        },
      },
    });
  })
);

// GET /api/public/storefront-config
// Drives the storefront's dynamic order form + branch routing. Public (no auth).
// Existing tenants whose settings/store doc predates these keys get defaults.
router.get(
  '/storefront-config',
  asyncHandler(async (_req, res) => {
    const [{ branchMode, fields }, branchingCfg, deliveryZones] = await Promise.all([
      settingsService.getStorefrontConfig(),
      branchService.getConfig(),
      deliveryZoneService.listActivePublic(),
    ]);
    const multiBranchEnabled = branchingCfg.multiBranchEnabled;
    // Only expose the picker list when multi-branch is on; a single-branch tenant
    // routes to its default branch with no customer choice (unchanged behaviour).
    const branches = multiBranchEnabled ? await branchService.listActivePublic() : [];
    res.json({
      success: true,
      data: { branchMode, fields, multiBranchEnabled, branches, deliveryZones },
    });
  })
);

// ==================== Feedback ====================

// GET /api/public/feedback
// Returns the active feedback form with questions and options
router.get(
  '/feedback',
  asyncHandler(async (_req, res) => {
    const form = await feedbackService.getActiveForm();
    res.json({ success: true, data: form });
  })
);

// POST /api/public/feedback
// Submit feedback responses
router.post(
  '/feedback',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      customerPhone: z.string().optional(),
      orderNumber: z.string().optional(),
      responses: z.array(
        z.object({
          questionId: z.string().min(1),
          optionId: z.string().optional(),
          textResponse: z.string().optional(),
        })
      ).min(1, 'At least one response is required'),
    });

    const input = schema.parse(req.body);
    const userAgent = req.headers['user-agent'];

    const submission = await feedbackService.createSubmission(input, userAgent);

    // Debit credits for feedback submission (public submission — use the
    // PUBLIC sentinel for the actor, since there's no logged-in user).
    try {
      const tenantId = getTenantId();
      await billingContextService.debitIfCredit(
        tenantId,
        'FEEDBACK_SUBMISSION',
        `Feedback submission: ${submission.id}`,
        submission.id,
        PUBLIC_ORDER_TAKEN_BY,
      );
    } catch (err) {
      // Don't block public feedback submission for credit failures
      console.error('Credit debit failed for feedback submission:', err);
    }

    res.status(201).json({ success: true, data: submission });
  })
);

// ==================== Coupon Validation ====================

// POST /api/public/coupons/validate
// Validate a coupon code for the online channel (no auth required)
router.post(
  '/coupons/validate',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      code: z.string().min(1, 'Coupon code is required'),
      cartSubtotal: z.number().optional(),
      cartItemCount: z.number().int().optional(),
      cartProductIds: z.array(z.string()).optional(),
      cartCategoryIds: z.array(z.string()).optional(),
      deliveryFee: z.number().optional(),
      cartItems: z
        .array(
          z.object({
            productId: z.string().optional(),
            categoryId: z.string().nullable().optional(),
            lineTotal: z.number(),
            quantity: z.number().int().optional(),
          })
        )
        .optional(),
    });

    const input = schema.parse(req.body);
    const result = await couponService.validate({
      ...input,
      channel: 'ONLINE',
    });
    res.json({ success: true, data: result });
  })
);

// ==================== Paystack Payment ====================

// POST /api/public/payments/initialize
// Initialize a Paystack transaction for an order
router.post(
  '/payments/initialize',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      orderId: z.string().min(1),
      // Accepted for backwards compatibility but ignored — the charge amount is
      // always the order's server-side total so a crafted request can't underpay.
      amount: z.number().positive().optional(),
      email: z.string().email().optional(),
    });

    const input = schema.parse(req.body);

    // Verify order exists and belongs to this tenant (Firestore)
    let order: {
      id: string;
      orderNumber: string;
      paymentStatus: string;
      status: string;
      cancelReason: string | null;
      total: number;
    };
    try {
      const fetched = await deliveryOrderService.getById(input.orderId);
      order = {
        id: fetched.id,
        orderNumber: fetched.orderNumber,
        paymentStatus: fetched.paymentStatus,
        status: fetched.status,
        cancelReason: fetched.cancelReason,
        total: Number(fetched.total),
      };
    } catch {
      return res.status(404).json({ success: false, message: 'Order not found' });
    }

    // Never hand out a fresh Paystack checkout for an order that can't take one.
    // The batch path has always guarded this; the single-order paths never did, so a
    // stale confirmation screen could charge an already-paid order a second time —
    // and markPaidByNumber is idempotent, so that second charge is swallowed rather
    // than refunded.
    if (order.paymentStatus === 'COMPLETED') {
      return res.status(400).json({
        success: false,
        message: 'This order has already been paid.',
      });
    }
    // An order a human cancelled can never be paid for. One the abandonment sweep
    // wrote off is different, and must stay payable: paymentReleasePatch revives it
    // on payment, deliberately, so a customer who wanders back after the 30-minute
    // cutoff can still complete the order they started.
    if (
      order.status === 'CANCELLED' &&
      order.cancelReason !== PAYMENT_ABANDONED_REASON
    ) {
      return res.status(400).json({
        success: false,
        message: 'This order was cancelled and can no longer be paid.',
      });
    }

    // Get Paystack keys (hybrid: tenant-own or central fallback — order flow only)
    const config = await smsConfigService.getOrderPaystackKeys();
    if (!config.secretKey) {
      return res.status(400).json({ success: false, message: 'Online payment is not configured' });
    }

    const reference = `ORD-${order.orderNumber.replace('#', '')}-${Date.now()}`;
    // Return to the storefront page itself, carrying the reference so the page can
    // verify + open tracking (mirrors the pre-order callback). A bare
    // /order/payment-callback had no matching Flutter route (dead-end tab), and its
    // path also broke the native WebView's startsWith(/order/{slug}) interception.
    const callbackUrl = `${getTenantPublicBaseUrl()}/order/${getTenantSlug()}?payref=${encodeURIComponent(reference)}`;

    // Online processing fee (platform revenue) added on top of the goods total.
    const feePercent = await settingsService.getOnlineProcessingFeePercent();
    const totalCents = Math.round(order.total * 100);
    const feeCents = Math.round((totalCents * feePercent) / 100);
    const chargedAmount = (totalCents + feeCents) / 100;

    // Persist the reference + the fee on the order so the webhook (or a verify
    // retry) can reconcile it without re-parsing, and de-duplicate the confirmation.
    await deliveryOrderService
      .setPaymentReference(order.id, reference)
      .catch((err) => console.error('Failed to persist payment reference:', err));
    if (feeCents > 0) {
      await deliveryOrderService
        .setProcessingFee(order.id, feeCents, config.managedCentrally ? 'CENTRAL' : 'OWN')
        .catch((err) => console.error('Failed to persist processing fee:', err));
    }

    const result = await paystackService.initializeTransaction({
      email: input.email || `order-${order.orderNumber}@sheez-app.web.app`,
      amount: chargedAmount,
      reference,
      callbackUrl,
      secretKey: config.secretKey,
      // tenantId/tenantSlug let the (tenant-agnostic) webhook resolve the tenant;
      // `type` distinguishes an order charge from the SMS/credit wallet flows.
      metadata: {
        orderId: order.id,
        orderNumber: order.orderNumber,
        type: 'order_payment',
        tenantId: getTenantId(),
        tenantSlug: getTenantSlug(),
        processingFee: feeCents / 100,
      },
    });

    if (!result.success) {
      return res.status(400).json({ success: false, message: result.errorMessage || 'Payment initialization failed' });
    }

    res.json({
      success: true,
      data: {
        accessCode: result.accessCode,
        reference: result.reference,
        authorizationUrl: result.authorizationUrl,
      },
    });
  })
);

// POST /api/public/payments/verify
// Verify a Paystack transaction
router.post(
  '/payments/verify',
  asyncHandler(async (req, res) => {
    const schema = z.object({
      reference: z.string().min(1),
    });

    const input = schema.parse(req.body);

    // Get Paystack keys (hybrid: tenant-own or central fallback — order flow only)
    const config = await smsConfigService.getOrderPaystackKeys();
    if (!config.secretKey) {
      return res.status(400).json({ success: false, message: 'Online payment is not configured' });
    }

    const result = await paystackService.verifyTransaction(input.reference, config.secretKey);

    if (result.success) {
      // Extract orderId from reference: ORD-{orderNumber}-{timestamp}
      // Find the order by reference pattern
      const refParts = input.reference.split('-');
      // ORD-123456-timestamp → orderNumber = #123456
      const orderNumber = refParts.length >= 2 ? `#${refParts[1]}` : null;

      if (orderNumber) {
        try {
          // Atomically mark the order paid + re-enable kitchen dispatch
          // in Firestore. Postgres is no longer the source of truth.
          // Idempotent: if the webhook already settled it, skip the SMS.
          const { order: verifiedOrder, wasAlreadyPaid } =
            await deliveryOrderService.markPaidByNumber(orderNumber, {
              amountPaid: result.amount || 0,
              paymentMethod: 'MOBILE_MONEY' as any,
            });

          // Credit the owner's sweepable balance for centrally-collected funds
          // (idempotent by reference; the webhook may credit the same one). Use
          // the GOODS total — the processing fee is platform revenue, not swept.
          if (!wasAlreadyPaid && config.managedCentrally && verifiedOrder) {
            await payoutService
              .creditForOrder({
                reference: input.reference,
                amountGhs: Number(verifiedOrder.total) || 0,
                orders: [
                  {
                    orderId: (verifiedOrder as any).id ?? null,
                    orderNumber: verifiedOrder.orderNumber,
                    goodsCents: Math.round((Number(verifiedOrder.total) || 0) * 100),
                    processingFeeCents: Math.round(
                      (Number((verifiedOrder as any).processingFee) || 0) * 100,
                    ),
                  },
                ],
              })
              .catch((err) => console.error('Verify payout credit error:', err));
          }

          // Private pre-orders are confirmed through their own verify endpoint /
          // the webhook (their SMS carries the delivery date + private link).
          if (
            verifiedOrder &&
            verifiedOrder.customer &&
            !wasAlreadyPaid &&
            !(verifiedOrder as any).privateLinkId
          ) {
            // Use sender phone for gift orders, customer phone for regular orders.
            const giftDetail = (verifiedOrder as any).giftDetail;
            const smsPhone = giftDetail?.senderPhone ?? verifiedOrder.customer.phone;
            const smsName = giftDetail?.senderName ?? verifiedOrder.customer.name;
            sendOrderConfirmationSms(
              verifiedOrder,
              smsPhone,
              smsName,
              PUBLIC_ORDER_TAKEN_BY,
              'PAYSTACK',
              giftDetail ? (verifiedOrder.customer.name ?? undefined) : undefined,
            ).catch((err) => console.error('Post-payment SMS error:', err));
          }
        } catch (err) {
          console.error('Failed to update order payment status:', err);
        }
      }
    }

    res.json({
      success: true,
      data: {
        verified: result.success,
        status: result.status,
        amount: result.amount,
        reference: result.reference,
      },
    });
  })
);

// ==================== Public Features ====================

// GET /api/public/features
// Returns which public features are enabled
router.get(
  '/features',
  asyncHandler(async (_req, res) => {
    // Effective storefront flags = platform entitlement AND the store's own toggle.
    // Platform flags come from central platform features (not the tenant-local
    // FeatureFlag table); the store toggles live in StoreSettings. `!== false`
    // makes legacy settings docs (missing the field) default to shown.
    const tenantId = getTenantId();
    const settings = (await settingsService.get()) as any;
    const flags = await featureService.resolveFeaturesForTenant(tenantId);
    res.json({
      success: true,
      data: {
        ordering: settings.publicShowOrdering !== false,
        // Feedback + gift are opt-in: shown only when the tenant explicitly
        // enabled the storefront toggle (legacy/missing field => off).
        feedback: (flags['feedback_system'] ?? false) && settings.publicShowFeedback === true,
        giftPackages: (flags['gift_packages'] ?? false) && settings.publicShowGift === true,
        // Soups & Stew Buckets: its own storefront welcome-screen action, gated
        // like gifts (platform entitlement AND the publicShowBuckets toggle).
        buckets: (flags['soup_buckets'] ?? false) && settings.publicShowBuckets === true,
        // false = open straight on the menu; the welcome screen (and the actions
        // only it offers) is gone. Missing => shown, as every store was before.
        welcome: settings.publicShowWelcome !== false,
      },
    });
  })
);

// ==================== Gift Packages ====================

// GET /api/public/gift-packages
// Returns active gift packages
router.get(
  '/gift-packages',
  asyncHandler(async (_req, res) => {
    // Check feature flag via central platform features
    const tenantId = getTenantId();
    const flags = await featureService.resolveFeaturesForTenant(tenantId);
    if (!flags['gift_packages']) {
      return res.json({ success: true, data: [] });
    }

    const packages = await giftPackageService.listActive();
    res.json({ success: true, data: packages });
  })
);

// POST /api/public/gift-orders
// Create a gift order
router.post(
  '/gift-orders',
  asyncHandler(async (req, res) => {
    // Check feature flag via central platform features
    const tenantId = getTenantId();
    const flags = await featureService.resolveFeaturesForTenant(tenantId);
    if (!flags['gift_packages']) {
      return res.status(400).json({ success: false, message: 'Gift packages are not available' });
    }

    const giftOrderSchema = z.object({
      packages: z.array(z.object({
        giftPackageId: z.string().min(1),
        quantity: z.number().int().min(1),
      })).min(1, 'At least one package is required'),
      sender: z.object({
        name: z.string().min(1, 'Sender name is required'),
        phone: z.string().min(1, 'Sender phone is required'),
      }),
      receiver: z.object({
        name: z.string().min(1, 'Receiver name is required'),
        phone: z.string().min(1, 'Receiver phone is required'),
        address: z.string().min(1, 'Delivery address is required'),
      }),
      cardMessage: z.string().optional(),
      occasion: z.string().optional(),
      deliveryDate: z.string().optional(),
      couponCode: z.string().optional(),
      sessionId: z.string().optional(),
      paymentMethod: z.enum(['CASH', 'PAYSTACK']).optional().default('CASH'),
    });

    const input = giftOrderSchema.parse(req.body);

    // Reject a payment method the tenant has disabled (same gate as regular orders).
    // A gift always ships to the receiver's address, so it is a DELIVERY as far as
    // payment rules are concerned.
    const giftPayErr = await publicPaymentMethodError(input.paymentMethod, 'DELIVERY');
    if (giftPayErr) {
      return res.status(400).json({
        success: false,
        message: giftPayErr,
        fields: ['paymentMethod'],
      });
    }

    // Validate packages exist and are active (Firestore)
    const packageIds = input.packages.map((p) => p.giftPackageId);
    const giftPackages = await giftPackageService.listByIds(packageIds);

    if (giftPackages.length !== packageIds.length) {
      const foundIds = new Set(giftPackages.map((p) => p.id));
      const missing = packageIds.filter((id) => !foundIds.has(id));
      return res.status(400).json({
        success: false,
        message: `Gift packages not found or inactive: ${missing.join(', ')}`,
      });
    }

    // Find/create the customer in Firestore (keyed on receiver phone, since
    // the receiver is the recipient of the gift).
    const customer = await customerService.findOrCreateByPhone({
      phone: input.receiver.phone,
      name: input.receiver.name,
      defaultAddress: input.receiver.address,
    });

    // Build order items.
    const packageMap = new Map(giftPackages.map((p) => [p.id, p]));
    const orderItems = input.packages.map((pkg) => {
      const gp = packageMap.get(pkg.giftPackageId)!;
      const rawPrice =
        (gp as any).price ??
        ((gp as any).priceCents !== undefined
          ? (gp as any).priceCents / 100
          : 0);
      const price = Number(rawPrice) || 0;
      return {
        giftPackageId: pkg.giftPackageId,
        productName: gp.name,
        quantity: pkg.quantity,
        unitPrice: price,
        total: price * pkg.quantity,
      };
    });

    // Create the gift order in Firestore. The service handles coupon
    // validation/redemption and order-number generation atomically.
    const order = await deliveryOrderService.createGiftOrder({
      customerId: customer.id,
      customerName: customer.name,
      customerPhone: customer.phone,
      deliveryAddress: input.receiver.address,
      paymentMethod: input.paymentMethod === 'PAYSTACK'
        ? ('MOBILE_MONEY' as any)
        : ('CASH' as any),
      couponCode: input.couponCode,
      items: orderItems,
      giftDetail: {
        senderName: input.sender.name,
        senderPhone: input.sender.phone,
        receiverName: input.receiver.name,
        receiverPhone: input.receiver.phone,
        cardMessage: input.cardMessage,
        occasion: input.occasion,
        deliveryDate: input.deliveryDate,
      },
    });

    // Link visit session (fire-and-forget)
    if (input.sessionId) {
      const ip = (req.headers['x-forwarded-for'] as string)?.split(',')[0]?.trim() || req.ip || '';
      const userAgent = req.headers['user-agent'] || '';
      const city = decodeURIComponent((req.headers['x-vercel-ip-city'] as string) || '') || undefined;
      const region = (req.headers['x-vercel-ip-country-region'] as string) || undefined;
      const country = (req.headers['x-vercel-ip-country'] as string) || undefined;

      publicLinkService.linkSessionToOrder(input.sessionId, order.id).catch(() => {});
      publicLinkService.trackEvent({
        sessionId: input.sessionId,
        eventType: 'ORDER_PLACED',
        ip,
        userAgent,
        deliveryOrderId: order.id,
        city,
        region,
        country,
      }).catch(() => {});
    }

    // Debit credits if applicable (fire-and-forget)
    try {
      const tenantId = getTenantId();
      await billingContextService.debitIfCredit(
        tenantId,
        'DELIVERY_ORDER',
        `Gift order: ${order.orderNumber}`,
        order.id,
        PUBLIC_ORDER_TAKEN_BY,
      );
    } catch {
      // Don't block for credit failures
    }

    // Fire-and-forget order confirmation SMS (skip for PAYSTACK — sent after payment verification)
    if (input.paymentMethod !== 'PAYSTACK') {
      sendOrderConfirmationSms(order, input.sender.phone, input.sender.name, PUBLIC_ORDER_TAKEN_BY, 'CASH').catch(err =>
        console.error('Gift order SMS error:', err)
      );
    }

    res.status(201).json({
      success: true,
      data: {
        orderId: order.id,
        orderNumber: order.orderNumber,
        status: order.status,
        total: Number(order.total),
        items: order.items.map((item) => ({
          name: item.productName,
          quantity: item.quantity,
          unitPrice: Number(item.unitPrice),
          total: Number(item.total),
        })),
        giftDetail: order.giftDetail,
        createdAt: order.createdAt,
      },
    });
  })
);

export default router;
