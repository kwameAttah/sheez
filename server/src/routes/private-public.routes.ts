import { Router } from 'express';
import { z } from 'zod';
import { asyncHandler, AppError } from '../middleware/errorHandler.js';
import { settingsService } from '../services/settings.service.js';
import { smsConfigService } from '../services/sms-config.service.js';
import { payoutService } from '../services/payout.service.js';
import { customerService } from '../services/customer.service.js';
import {
  deliveryOrderService,
  PAYMENT_ABANDONED_REASON,
} from '../services/delivery-order.service.js';
import { paystackService } from '../services/paystack.service.js';
import { privateOrderConfigService } from '../services/private-order-config.service.js';
import { storefrontTermsService } from '../services/storefront-terms.service.js';
import { privateAvailabilityService } from '../services/private-availability.service.js';
import { privateOrderCancelService } from '../services/private-order-cancel.service.js';
import { privateOrderSmsService } from '../services/private-order-sms.service.js';
import { privateOrderEmailService } from '../services/private-order-email.service.js';
import { deliveryZoneService } from '../services/delivery-zone.service.js';
import { buildCategorizedMenu } from '../services/public-menu.util.js';
import { productService } from '../services/product.service.js';
import { getTenantId, getTenantSlug, getTenantPublicBaseUrl } from '../lib/tenant-context.js';
import {
  newBatchId,
  makeBatchReference,
  parseBatchReference,
  sumOrderTotals,
} from '../lib/private-batch.util.js';
import { PUBLIC_ORDER_TAKEN_BY } from './public.routes.js';

/**
 * Customer-facing API for the PRIVATE (link-only) pre-ordering page. Mounted at
 * /api/p/:tenantSlug/:linkToken via resolvePublicTenant + resolvePrivateLink —
 * every handler runs inside the tenant context with `req.privateLink` set, and
 * an unknown/disabled token (or disabled module) 404s before reaching here.
 */

const router = Router();

const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

// Customer's acceptance of the storefront Terms of Service + Refund Policy.
// Required (and enforced in the handler) only when the tenant has terms enabled.
const termsAcceptanceSchema = z
  .object({ accepted: z.boolean(), version: z.number().int().nonnegative().optional() })
  .optional();

const createPrivateOrderSchema = z.object({
  date: z.string().regex(DATE_RE, 'date must be YYYY-MM-DD'),
  orderType: z.enum(['DELIVERY', 'PICKUP']),
  customer: z.object({
    name: z.string().trim().min(1, 'Name is required'),
    // The tracking SMS is core to the private flow, so phone is always required.
    phone: z.string().trim().min(7, 'Phone number is required'),
    address: z.string().trim().optional(),
    email: z
      .union([z.string().trim().email('Invalid email address'), z.literal('')])
      .optional(),
  }),
  items: z
    .array(
      z.object({
        productId: z.string().min(1),
        quantity: z.number().int().min(1),
        notes: z.string().optional(),
        modifiers: z
          .array(z.object({ modifierId: z.string().min(1), groupId: z.string().min(1) }))
          .optional(),
      })
    )
    .min(1, 'At least one item is required'),
  notes: z.string().optional(),
  // Answers to the admin-built custom checkout fields, keyed by field id.
  customFields: z
    .array(
      z.object({
        id: z.string().min(1),
        value: z.union([z.string(), z.number(), z.boolean()]),
      })
    )
    .max(50)
    .optional(),
  paymentMethod: z.enum(['PAY_LATER', 'PAYSTACK']).default('PAY_LATER'),
  // Delivery zone chosen at checkout — drives the delivery fee. Required for
  // DELIVERY orders when the tenant has active zones (enforced in the handler).
  deliveryZoneId: z.string().optional(),
  termsAcceptance: termsAcceptanceSchema,
});

/**
 * Validate the customer's answers against the admin-built checkout form and
 * return the snapshot to persist. Enforced server-side so hiding/requiring a
 * field can't be bypassed by a crafted request. Unknown/disabled field ids are
 * dropped silently.
 */
