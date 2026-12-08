import { Router, raw } from 'express';
import { paystackService } from '../services/paystack.service.js';
import { smsConfigService } from '../services/sms-config.service.js';
import { smsWalletService } from '../services/sms-wallet.service.js';
import { creditWalletService } from '../services/credit-wallet.service.js';
import { tenantSubscriptionService } from '../services/subscription.service.js';
import { deliveryOrderService } from '../services/delivery-order.service.js';
import { payoutService } from '../services/payout.service.js';
import { tenantStorage } from '../lib/tenant-context.js';
import {
  sendOrderConfirmationSms,
  PUBLIC_ORDER_TAKEN_BY,
} from './public.routes.js';
import { privateOrderSmsService } from '../services/private-order-sms.service.js';
import { privateOrderEmailService } from '../services/private-order-email.service.js';
import { privateLinkService } from '../services/private-link.service.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

/**
 * Reconcile an online-order payment from a `charge.success` webhook. Order
 * charges carry `metadata.type === 'order_payment'` plus `tenantId`/`orderNumber`
 * (set in /payments/initialize). This route is mounted before `resolveTenant`, so
 * we establish the tenant context from the (untrusted) metadata FIRST, then
 * resolve that tenant's secret key and verify the signature against it before
 * acting — a forged tenantId simply fails signature verification. Idempotent with
 * the client-side /payments/verify path via `markPaidByNumber`.
 */
