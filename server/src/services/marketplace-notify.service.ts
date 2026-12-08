/**
 * Telling the partner what happened to an order they placed here.
 *
 * The push half of marketplace fulfilment. This shop knows the moment a ticket
 * is confirmed, cooked and handed to a rider; until now there was no way to say
 * so, and an order placed through the marketplace sat on the partner's side as
 * "waiting for the vendor" until it aged out of their console — for orders this
 * kitchen had already cooked and sent.
 *
 * Deliberately fire-and-forget and deliberately quiet on failure. A partner's
 * webhook being down is their problem to recover from, and the recovery already
 * exists: `get_order_status` lets them ask. Nothing here may delay or fail a
 * status change a cashier just made — the order is the real thing, the
 * notification is a courtesy.
 */

const TIMEOUT_MS = 4000;

function webhookUrl(): string {
  return (process.env.ASETENA_STATUS_WEBHOOK_URL ?? '').trim();
}

/** The same shared secret the partner presents to us; one trust relationship. */
function token(): string {
  return (process.env.ASETENA_MCP_TOKEN ?? '').split(',')[0]?.trim() ?? '';
}

/**
 * What the customer paid, for the partner to render in the chat.
 *
 * ALL MONEY IS INTEGER PESEWAS — the same rule as everywhere else on this
 * boundary. GHS cents ARE pesewas, so these come straight from `*Cents` values
 * with no conversion; never `* 100` a float on the way out.
 *
 * `receiptNumber` is absent for an order closed without a sale (a prepaid one
 * "marked collected" at the counter): there is no POS receipt to quote, but the
 * customer still deserves to be told what they paid.
 */
export interface OrderReceipt {
  receiptNumber?: string | null;
  currency: string;
  lines: Array<{ name: string; quantity: number; totalPesewas: number }>;
  subtotalPesewas: number;
  discountPesewas: number;
  taxPesewas: number;
  deliveryFeePesewas: number;
  totalPesewas: number;
  paymentMethod: string;
  amountPaidPesewas: number;
  changePesewas: number;
}

export interface OrderStatusNotice {
  /** The partner's own order id, as they gave it to us when placing. */
  externalId: string;
  /** Their short code, when we kept one. */
  code?: string | null;
  /** Our status word. They map it; we do not translate for them. */
  status: string;
  at?: number;
  /** Sent with the closing status only. Omitted, never nulled, when absent. */
  receipt?: OrderReceipt | null;
}

/** The two fields that make an order one a partner is waiting to hear about. */
export interface ExternalOrderRef {
  externalOrderId?: string | null;
  externalCode?: string | null;
}

/**
 * Tell the partner an order moved — the ONE line every writer calls.
 *
 * Every path that moves an online order goes through here: creation, the
 * cashier's accept, the kitchen display, the register's settle, "mark
 * collected", a cancellation, and the Delivery Orders page. That matters
 * because for most of this feature's life the push lived inside
 * `deliveryOrderService.update()` alone — and the kitchen, the settle and
 * `completeOnline` all write the order document directly, so the normal way an
 * order is worked (cooked, then settled at the till) notified the customer of
 * nothing at all.
 *
 * Synchronous and fire-and-forget by design: it returns void, swallows
 * everything, and is called from paths where a human is waiting on a till. The
 * partner's spec is explicit that we need not retry — `get_order_status` is the
 * documented recovery for a push that never lands.
 *
 * A non-marketplace order has no `externalOrderId` and costs one property read.
 */
export function notifyOrderStage(
  order: ExternalOrderRef | null | undefined,
  status: string,
  extras?: { receipt?: OrderReceipt | null },
): void {
  if (!order?.externalOrderId) return;
  void marketplaceNotifyService.orderStatusChanged({
    externalId: order.externalOrderId,
    code: order.externalCode ?? null,
    status,
    ...(extras?.receipt ? { receipt: extras.receipt } : {}),
  });
}

export const marketplaceNotifyService = {
  /**
   * Tell the partner, if there is one configured and this order came from them.
   *
   * Returns nothing and throws nothing. Callers are in the middle of a
   * transaction a human is waiting on.
   */
  async orderStatusChanged(notice: OrderStatusNotice): Promise<void> {
    const url = webhookUrl();
    const secret = token();
    if (!url || !secret || !notice.externalId) return;

    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), TIMEOUT_MS);

    try {
      const res = await fetch(url, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          authorization: `Bearer ${secret}`,
        },
        body: JSON.stringify({
          orderId: notice.externalId,
          code: notice.code ?? undefined,
          status: notice.status,
          at: notice.at ?? Date.now(),
          // Omitted, never nulled: a partner who is not being sent a receipt
          // should not be told there wasn't one.
          ...(notice.receipt ? { receipt: notice.receipt } : {}),
        }),
        signal: controller.signal,
      });

      if (!res.ok) {
        // Logged, not retried. A retry queue here would be a second delivery
        // guarantee to maintain for something the partner can already pull.
        console.warn(
          `[marketplace-notify] ${notice.externalId} ${notice.status}: partner answered ${res.status}`,
        );
      }
    } catch (err) {
      console.warn(
        `[marketplace-notify] ${notice.externalId} ${notice.status}: ${String((err as Error)?.message ?? err)}`,
      );
    } finally {
      clearTimeout(timer);
    }
  },
};