export function buildFormResponses(
  form: Awaited<ReturnType<typeof privateOrderConfigService.get>>['checkoutForm'],
  input: z.infer<typeof createPrivateOrderSchema>
): Array<{ id: string; label: string; value: string | number | boolean }> {
  const answers = new Map((input.customFields ?? []).map((f) => [f.id, f.value]));
  const responses: Array<{ id: string; label: string; value: string | number | boolean }> = [];

  if (form.email.enabled && form.email.required && !input.customer.email?.trim()) {
    throw new AppError(400, 'Please provide your email address.');
  }
  if (form.notes.enabled && form.notes.required && !input.notes?.trim()) {
    throw new AppError(400, 'Please fill in the notes field.');
  }

  for (const field of form.customFields) {
    if (!field.enabled) continue;
    const raw = answers.get(field.id);
    const missing =
      raw === undefined ||
      raw === '' ||
      (field.type === 'CHECKBOX' && raw !== true);
    if (missing) {
      // Required = must be answered (a required checkbox must be ticked).
      if (field.required) throw new AppError(400, `Please fill in "${field.label}".`);
      if (field.type === 'CHECKBOX') {
        responses.push({ id: field.id, label: field.label, value: false });
      }
      continue;
    }
    let value: string | number | boolean = raw as string | number | boolean;
    switch (field.type) {
      case 'NUMBER': {
        const n = Number(value);
        if (!Number.isFinite(n)) throw new AppError(400, `"${field.label}" must be a number.`);
        value = n;
        break;
      }
      case 'SELECT': {
        if (!(field.options ?? []).includes(String(value))) {
          throw new AppError(400, `Invalid choice for "${field.label}".`);
        }
        value = String(value);
        break;
      }
      case 'CHECKBOX':
        value = value === true;
        break;
      default:
        value = String(value).slice(0, 1000);
    }
    responses.push({ id: field.id, label: field.label, value });
  }
  return responses;
}

/**
 * Resolve — and enforce — the delivery zone for a pre-order. Mirrors the client's
 * rule exactly (pre_order_checkout_view.dart:110-147): the picker is offered when
 * the tenant has active zones AND the checkout form enables it, and choosing one is
 * mandatory when that form marks it required.
 *
 * The zone IS the delivery fee — `deliveryOrderService.create` only charges a fee
 * when a zone is present — so while this was optional, a DELIVERY order that simply
 * omitted the field was delivered for free.
 */
async function resolveDeliveryZoneId(
  orderType: 'DELIVERY' | 'PICKUP',
  form: Awaited<ReturnType<typeof privateOrderConfigService.get>>['checkoutForm'],
  suppliedZoneId: string | undefined
): Promise<string | undefined> {
  if (orderType !== 'DELIVERY') return undefined;
  const activeZones = await deliveryZoneService.listActivePublic();
  // No active zones, or the picker is switched off → this tenant doesn't zone its
  // deliveries at all, and the fee stays 0. Unchanged behaviour.
  if (activeZones.length === 0 || !form.deliveryZone.enabled) return undefined;
  if (!suppliedZoneId) {
    if (form.deliveryZone.required) {
      throw new AppError(400, 'Please choose a delivery zone.');
    }
    return undefined;
  }
  if (!activeZones.some((zone) => zone.id === suppliedZoneId)) {
    throw new AppError(400, 'Selected delivery zone is not available.');
  }
  return suppliedZoneId;
}

function shapeTrackedOrder(
  order: Awaited<ReturnType<typeof deliveryOrderService.getByOrderNumber>>,
  quote: Awaited<ReturnType<typeof privateOrderCancelService.quoteByCode>>['quote']
) {
  const o = order as any;
  return {
    orderNumber: order.orderNumber,
    trackingCode: order.orderNumber.replace('#', ''),
    // The customer's own order id, so the tracking page can re-open the Paystack
    // checkout for a pay-online order they never finished paying for.
    orderId: order.id,
    status: order.status,
    paymentStatus: order.paymentStatus,
    // Lets the page distinguish "chose to pay online, hasn't paid" (about to be
    // auto-cancelled) from a genuine pay-later order — both sit at PENDING, and
    // calling the first one "Pay later" is a promise we don't keep.
    awaitingPayment: o.awaitingPayment === true,
    refundStatus: o.refundStatus,
    refundAmount: o.refundAmount,
    deliveryDate: o.deliveryDate,
    orderType: order.deliveryAddress === 'PICKUP' ? 'PICKUP' : 'DELIVERY',
    customer: { name: order.customer?.name },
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
    amountPaid: Number(order.amountPaid),
    createdAt: order.createdAt,
    preparingAt: order.preparingAt,
    readyAt: order.readyAt,
    dispatchedAt: order.dispatchedAt,
    deliveredAt: order.deliveredAt,
    cancellation: {
      allowed: quote.allowed && order.status !== 'CANCELLED' && order.status !== 'DELIVERED',
      reason: quote.reason,
      refundPct: quote.refundPct,
      refundAmount: quote.refundCents / 100,
      deadline: quote.deadline,
      phase: quote.phase,
      // Store-credit alternative to the cash refund (when the policy allows it),
      // so the tracking page can offer the customer the choice.
      storeCreditEnabled: quote.storeCreditEnabled,
      storeCreditAmount: quote.storeCreditCents / 100,
    },
  };
}

