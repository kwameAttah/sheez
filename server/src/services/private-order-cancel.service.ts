import { AppError } from '../middleware/errorHandler.js';
import { toCents, fromCents } from '../lib/money.js';
import { deliveryOrderService } from './delivery-order.service.js';
import { paystackService } from './paystack.service.js';
import { smsConfigService } from './sms-config.service.js';
import { privateAvailabilityService, type CancelQuote } from './private-availability.service.js';
import { privateOrderConfigService } from './private-order-config.service.js';
import { privateLinkService, type PrivateLink } from './private-link.service.js';
import { privateOrderSmsService } from './private-order-sms.service.js';
import { privateOrderEmailService } from './private-order-email.service.js';
import { storeCreditService } from './store-credit.service.js';

/**
 * Customer self-cancellation for private pre-orders, governed by the tenant's
 * refund policy. Paid orders get an automatic Paystack refund for the policy
 * percentage; when the gateway call fails the order lands in REFUND_PENDING so
 * an admin can retry (or refund outside the system and mark it manual).
 */

type ShapedOrder = Awaited<ReturnType<typeof deliveryOrderService.getByOrderNumber>>;

function assertBelongsToLink(order: ShapedOrder, link: PrivateLink) {
  // The 6-digit tracking code alone must never resolve an order from another
  // link (or the public storefront) — the unguessable token is the secret.
  if ((order as any).privateLinkId !== link.id) {
    throw new AppError(404, 'Order not found');
  }
}

async function executeRefund(order: ShapedOrder, refundCents: number) {
  await deliveryOrderService.setRefundState(order.id, {
    refundStatus: 'PROCESSING',
    refundCents,
  });

  const paymentReference = (order as any).paymentReference as string | null;
  if (!paymentReference) {
    await deliveryOrderService.setRefundState(order.id, {
      refundStatus: 'REFUND_PENDING',
      refundFailReason: 'No payment reference on the order',
    });
    return { refunded: false };
  }

  const keys = await smsConfigService.getOrderPaystackKeys();
  if (!keys.secretKey) {
    await deliveryOrderService.setRefundState(order.id, {
      refundStatus: 'REFUND_PENDING',
      refundFailReason: 'Paystack is not configured',
    });
    return { refunded: false };
  }

  const result = await paystackService.refundTransaction({
    transactionReference: paymentReference,
    amountCents: refundCents,
    secretKey: keys.secretKey,
  });

  if (result.success) {
    await deliveryOrderService.setRefundState(order.id, {
      refundStatus: 'REFUNDED',
      refundReference: result.refundReference ?? null,
      refundFailReason: null,
    });
    return { refunded: true };
  }

  await deliveryOrderService.setRefundState(order.id, {
    refundStatus: 'REFUND_PENDING',
    refundFailReason: result.errorMessage ?? 'Refund failed',
  });
  return { refunded: false };
}

/**
 * Issue store credit to the order's customer instead of a cash refund, and stamp
 * the order. The order's cash-refund lifecycle is set to NONE (no money leaves
 * the gateway). Returns the credit amount actually issued.
 */
async function issueStoreCredit(
  order: ShapedOrder,
  creditCents: number,
  reason: string,
  userId: string
): Promise<number> {
  if (creditCents <= 0) return 0;
  const entry = await storeCreditService.issue({
    customerId: (order as any).customerId,
    amountCents: creditCents,
    reason,
    sourceOrderId: order.id,
    sourceOrderNumber: order.orderNumber,
    userId,
  });
  await deliveryOrderService.setStoreCreditState(order.id, {
    storeCreditCents: creditCents,
    storeCreditEntryId: entry.id,
  });
  // No cash refund on the store-credit path.
  await deliveryOrderService.setRefundState(order.id, {
    refundStatus: 'NONE',
    refundCents: 0,
  });
  return creditCents;
}