async function reconcileOrderPayment(
  rawBody: string,
  signature: string,
  event: any,
): Promise<void> {
  const metadata = event?.data?.metadata ?? {};
  const tenantId: string | undefined = metadata.tenantId;
  const orderNumber: string | undefined = metadata.orderNumber;
  if (!tenantId || !orderNumber) return;

  await tenantStorage.run(
    { tenantId, tenantSlug: metadata.tenantSlug || '' },
    async () => {
      const keys = await smsConfigService.getOrderPaystackKeys();
      if (!keys.secretKey) return;
      if (
        !paystackService.verifyWebhookSignature(
          rawBody,
          signature,
          keys.secretKey,
        )
      ) {
        console.warn('Paystack order webhook: signature mismatch for tenant', tenantId);
        return;
      }
      try {
        // event.data.amount is in pesewas; markPaidByNumber expects GHS.
        const { order, wasAlreadyPaid } = await deliveryOrderService.markPaidByNumber(
          orderNumber,
          {
            amountPaid: (event.data?.amount || 0) / 100,
            paymentMethod: 'MOBILE_MONEY' as any,
          },
        );
        // Only centrally-collected funds are sweepable to the owner's momo;
        // tenant-own-key money already landed in the tenant's own account.
        // Credit the GOODS total (order.total), not the charged amount — the
        // online processing fee is platform revenue and must not be swept out.
        if (!wasAlreadyPaid && keys.managedCentrally && event.data?.reference && order) {
          await payoutService
            .creditForOrder({
              reference: event.data.reference,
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
            .catch((err) => console.error('Webhook payout credit error:', err?.message || err));
        }
        if (order && order.customer && !wasAlreadyPaid) {
          // Private pre-orders get their own confirmation (delivery date +
          // tracking link into the private page) instead of the storefront SMS.
          const privateLinkId = (order as any).privateLinkId as string | null;
          if (privateLinkId) {
            const link = await privateLinkService.getById(privateLinkId).catch(() => null);
            if (link) {
              await privateOrderSmsService
                .sendConfirmation(order as any, link.token, 'PAID')
                .catch((err) => console.error('Webhook private-order SMS error:', err));
              await privateOrderEmailService
                .sendConfirmation(order as any, link.token, 'PAID')
                .catch((err) => console.error('Webhook private-order email error:', err));
            }
          } else {
            const giftDetail = (order as any).giftDetail;
            const smsPhone = giftDetail?.senderPhone ?? order.customer.phone;
            const smsName = giftDetail?.senderName ?? order.customer.name;
            await sendOrderConfirmationSms(
              order,
              smsPhone,
              smsName,
              PUBLIC_ORDER_TAKEN_BY,
              'PAYSTACK',
              giftDetail ? (order.customer.name ?? undefined) : undefined,
            ).catch((err) => console.error('Webhook post-payment SMS error:', err));
          }
        }
      } catch (err: any) {
        console.error('Paystack order webhook reconcile error:', err?.message || err);
      }
    },
  );
}

/**
 * Reconcile a MULTI-DAY batch payment (`metadata.type === 'private_batch_payment'`,
 * set in /payments/initialize-batch). Same trust model as reconcileOrderPayment:
 * tenant context from metadata, per-tenant signature verification, then
 * markBatchPaid (each order's amountPaid = its OWN total, so per-day refunds
 * work). Sends ONE summary SMS/email, only when this call actually
 * transitioned orders (idempotent with the client verify path).
 */
async function reconcileBatchPayment(
  rawBody: string,
  signature: string,
  event: any,
): Promise<void> {
  const metadata = event?.data?.metadata ?? {};
  const tenantId: string | undefined = metadata.tenantId;
  const batchId: string | undefined = metadata.batchId;
  if (!tenantId || !batchId) return;

  await tenantStorage.run(
    { tenantId, tenantSlug: metadata.tenantSlug || '' },
    async () => {
      const keys = await smsConfigService.getOrderPaystackKeys();
      if (!keys.secretKey) return;
      if (!paystackService.verifyWebhookSignature(rawBody, signature, keys.secretKey)) {
        console.warn('Paystack batch webhook: signature mismatch for tenant', tenantId);
        return;
      }
      try {
        const { orders, anyTransitioned } = await deliveryOrderService.markBatchPaid(batchId);
        if (!anyTransitioned || orders.length === 0) return;
        // Credit the whole batch's central collection once (idempotent by ref).
        // Sum the GOODS totals (excludes the processing fee — platform revenue).
        if (keys.managedCentrally && event.data?.reference) {
          const goodsTotal = orders.reduce((sum, o) => sum + (Number(o.total) || 0), 0);
          await payoutService
            .creditForOrder({
              reference: event.data.reference,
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
            .catch((err) => console.error('Webhook batch payout credit error:', err?.message || err));
        }
        const privateLinkId = (orders[0] as any).privateLinkId as string | null;
        if (!privateLinkId) return;
        const link = await privateLinkService.getById(privateLinkId).catch(() => null);
        if (!link) return;
        await privateOrderSmsService
          .sendBatchConfirmation(orders as any, link.token, 'PAID')
          .catch((err) => console.error('Webhook batch SMS error:', err));
        await privateOrderEmailService
          .sendBatchConfirmation(orders as any, link.token, 'PAID')
          .catch((err) => console.error('Webhook batch email error:', err));
      } catch (err: any) {
        console.error('Paystack batch webhook reconcile error:', err?.message || err);
      }
    },
  );
}

// Paystack webhook - NO auth middleware, uses signature verification
// Must use raw body parser for signature verification
// POST /api/webhooks/paystack
router.post(
  '/',
  raw({ type: 'application/json' }),
  asyncHandler(async (req, res) => {
    const signature = req.headers['x-paystack-signature'] as string;

    if (!signature) {
      return res.status(400).json({ success: false, message: 'Missing signature' });
    }

    // The signature is an HMAC over the exact bytes Paystack sent, so we need the
    // raw body. The `raw()` above only runs if nothing parsed the body first —
    // app.ts mounts express.raw() for this path ahead of the global express.json()
    // to guarantee that. If that ordering is ever broken, req.body arrives as a
    // parsed object and EVERY event fails. Say so, loudly: silently returning
    // "Invalid body" is what hid exactly this bug for the life of the project.
    if (!Buffer.isBuffer(req.body) && typeof req.body !== 'string') {
      console.error(
        '[paystack] webhook body was already parsed before it reached the raw parser. ' +
          'express.raw() for /api/webhooks/paystack must be mounted BEFORE express.json() ' +
          'in app.ts. Every Paystack event will fail until that is restored.',
      );
      return res.status(500).json({ success: false, message: 'Webhook misconfigured' });
    }

    const rawBody = Buffer.isBuffer(req.body) ? req.body.toString('utf8') : req.body;

    // Parse first so we can route on metadata. Order payments must run in their
    // tenant's context (resolved from metadata), which the wallet flows below do
    // not need — so signature verification happens per-branch, against the key
    // that actually signed the event.
    let event: any;
    try {
      event = JSON.parse(rawBody);
    } catch {
      return res.status(400).json({ success: false, message: 'Invalid body' });
    }

    // Online-order payment → tenant-scoped reconciliation (verifies signature
    // inside the tenant context). Ack 200 regardless so Paystack stops retrying.
    if (
      event?.event === 'charge.success' &&
      event?.data?.metadata?.type === 'order_payment'
    ) {
      await reconcileOrderPayment(rawBody, signature, event);
      return res.status(200).json({ success: true, message: 'Order webhook processed' });
    }

    // Multi-day pre-order batch payment → tenant-scoped batch reconciliation.
    if (
      event?.event === 'charge.success' &&
      event?.data?.metadata?.type === 'private_batch_payment'
    ) {
      await reconcileBatchPayment(rawBody, signature, event);
      return res.status(200).json({ success: true, message: 'Batch webhook processed' });
    }

    // Payout transfer events (central account) → reconcile the payout ledger.
    // Verified against the CENTRAL key (transfers originate from the platform
    // gateway account, never a tenant's own key). Context-less: the owning
    // tenant is resolved from the global payout_index inside the handler.
    if (
      event?.event === 'transfer.success' ||
      event?.event === 'transfer.failed' ||
      event?.event === 'transfer.reversed'
    ) {
      const centralSecret = await smsConfigService.getCentralPaystackSecret();
      if (
        centralSecret &&
        paystackService.verifyWebhookSignature(rawBody, signature, centralSecret)
      ) {
        try {
          await payoutService.handleTransferWebhook(event);
        } catch (err: any) {
          console.error('Paystack transfer webhook error:', err?.message || err);
        }
      } else {
        console.warn('Paystack transfer webhook: signature mismatch or no central key');
      }
      return res.status(200).json({ success: true, message: 'Transfer webhook processed' });
    }

    // ---- Messaging-wallet / credit top-ups (always the CENTRAL gateway) ----
    //
    // This branch was dead. It resolved its key through smsConfigService.getRaw(),
    // which needs a tenant context — and this route is mounted BEFORE resolveTenant,
    // so the call threw on every wallet webhook. The top-up therefore only ever
    // completed when the customer came back to the tab and tapped "Verify payment";
    // closing the tab took their money and left the wallet empty.
    //
    // Two fixes: verify against the CENTRAL secret (top-ups collect into Sheez's
    // account, so that is the key that signed the event, and reading it needs no
    // tenant), then run the credit inside the tenant the charge was created for —
    // recovered from the metadata initTopUp now stamps. A forged tenantId is
    // harmless: the signature is checked first, against a key the forger does not have.
    const centralSecret = await smsConfigService.getCentralPaystackSecret();
    if (!centralSecret) {
      return res.status(500).json({ success: false, message: 'Paystack not configured' });
    }

    if (!paystackService.verifyWebhookSignature(rawBody, signature, centralSecret)) {
      return res.status(400).json({ success: false, message: 'Invalid signature' });
    }

    if (event.event === 'charge.success') {
      const reference = event.data?.reference;
      const metadata = event.data?.metadata;
      const walletType = metadata?.type;

      if (
        reference &&
        (walletType === 'sms_wallet_topup' ||
          walletType === 'credit_wallet_purchase' ||
          walletType === 'subscription_renewal')
      ) {
        const tenantId: string | undefined = metadata?.tenantId;
        if (!tenantId) {
          // Pre-fix top-up: initialized before initTopUp stamped the tenant, so
          // there is nothing to credit against. The client's /verify call is the
          // only path left for these — log loudly rather than fail silently.
          console.error(
            `Paystack wallet webhook: no tenantId in metadata for ${reference} — cannot credit. ` +
              'Top-up predates the metadata fix; credit it via the verify endpoint.',
          );
        } else {
          await tenantStorage.run(
            { tenantId, tenantSlug: metadata.tenantSlug || '' },
            async () => {
              try {
                // All three paths are idempotent (they no-op on an already-SUCCESS
                // transaction), so racing the client's /verify call is safe.
                if (walletType === 'sms_wallet_topup') {
                  await smsWalletService.verifyTopUp(reference, metadata.userId || 'system');
                } else if (walletType === 'credit_wallet_purchase') {
                  await creditWalletService.verifyPurchase(reference, metadata.userId || 'system');
                } else {
                  // Subscription renewal: extends the tenant's paid period.
                  // Reads only top-level collections, so it needs no tenant
                  // context of its own — the payment doc names the tenant.
                  await tenantSubscriptionService.verifyRenewal(reference);
                }
              } catch (error: any) {
                console.error(
                  `Paystack webhook wallet credit error (${walletType}, tenant ${tenantId}):`,
                  error?.message || error,
                );
              }
            },
          );
        }
      }
    }

    // Always return 200 to acknowledge receipt
    res.status(200).json({ success: true, message: 'Webhook received' });
  })
);

export default router;