// GET /api/p/:slug/:token/config
// Branding + payment options for the private page.
router.get(
  '/config',
  asyncHandler(async (req, res) => {
    const link = req.privateLink!;
    const [settings, config, deliveryZones, terms] = await Promise.all([
      settingsService.get(),
      privateOrderConfigService.get(),
      deliveryZoneService.listActivePublic(),
      storefrontTermsService.get(),
    ]);

    // Online pay needs the module toggle, the store-wide switch AND resolvable
    // Paystack keys. Only the PUBLIC key is ever exposed.
    let paystackPublicKey: string | null = null;
    let onlinePayEnabled = false;
    if (config.onlinePayEnabled && (settings as any).onlinePayEnabled) {
      try {
        const keys = await smsConfigService.getOrderPaystackKeys();
        if (keys.ready) {
          onlinePayEnabled = true;
          paystackPublicKey = keys.publicKey;
        }
      } catch {
        // No payment config — pay-later only
      }
    }

    res.json({
      success: true,
      data: {
        store: {
          name: settings.name,
          phone: settings.phone,
          logo: settings.logo,
          primaryColor: settings.primaryColor,
          // Landing-page background image (legacy docs lack the key → null).
          storefrontBackgroundUrl: (settings as any).storefrontBackgroundUrl ?? null,
          currencySymbol: settings.currencySymbol,
        },
        linkName: link.name,
        payLaterEnabled: config.payLaterEnabled,
        onlinePayEnabled,
        paystackPublicKey,
        // Customer-facing online processing fee (%) — shown as a notice + added
        // to the total before an online payment.
        onlineProcessingFeePercent: (settings as any).onlineProcessingFeePercent || 0,
        // Storefront Terms of Service + Refund Policy (full text only when on;
        // the pre-order checkout gates the Pay button on `termsEnabled`).
        termsEnabled: terms.enabled,
        termsText: terms.enabled ? terms.termsText : null,
        termsVersion: terms.enabled ? terms.version : 0,
        deliveryZones,
        // The admin-built checkout form (per-link override, else the tenant
        // default); only enabled custom fields, in order.
        checkoutForm: (() => {
          const form = link.checkoutForm ?? config.checkoutForm;
          return {
            email: form.email,
            notes: form.notes,
            deliveryZone: form.deliveryZone,
            customFields: form.customFields
              .filter((f) => f.enabled)
              .map(({ id, label, type, required, options }) => ({
                id,
                label,
                type,
                required,
                options: options ?? [],
              })),
          };
        })(),
      },
    });
  })
);

// GET /api/p/:slug/:token/availability?month=YYYY-MM
router.get(
  '/availability',
  asyncHandler(async (req, res) => {
    const { month } = z.object({ month: z.string() }).parse(req.query);
    const days = await privateAvailabilityService.getMonthAvailability(req.privateLink!, month);
    res.json({
      success: true,
      data: days.map((d) => ({
        date: d.date,
        orderable: d.orderable,
        closed: d.closed,
        orderCutoffAt: d.orderCutoffAt,
        cancelCutoffAt: d.cancelCutoffAt,
      })),
    });
  })
);

// GET /api/p/:slug/:token/menu?date=YYYY-MM-DD
// The menu offered for one delivery day (filtered when the day restricts it).
router.get(
  '/menu',
  asyncHandler(async (req, res) => {
    const { date } = z.object({ date: z.string().regex(DATE_RE) }).parse(req.query);
    const day = await privateAvailabilityService.assertOrderable(req.privateLink!, date);
    // A private pre-order menu only ever offers the pre-order dishes (privateOnly
    // products), never the POS/storefront catalog. An explicit per-day whitelist
    // wins; otherwise "full menu" resolves to every active pre-order dish.
    const menuIds = day.menuProductIds ?? (await productService.listPrivateOnlyIds());
    const menu = await buildCategorizedMenu({ productIdFilter: menuIds });
    res.json({
      success: true,
      data: {
        date,
        orderCutoffAt: day.orderCutoffAt,
        cancelCutoffAt: day.cancelCutoffAt,
        ...menu,
      },
    });
  })
);

