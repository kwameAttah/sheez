import { settingsService, type StorefrontFulfillment } from './settings.service.js';
import { smsConfigService } from './sms-config.service.js';

/**
 * THE RULES A SHOP SET FOR TAKING ORDERS FROM OUTSIDE.
 *
 * Which fulfilment types it offers, and which payment methods each of those may
 * use. Both are backstops: the storefront UI already hides what is switched
 * off, so reaching these means a crafted, stale — or non-browser — request.
 *
 * Extracted from public.routes.ts when Asetena (the WhatsApp marketplace) began
 * pushing orders in over MCP. An order that arrives from WhatsApp is an ordinary
 * online order and must clear exactly the same gates as one placed on the shop's
 * own storefront; two copies of these rules would inevitably drift, and the
 * drift would show up as a shop quietly taking delivery orders it had switched
 * off, or unpaid orders it requires prepayment for.
 *
 * Each function returns a CUSTOMER-FACING SENTENCE when the request is not
 * allowed, or null when it is. The sentence is shown to the customer verbatim on
 * the storefront and reworded by the model on WhatsApp, so it has to be true and
 * useful — never a status code.
 */

/** What the cash option is called for each fulfilment type — mirrors the storefront's
 *  `_cashLabel` (checkout_view.dart:267) so the rejection reads like the button did. */
const PAY_LATER_LABEL: Record<StorefrontFulfillment, string> = {
  DELIVERY: 'Pay on delivery',
  PICKUP: 'Pay on pickup',
  DINE_IN: 'Paying at the counter',
};

/** Customer-facing name for a fulfilment type, for rejection copy. */
const ORDER_TYPE_LABEL: Record<StorefrontFulfillment, string> = {
  DELIVERY: 'Delivery',
  PICKUP: 'Pickup',
  DINE_IN: 'Dine-in',
};

/**
 * Backstop enforcement of the tenant's enabled payment methods.
 *
 * Resolved PER FULFILMENT TYPE: a shop can require prepayment for DELIVERY while
 * still letting a dine-in customer pay cash at the counter, so the answer depends on
 * what the customer is actually ordering. Online (PAYSTACK) additionally needs
 * resolvable Paystack keys — the toggle alone is not enough (2026-07-11 outage).
 */
export async function publicPaymentMethodError(
  method: 'CASH' | 'PAYSTACK',
  orderType: StorefrontFulfillment,
): Promise<string | null> {
  const rule = (await settingsService.getStorefrontPayments())[orderType];
  if (method === 'CASH') {
    return rule.payLater
      ? null
      : `${PAY_LATER_LABEL[orderType]} is not available. Please pay online.`;
  }
  if (!rule.online) {
    return 'Online payment is not available right now. Please pay on collection.';
  }
  const ready = await smsConfigService
    .getOrderPaystackKeys()
    .then((k) => k.ready)
    .catch(() => false);
  return ready ? null : 'Online payment is not available right now. Please pay on collection.';
}

/**
 * Backstop enforcement of the tenant's OFFERED fulfilment types. Independent of the
 * payment check above — a type can be paid many ways yet not offered at all.
 */
export async function publicOrderTypeError(
  orderType: StorefrontFulfillment,
): Promise<string | null> {
  const offered = await settingsService.getStorefrontOrderTypes();
  return offered[orderType] ? null : `${ORDER_TYPE_LABEL[orderType]} orders are not available right now.`;
}