export const privateOrderCancelService = {
  /** The live quote shown to the customer before they confirm a cancellation. */
  async quoteByCode(link: PrivateLink, code: string): Promise<{ order: ShapedOrder; quote: CancelQuote }> {
    const orderNumber = code.startsWith('#') ? code : `#${code}`;
    const order = await deliveryOrderService.getByOrderNumber(orderNumber);
    assertBelongsToLink(order, link);
    const config = await privateOrderConfigService.get();
    const quote = await privateAvailabilityService.getCancelQuote(config, link, {
      deliveryDate: (order as any).deliveryDate ?? '',
      amountPaidCents: toCents(Number(order.amountPaid) || 0),
    });
    return { order, quote };
  },

  /**
   * @param method How the customer wants their money back: 'REFUND' (cash, the
   *   default and only prior behaviour) or 'CREDIT' (store credit for a later
   *   order) — the latter only when the policy allows it.
   */
  async cancelByCustomer(
    link: PrivateLink,
    code: string,
    method: 'REFUND' | 'CREDIT' = 'REFUND'
  ) {
    const { order, quote } = await this.quoteByCode(link, code);

    if (order.status === 'CANCELLED') {
      throw new AppError(400, 'This order is already cancelled.');
    }
    if (order.status === 'DELIVERED') {
      throw new AppError(400, 'This order has already been delivered.');
    }
    if (!quote.allowed) {
      throw new AppError(403, quote.reason ?? 'Cancellation is no longer available for this order.');
    }
    const wantsCredit = method === 'CREDIT';
    if (wantsCredit && !quote.storeCreditEnabled) {
      throw new AppError(400, 'Store credit is not available for this order.');
    }

    // Reuses the shared cancel path: status history, coupon void, credit refund.
    await deliveryOrderService.cancel(
      order.id,
      'Cancelled by customer via private link',
      'PUBLIC'
    );

    const isPaid = order.paymentStatus === 'COMPLETED';
    let refunded = false;
    let creditCents = 0;
    if (isPaid && wantsCredit && quote.storeCreditCents > 0) {
      creditCents = await issueStoreCredit(
        order,
        quote.storeCreditCents,
        `Store credit for cancelled pre-order ${order.orderNumber}`,
        'PUBLIC'
      );
    } else if (isPaid && quote.refundCents > 0) {
      refunded = (await executeRefund(order, quote.refundCents)).refunded;
    } else {
      await deliveryOrderService.setRefundState(order.id, {
        refundStatus: 'NONE',
        refundCents: 0,
      });
    }

    // The customer-facing "money back" figure: the credit taken, else the refund.
    const backCents = creditCents > 0 ? creditCents : quote.refundCents;
    const fresh = await deliveryOrderService.getById(order.id);
    privateOrderSmsService
      .sendCancellation(fresh as any, link.token, fromCents(backCents))
      .catch((err) => console.error('Private order cancel SMS error:', err));
    privateOrderEmailService
      .sendCancellation(fresh as any, link.token, fromCents(backCents))
      .catch((err) => console.error('Private order cancel email error:', err));

    return { order: fresh, quote, refunded, creditCents };
  },

  /**
   * Staff cancellation from the admin side. Unlike customer self-cancel this is
   * not bound by the refund policy windows — staff choose the refund percentage
   * (default 100%) and can cancel at any time before delivery. Paid orders run
   * through the same Paystack refund engine (REFUND_PENDING fallback).
   */
  async cancelByStaff(
    orderId: string,
    userId: string,
    refundPct: number,
    reason?: string,
    // When set, staff issue STORE CREDIT instead of a cash refund. `creditCents`
    // defaults to the full amount paid.
    opts?: { storeCredit?: boolean; creditCents?: number }
  ) {
    const order = await deliveryOrderService.getById(orderId);
    if (!(order as any).isPrivateOrder) {
      throw new AppError(400, 'Not a private pre-order');
    }
    if (order.status === 'CANCELLED') {
      throw new AppError(400, 'This order is already cancelled.');
    }
    if (order.status === 'DELIVERED') {
      throw new AppError(400, 'This order has already been delivered.');
    }

    await deliveryOrderService.cancel(
      orderId,
      reason?.trim() || 'Cancelled by staff',
      userId
    );

    const paidCents = toCents(Number(order.amountPaid) || 0);
    const isPaid = order.paymentStatus === 'COMPLETED';
    let refunded = false;
    let refundCents = 0;
    let creditCents = 0;
    if (isPaid && opts?.storeCredit) {
      creditCents = Math.min(opts.creditCents ?? paidCents, paidCents);
      creditCents = await issueStoreCredit(
        order,
        creditCents,
        `Store credit for cancelled pre-order ${order.orderNumber}`,
        userId
      );
    } else {
      refundCents = Math.round((paidCents * refundPct) / 100);
      if (isPaid && refundCents > 0) {
        refunded = (await executeRefund(order, refundCents)).refunded;
      } else {
        await deliveryOrderService.setRefundState(orderId, {
          refundStatus: 'NONE',
          refundCents: 0,
        });
      }
    }

    const backCents = creditCents > 0 ? creditCents : refundCents;
    const fresh = await deliveryOrderService.getById(orderId);
    const link = await this.linkForOrder(fresh as any);
    if (link) {
      privateOrderSmsService
        .sendCancellation(fresh as any, link.token, fromCents(backCents))
        .catch((err) => console.error('Staff cancel SMS error:', err));
      privateOrderEmailService
        .sendCancellation(fresh as any, link.token, fromCents(backCents))
        .catch((err) => console.error('Staff cancel email error:', err));
    }

    return { order: fresh, refundCents, refunded, creditCents };
  },

  /** Admin retry of a failed (REFUND_PENDING) Paystack refund. */
  async retryRefund(orderId: string) {
    const order = await deliveryOrderService.getById(orderId);
    if ((order as any).refundStatus !== 'REFUND_PENDING') {
      throw new AppError(400, 'Order has no pending refund to retry');
    }
    const refundCents = toCents(Number((order as any).refundAmount) || 0);
    if (refundCents <= 0) {
      throw new AppError(400, 'No refund amount recorded on this order');
    }
    const { refunded } = await executeRefund(order, refundCents);
    return { order: await deliveryOrderService.getById(orderId), refunded };
  },

  /** Admin refunded the customer outside the system — record it as done. */
  async markManualRefund(orderId: string) {
    const order = await deliveryOrderService.getById(orderId);
    if ((order as any).refundStatus !== 'REFUND_PENDING') {
      throw new AppError(400, 'Order has no pending refund to mark');
    }
    return deliveryOrderService.setRefundState(orderId, {
      refundStatus: 'REFUNDED',
      refundFailReason: null,
    });
  },

  /** Resolve the private link an order belongs to (webhook/admin paths). */
  async linkForOrder(order: { privateLinkId?: string | null }) {
    if (!order.privateLinkId) return null;
    try {
      return await privateLinkService.getById(order.privateLinkId);
    } catch {
      return null;
    }
  },
};