// POST /api/p/:slug/:token/orders
// Place a pre-order for a specific day.
router.post(
  '/orders',
  asyncHandler(async (req, res) => {
    const link = req.privateLink!;
    const input = createPrivateOrderSchema.parse(req.body);
    const config = await privateOrderConfigService.get();

    // Payment method must be one the admin enabled.
    if (input.paymentMethod === 'PAY_LATER' && !config.payLaterEnabled) {
      throw new AppError(400, 'Pay later is not available. Please pay online.');
    }
    if (input.paymentMethod === 'PAYSTACK' && !config.onlinePayEnabled) {
      throw new AppError(400, 'Online payment is not available for this link.');
    }

    // Terms of Service + Refund Policy gate (enforced server-side, not just the
    // checkbox). Off = unchanged.
    const terms = await storefrontTermsService.get();
    if (terms.enabled && input.termsAcceptance?.accepted !== true) {
      throw new AppError(
        400,
        'Please accept the Terms of Service & Refund Policy to place your order.'
      );
    }

    // The day must still be orderable, and every item must be on its menu — the
    // day's whitelist, or (full menu) the full set of active pre-order dishes.
    const day = await privateAvailabilityService.assertOrderable(link, input.date);
    const menuIds = day.menuProductIds ?? (await productService.listPrivateOnlyIds());
    const allowed = new Set(menuIds);
    const offMenu = input.items.filter((i) => !allowed.has(i.productId));
    if (offMenu.length > 0) {
      throw new AppError(400, 'Some items are not available on the selected day.');
    }

    const address = input.customer.address?.trim() ?? '';
    if (input.orderType === 'DELIVERY' && !address) {
      throw new AppError(400, 'Please provide a delivery address.');
    }

    // The admin-built checkout form: per-link override, else the tenant default.
    // Drives both the zone rule and the custom-field snapshot below.
    const form = link.checkoutForm ?? config.checkoutForm;
    const deliveryZoneId = await resolveDeliveryZoneId(
      input.orderType,
      form,
      input.deliveryZoneId
    );

    // Enforce the admin-built checkout form + snapshot the answers.
    const formResponses = buildFormResponses(form, input);

    const email = input.customer.email?.trim() || undefined;
    const customer = await customerService.findOrCreateByPhone({
      phone: input.customer.phone,
      name: input.customer.name,
      email,
      defaultAddress: address || undefined,
    });

    const order = await deliveryOrderService.create({
      customerId: customer.id,
      deliveryAddress: input.orderType === 'DELIVERY' ? address : 'PICKUP',
      deliveryZoneId,
      channel: 'ONLINE' as any,
      paymentMethod: (input.paymentMethod === 'PAYSTACK' ? 'MOBILE_MONEY' : 'CASH') as any,
      customerNotes: input.notes,
      internalNotes: `Private pre-order for ${input.date} via "${link.name}". Order Type: ${input.orderType}${input.orderType === 'PICKUP' ? ' - Customer will pick up' : ''}`,
      isScheduled: true,
      scheduledFor: `${input.date}T00:00:00Z`,
      items: input.items,
      takenById: PUBLIC_ORDER_TAKEN_BY,
      privateLinkId: link.id,
      deliveryDate: input.date,
      formResponses: formResponses.length > 0 ? formResponses : undefined,
      // Paying online: the pre-order stays invisible to staff — it's off the
      // admin's day calendar and out of its totals — until Paystack confirms.
      // Abandoned ones are auto-cancelled by the sweep. (Pay-later pre-orders
      // are legitimately unpaid and show up straight away, as before.)
      awaitingPayment: input.paymentMethod === 'PAYSTACK',
      termsAcceptance: terms.enabled
        ? { version: input.termsAcceptance?.version ?? terms.version }
        : undefined,
    });

    // Pay-later orders get their tracking SMS immediately; Paystack orders get
    // it after payment is verified (client verify or webhook).
    if (input.paymentMethod !== 'PAYSTACK') {
      privateOrderSmsService
        .sendConfirmation({ ...order, deliveryDate: input.date } as any, link.token, 'PAY_LATER')
        .catch((err) => console.error('Private order SMS error:', err));
      privateOrderEmailService
        .sendConfirmation({ ...order, deliveryDate: input.date } as any, link.token, 'PAY_LATER')
        .catch((err) => console.error('Private order email error:', err));
    }

    res.status(201).json({
      success: true,
      data: {
        orderId: order.id,
        orderNumber: order.orderNumber,
        trackingCode: order.orderNumber.replace('#', ''),
        status: order.status,
        deliveryDate: input.date,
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

// POST /api/p/:slug/:token/orders/batch
// Multi-day checkout: one submission covering several delivery days, each with
// its OWN items. Every day becomes its own delivery_orders doc (so per-day
// status/cancel/refund/admin flows work unchanged) linked by a shared batchId,
// paid with ONE gateway charge and confirmed with ONE summary SMS/email.
const createPrivateBatchSchema = z.object({
  days: z
    .array(
      z.object({
        date: z.string().regex(DATE_RE, 'date must be YYYY-MM-DD'),
        items: z
          .array(
            z.object({
              productId: z.string().min(1),
              quantity: z.number().int().min(1),
              notes: z.string().optional(),
              modifiers: z
                .array(z.object({ modifierId: z.string().min(1), groupId: z.string().min(1) }))
                .optional(),
            })
          )
          .min(1, 'Each day needs at least one item'),
        notes: z.string().optional(),
      })
    )
    .min(1, 'At least one day is required')
    .max(31, 'A single checkout covers at most 31 days'),
  orderType: z.enum(['DELIVERY', 'PICKUP']),
  customer: z.object({
    name: z.string().trim().min(1, 'Name is required'),
    phone: z.string().trim().min(7, 'Phone number is required'),
    address: z.string().trim().optional(),
    email: z
      .union([z.string().trim().email('Invalid email address'), z.literal('')])
      .optional(),
  }),
  notes: z.string().optional(),
  customFields: z
    .array(z.object({ id: z.string().min(1), value: z.union([z.string(), z.number(), z.boolean()]) }))
    .max(50)
    .optional(),
  paymentMethod: z.enum(['PAY_LATER', 'PAYSTACK']).default('PAY_LATER'),
  deliveryZoneId: z.string().optional(),
  termsAcceptance: termsAcceptanceSchema,
});

router.post(
  '/orders/batch',
  asyncHandler(async (req, res) => {
    const link = req.privateLink!;
    const input = createPrivateBatchSchema.parse(req.body);
    const config = await privateOrderConfigService.get();

    if (input.paymentMethod === 'PAY_LATER' && !config.payLaterEnabled) {
      throw new AppError(400, 'Pay later is not available. Please pay online.');
    }
    if (input.paymentMethod === 'PAYSTACK' && !config.onlinePayEnabled) {
      throw new AppError(400, 'Online payment is not available for this link.');
    }

    // Terms of Service + Refund Policy gate (one acceptance covers the batch).
    const terms = await storefrontTermsService.get();
    if (terms.enabled && input.termsAcceptance?.accepted !== true) {
      throw new AppError(
        400,
        'Please accept the Terms of Service & Refund Policy to place your order.'
      );
    }

    const dates = input.days.map((d) => d.date);
    if (new Set(dates).size !== dates.length) {
      throw new AppError(400, 'Each day can only appear once in a checkout.');
    }

    // Validate EVERY day (orderable + items on that day's menu) BEFORE creating
    // anything, so a bad Friday never leaves a half-placed Monday behind.
    const privateOnlyIds = await productService.listPrivateOnlyIds();
    for (const day of input.days) {
      const availability = await privateAvailabilityService.assertOrderable(link, day.date);
      const allowed = new Set(availability.menuProductIds ?? privateOnlyIds);
      if (day.items.some((i) => !allowed.has(i.productId))) {
        throw new AppError(400, `Some items are not available on ${day.date}.`);
      }
    }

    const address = input.customer.address?.trim() ?? '';
    if (input.orderType === 'DELIVERY' && !address) {
      throw new AppError(400, 'Please provide a delivery address.');
    }
    const form = link.checkoutForm ?? config.checkoutForm;
    const deliveryZoneId = await resolveDeliveryZoneId(
      input.orderType,
      form,
      input.deliveryZoneId
    );

    // One form submission covers the whole batch (same answers on every order).
    const formResponses = buildFormResponses(form, input);

    const email = input.customer.email?.trim() || undefined;
    const customer = await customerService.findOrCreateByPhone({
      phone: input.customer.phone,
      name: input.customer.name,
      email,
      defaultAddress: address || undefined,
    });

    const batchId = newBatchId();
    const sortedDays = [...input.days].sort((a, b) => a.date.localeCompare(b.date));
    const orders: Awaited<ReturnType<typeof deliveryOrderService.create>>[] = [];
    try {
      for (const day of sortedDays) {
        const order = await deliveryOrderService.create({
          customerId: customer.id,
          deliveryAddress: input.orderType === 'DELIVERY' ? address : 'PICKUP',
          deliveryZoneId,
          channel: 'ONLINE' as any,
          paymentMethod: (input.paymentMethod === 'PAYSTACK' ? 'MOBILE_MONEY' : 'CASH') as any,
          customerNotes: day.notes ?? input.notes,
          internalNotes: `Private pre-order for ${day.date} via "${link.name}" (multi-day batch of ${sortedDays.length}). Order Type: ${input.orderType}${input.orderType === 'PICKUP' ? ' - Customer will pick up' : ''}`,
          isScheduled: true,
          scheduledFor: `${day.date}T00:00:00Z`,
          items: day.items,
          takenById: PUBLIC_ORDER_TAKEN_BY,
          privateLinkId: link.id,
          deliveryDate: day.date,
          batchId,
          formResponses: formResponses.length > 0 ? formResponses : undefined,
          // Paying online: every day of the batch stays hidden from staff until
          // the one Paystack charge lands, then markBatchPaid() releases them all.
          awaitingPayment: input.paymentMethod === 'PAYSTACK',
          // Same acceptance snapshot stamped on every day of the batch.
          termsAcceptance: terms.enabled
            ? { version: input.termsAcceptance?.version ?? terms.version }
            : undefined,
        });
        orders.push(order);
      }
    } catch (err) {
      // Mid-loop failure: best-effort cancel of the days already created so the
      // customer isn't left with a partial booking they never confirmed.
      for (const created of orders) {
        await deliveryOrderService
          .cancel(created.id, 'Multi-day checkout failed part-way', PUBLIC_ORDER_TAKEN_BY)
          .catch(() => {});
      }
      throw err;
    }

    // One summary SMS + email for the whole batch (pay-later now; Paystack
    // batches are confirmed after payment via verify/webhook).
    if (input.paymentMethod !== 'PAYSTACK') {
      privateOrderSmsService
        .sendBatchConfirmation(orders as any, link.token, 'PAY_LATER')
        .catch((err) => console.error('Private batch SMS error:', err));
      privateOrderEmailService
        .sendBatchConfirmation(orders as any, link.token, 'PAY_LATER')
        .catch((err) => console.error('Private batch email error:', err));
    }

    res.status(201).json({
      success: true,
      data: {
        batchId,
        dayCount: orders.length,
        grandTotal: sumOrderTotals(orders),
        orders: orders.map((order) => ({
          orderId: order.id,
          orderNumber: order.orderNumber,
          trackingCode: order.orderNumber.replace('#', ''),
          deliveryDate: (order as any).deliveryDate,
          status: order.status,
          total: Number(order.total),
          items: order.items.map((item) => ({
            name: item.productName,
            quantity: item.quantity,
            unitPrice: Number(item.unitPrice),
            total: Number(item.total),
          })),
        })),
      },
    });
  })
);

// GET /api/p/:slug/:token/orders/:code
// Track an order by its code. Scoped to THIS link — a code from another link
// (or the public storefront) 404s. A valid code doubles as proof of ownership,
// so the response also lists the same customer's OTHER orders on this link
// (compact — each still opens individually via its own code). Deliberately no
// phone-number lookup: a phone alone must never expose someone's orders.
router.get(
  '/orders/:code',
  asyncHandler(async (req, res) => {
    const link = req.privateLink!;
    const { order, quote } = await privateOrderCancelService.quoteByCode(link, req.params.code);

    const otherOrders = (
      await deliveryOrderService.listPrivateOrdersForCustomer(order.customerId, link.id)
    )
      .filter((o) => o.orderNumber !== order.orderNumber)
      .slice(0, 20)
      .map((o) => ({
        trackingCode: o.orderNumber.replace('#', ''),
        orderNumber: o.orderNumber,
        deliveryDate: o.deliveryDate,
        status: o.status,
        paymentStatus: o.paymentStatus,
        total: o.total,
      }));

    res.json({
      success: true,
      data: { ...shapeTrackedOrder(order, quote), otherOrders },
    });
  })
);

// POST /api/p/:slug/:token/orders/:code/cancel
// Customer self-cancel, governed by the refund policy.
router.post(
  '/orders/:code/cancel',
  asyncHandler(async (req, res) => {
    const { method } = z
      .object({ method: z.enum(['REFUND', 'CREDIT']).optional() })
      .parse(req.body ?? {});
    const { order, quote, refunded, creditCents } =
      await privateOrderCancelService.cancelByCustomer(
        req.privateLink!,
        req.params.code,
        method ?? 'REFUND'
      );
    const o = order as any;
    res.json({
      success: true,
      data: {
        orderNumber: order.orderNumber,
        status: order.status,
        refundStatus: o.refundStatus,
        refundAmount: quote.refundCents / 100,
        refundPct: quote.refundPct,
        refunded,
        // Store credit issued instead of a cash refund (0 when a refund was taken).
        storeCreditAmount: creditCents / 100,
      },
    });
  })
);

// ==================== Paystack ====================

// POST /api/p/:slug/:token/payments/initialize
router.post(
  '/payments/initialize',
  asyncHandler(async (req, res) => {
    const link = req.privateLink!;
    const input = z
      .object({
        orderId: z.string().min(1),
        // Accepted for backwards compatibility but ignored — the charge amount is
        // always the order's server-side total so a crafted request can't underpay.
        amount: z.number().positive().optional(),
        email: z.string().email().optional(),
      })
      .parse(req.body);

    const config = await privateOrderConfigService.get();
    if (!config.onlinePayEnabled) {
      return res.status(400).json({ success: false, message: 'Online payment is not available' });
    }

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
      if ((fetched as any).privateLinkId !== link.id) {
        return res.status(404).json({ success: false, message: 'Order not found' });
      }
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

    // Same guard the batch path above has always had: never issue a fresh checkout
    // for an order that can't take one. A sweep-cancelled order stays payable on
    // purpose — paymentReleasePatch revives it when the money lands.
    if (order.paymentStatus === 'COMPLETED') {
      return res.status(400).json({ success: false, message: 'This order has already been paid.' });
    }
    if (order.status === 'CANCELLED' && order.cancelReason !== PAYMENT_ABANDONED_REASON) {
      return res.status(400).json({
        success: false,
        message: 'This order was cancelled and can no longer be paid.',
      });
    }

    const keys = await smsConfigService.getOrderPaystackKeys();
    if (!keys.secretKey) {
      return res.status(400).json({ success: false, message: 'Online payment is not configured' });
    }

    // Same reference + metadata contract as the public storefront, so the
    // existing Paystack webhook reconciles private orders unchanged.
    const reference = `ORD-${order.orderNumber.replace('#', '')}-${Date.now()}`;
    const callbackUrl = `${getTenantPublicBaseUrl()}/p/${getTenantSlug()}/${link.token}?payref=${encodeURIComponent(reference)}`;

    // Online processing fee (platform revenue) on top of the goods total.
    const feePercent = await settingsService.getOnlineProcessingFeePercent();
    const totalCents = Math.round(order.total * 100);
    const feeCents = Math.round((totalCents * feePercent) / 100);
    const chargedAmount = (totalCents + feeCents) / 100;

    await deliveryOrderService
      .setPaymentReference(order.id, reference)
      .catch((err) => console.error('Failed to persist payment reference:', err));
    if (feeCents > 0) {
      await deliveryOrderService
        .setProcessingFee(order.id, feeCents, keys.managedCentrally ? 'CENTRAL' : 'OWN')
        .catch((err) => console.error('Failed to persist processing fee:', err));
    }

    const result = await paystackService.initializeTransaction({
      email: input.email || `order-${order.orderNumber.replace('#', '')}@sheez-app.web.app`,
      amount: chargedAmount,
      reference,
      callbackUrl,
      secretKey: keys.secretKey,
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
      return res
        .status(400)
        .json({ success: false, message: result.errorMessage || 'Payment initialization failed' });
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

// POST /api/p/:slug/:token/payments/initialize-batch
// One Paystack charge for a whole multi-day batch. The shared reference is
// stamped onto EVERY order in the batch — per-day cancellations later issue
// partial refunds of that day's own amount against this one transaction.
router.post(
  '/payments/initialize-batch',
  asyncHandler(async (req, res) => {
    const link = req.privateLink!;
    const input = z
      .object({ batchId: z.string().min(1), email: z.string().email().optional() })
      .parse(req.body);

    const config = await privateOrderConfigService.get();
    if (!config.onlinePayEnabled) {
      return res.status(400).json({ success: false, message: 'Online payment is not available' });
    }

    const orders = await deliveryOrderService.listByBatchId(input.batchId);
    if (orders.length === 0 || orders.some((o) => (o as any).privateLinkId !== link.id)) {
      return res.status(404).json({ success: false, message: 'Order batch not found' });
    }
    if (orders.some((o) => o.paymentStatus === 'COMPLETED' || o.status === 'CANCELLED')) {
      return res
        .status(400)
        .json({ success: false, message: 'This batch can no longer be paid online.' });
    }

    const keys = await smsConfigService.getOrderPaystackKeys();
    if (!keys.secretKey) {
      return res.status(400).json({ success: false, message: 'Online payment is not configured' });
    }

    const goodsTotal = sumOrderTotals(orders);
    // Online processing fee (platform revenue) on top of the batch goods total.
    const feePercent = await settingsService.getOnlineProcessingFeePercent();
    const goodsCents = Math.round(goodsTotal * 100);
    const feeCents = Math.round((goodsCents * feePercent) / 100);
    const amount = (goodsCents + feeCents) / 100;
    const reference = makeBatchReference(input.batchId);
    const callbackUrl = `${getTenantPublicBaseUrl()}/p/${getTenantSlug()}/${link.token}?payref=${encodeURIComponent(reference)}`;

    await Promise.all(
      orders.map((o) =>
        deliveryOrderService
          .setPaymentReference(o.id, reference)
          .catch((err) => console.error('Failed to persist batch payment reference:', err))
      )
    );

    const result = await paystackService.initializeTransaction({
      email: input.email || `batch-${input.batchId}@sheez-app.web.app`,
      amount,
      reference,
      callbackUrl,
      secretKey: keys.secretKey,
      metadata: {
        type: 'private_batch_payment',
        batchId: input.batchId,
        orderNumbers: orders.map((o) => o.orderNumber),
        tenantId: getTenantId(),
        tenantSlug: getTenantSlug(),
        processingFee: feeCents / 100,
      },
    });

    if (!result.success) {
      return res
        .status(400)
        .json({ success: false, message: result.errorMessage || 'Payment initialization failed' });
    }

    res.json({
      success: true,
      data: {
        accessCode: result.accessCode,
        reference: result.reference,
        authorizationUrl: result.authorizationUrl,
        amount,
      },
    });
  })
);

// POST /api/p/:slug/:token/payments/verify
router.post(
  '/payments/verify',
  asyncHandler(async (req, res) => {
    const link = req.privateLink!;
    const input = z.object({ reference: z.string().min(1) }).parse(req.body);

    const keys = await smsConfigService.getOrderPaystackKeys();
    if (!keys.secretKey) {
      return res.status(400).json({ success: false, message: 'Online payment is not configured' });
    }

    const result = await paystackService.verifyTransaction(input.reference, keys.secretKey);

    // Multi-day batch reference (ORDB-{batchId}-{ts}) — MUST branch before the
    // single-order split-parse below, which would misread the batch id.
    const batchId = result.success ? parseBatchReference(input.reference) : null;
    if (result.success && batchId) {
      try {
        const { orders, anyTransitioned } = await deliveryOrderService.markBatchPaid(batchId);
        if (anyTransitioned && keys.managedCentrally) {
          const goodsTotal = orders.reduce((sum, o) => sum + (Number(o.total) || 0), 0);
          await payoutService
            .creditForOrder({
              reference: input.reference,
              amountGhs: goodsTotal,
              orders: orders.map((o) => ({
                orderId: (o as any).id ?? null,
                orderNumber: o.orderNumber,
                goodsCents: Math.round((Number(o.total) || 0) * 100),
                processingFeeCents: Math.round(
                  (Number((o as any).processingFee) || 0) * 100,
                ),
              })),
            })
            .catch((err) => console.error('Private batch payout credit error:', err));
        }
        const allMine = orders.every((o) => (o as any).privateLinkId === link.id);
        if (anyTransitioned && allMine) {
          privateOrderSmsService
            .sendBatchConfirmation(orders as any, link.token, 'PAID')
            .catch((err) => console.error('Private batch post-payment SMS error:', err));
          privateOrderEmailService
            .sendBatchConfirmation(orders as any, link.token, 'PAID')
            .catch((err) => console.error('Private batch post-payment email error:', err));
        }
        return res.json({
          success: true,
          data: {
            verified: result.success,
            status: result.status,
            amount: result.amount,
            reference: result.reference,
            batch: {
              batchId,
              orders: orders
                .filter((o) => (o as any).privateLinkId === link.id)
                .map((o) => ({
                  trackingCode: o.orderNumber.replace('#', ''),
                  deliveryDate: (o as any).deliveryDate,
                })),
            },
          },
        });
      } catch (err) {
        console.error('Failed to reconcile batch payment:', err);
        return res.json({
          success: true,
          data: {
            verified: result.success,
            status: result.status,
            amount: result.amount,
            reference: result.reference,
          },
        });
      }
    }

    if (result.success) {
      // Reference format: ORD-{orderNumber}-{timestamp}
      const refParts = input.reference.split('-');
      const orderNumber = refParts.length >= 2 ? `#${refParts[1]}` : null;
      if (orderNumber) {
        try {
          // Idempotent with the webhook path via wasAlreadyPaid.
          const { order, wasAlreadyPaid } = await deliveryOrderService.markPaidByNumber(
            orderNumber,
            { amountPaid: result.amount || 0, paymentMethod: 'MOBILE_MONEY' as any }
          );
          if (!wasAlreadyPaid && keys.managedCentrally && order) {
            await payoutService
              .creditForOrder({
                reference: input.reference,
                amountGhs: Number(order.total) || 0,
                orders: [
                  {
                    orderId: (order as any).id ?? null,
                    orderNumber: order.orderNumber,
                    goodsCents: Math.round((Number(order.total) || 0) * 100),
                    processingFeeCents: Math.round(
                      (Number((order as any).processingFee) || 0) * 100,
                    ),
                  },
                ],
              })
              .catch((err) => console.error('Private order payout credit error:', err));
          }
          if (order && !wasAlreadyPaid && (order as any).privateLinkId === link.id) {
            privateOrderSmsService
              .sendConfirmation(order as any, link.token, 'PAID')
              .catch((err) => console.error('Private post-payment SMS error:', err));
            privateOrderEmailService
              .sendConfirmation(order as any, link.token, 'PAID')
              .catch((err) => console.error('Private post-payment email error:', err));
          }
        } catch (err) {
          console.error('Failed to update private order payment status:', err);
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

export default router;
