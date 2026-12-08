import { FieldValue } from 'firebase-admin/firestore';
import { AppError } from '../middleware/errorHandler.js';
import { DeliveryOrderStatus } from '../constants/enums.js';
import { branchService } from './branch.service.js';
import {
  type DeliveryOrderDoc,
  buildRevealPatch,
  deliveryOrders,
  deliveryOrderService,
  isAwaitingPayment,
  loadItems,
  shapeOrder,
  statusHistory,
} from './delivery-order.service.js';

/**
 * ABANDONED CHECKOUTS — the shop's recovery board for online orders where the
 * customer chose "pay online" and the money never arrived.
 *
 * Those orders are deliberately invisible everywhere else: `awaitingPayment`
 * keeps them off the POS, the kitchen, delivery, the driver pool and the
 * cashier's new-order alarm, so nobody cooks food nobody paid for. The cost of
 * that (learned the hard way — one store had 18 of 25 online orders abandoned
 * over six days, GH₵2,435 of attempted orders, while checkout was broken and
 * every staff screen looked quiet) is that the shop had no signal at all.
 *
 * This module is the signal, and nothing more: it is a READ of the hidden pile
 * plus a follow-up pipeline over it. It does not change who sees what by
 * default — the veil stays automatic. The one write that lifts it, release(),
 * is a deliberate per-order human act after ringing the customer, which is a
 * different thing from the blanket exposure the veil was introduced to stop.
 *
 * Double-gated: the `abandoned_checkouts` platform feature (off by default) AND
 * `abandoned_checkouts.view` / `.manage`, seeded to OWNER and MANAGER only.
 */

export const RECOVERY_STAGES = ['NEW', 'CONTACTED', 'CANCELLED'] as const;
export type RecoveryStage = (typeof RECOVERY_STAGES)[number];

export function isRecoveryStage(v: unknown): v is RecoveryStage {
  return typeof v === 'string' && (RECOVERY_STAGES as readonly string[]).includes(v);
}

/** Longest note we'll store — a follow-up jotting, not an essay. */
const NOTE_MAX = 500;

/**
 * Order → board card.
 *
 * `recoveryStage` defaults to NEW on READ rather than being backfilled: every
 * order abandoned before this feature existed carries no such field, and
 * Firestore's `==` never matches a missing one. Same trick as the device
 * assignments' status default — no migration, no index deploy.
 */
function toCard(id: string, data: DeliveryOrderDoc, items: Awaited<ReturnType<typeof loadItems>>) {
  return {
    ...shapeOrder(id, data, items),
    recoveryStage: (data.recoveryStage ?? 'NEW') as RecoveryStage,
    recoveryNote: data.recoveryNote ?? null,
    recoveryUpdatedAt: data.recoveryUpdatedAt?.toDate() ?? null,
    recoveryReleasedAt: data.recoveryReleasedAt?.toDate() ?? null,
    // Whether this card's release can reach the register. Private pre-orders
    // never appear on the POS Online Orders tab (listOpenOnline excludes them
    // outright) — releasing one makes it visible on the Private Orders page and,
    // on its delivery day, the kitchen. The UI labels the action accordingly, so
    // nobody presses a button expecting the order to pop up at the till.
    canSendToPos: data.isPrivateOrder !== true,
    // The sweep has already written this one off (order number and held coupon
    // freed). It is still recoverable — release() revives it.
    autoCancelled: data.status === DeliveryOrderStatus.CANCELLED,
  };
}

export type AbandonedCheckoutCard = ReturnType<typeof toCard>;

export const abandonedCheckoutService = {
  /**
   * Every order still behind the payment veil, newest first.
   *
   * Deliberately includes the ones the 30-minute sweep already cancelled. If it
   * showed only live ones the board would be empty within half an hour of each
   * abandonment and the shop would still be blind — the history IS the product.
   *
   * `awaitingPayment == true` is a single-field equality query (auto-indexed,
   * the same one expireAwaitingPayment() runs); branch scope and stage counts
   * are applied in code so this needs no composite index.
   */
  async list(params: { stage?: RecoveryStage } = {}) {
    const branchScope = await branchService.resolveReportBranch();
    const snap = await deliveryOrders().where('awaitingPayment', '==', true).get();

    const docs = snap.docs
      .filter((d) => {
        const data = d.data() as DeliveryOrderDoc;
        return !branchScope || data.branchId === branchScope;
      })
      .sort(
        (a, b) =>
          ((b.data() as DeliveryOrderDoc).createdAt?.toMillis?.() ?? 0) -
          ((a.data() as DeliveryOrderDoc).createdAt?.toMillis?.() ?? 0)
      );

    // Counts cover the whole board, not the filtered page — the kanban column
    // headers and the table's stage filter read the same numbers.
    const counts: Record<RecoveryStage, number> = { NEW: 0, CONTACTED: 0, CANCELLED: 0 };
    let valueCents = 0;
    for (const d of docs) {
      const data = d.data() as DeliveryOrderDoc;
      counts[(data.recoveryStage ?? 'NEW') as RecoveryStage]++;
      if ((data.recoveryStage ?? 'NEW') !== 'CANCELLED') valueCents += data.totalCents ?? 0;
    }

    const wanted = params.stage
      ? docs.filter((d) => ((d.data() as DeliveryOrderDoc).recoveryStage ?? 'NEW') === params.stage)
      : docs;

    const orders = await Promise.all(
      wanted.map(async (d) => toCard(d.id, d.data() as DeliveryOrderDoc, await loadItems(d.id)))
    );

    return {
      orders,
      counts,
      // What is still worth chasing (everything not written off), so the page
      // can lead with the number that makes someone pick up the phone.
      openValue: valueCents / 100,
    };
  },

  async getById(id: string) {
    const doc = await deliveryOrders().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Order not found');
    const data = doc.data() as DeliveryOrderDoc;
    if (!isAwaitingPayment(data)) {
      throw new AppError(404, 'That order is no longer an abandoned checkout');
    }
    return toCard(doc.id, data, await loadItems(doc.id));
  },

  /**
   * Move a card along the pipeline and/or leave a note.
   *
   * Only ever touches the recovery fields. The order's own `status` is none of
   * this module's business: the sweep owns that, and conflating the two would
   * mean every card auto-landed in CANCELLED half an hour after it appeared.
   */
  async setStage(
    id: string,
    input: { stage?: RecoveryStage; note?: string | null },
    actor: { userId: string; userName?: string | null }
  ) {
    const ref = deliveryOrders().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Order not found');
    const data = doc.data() as DeliveryOrderDoc;
    // A paid (or hand-released) order has left the board. Refuse rather than
    // write recovery state onto a live order that no longer belongs here.
    if (!isAwaitingPayment(data)) {
      throw new AppError(409, 'That order is no longer an abandoned checkout');
    }
    if (input.stage === undefined && input.note === undefined) {
      throw new AppError(400, 'Nothing to update');
    }
    if (input.stage !== undefined && !isRecoveryStage(input.stage)) {
      throw new AppError(400, 'Unknown stage');
    }

    const patch: Record<string, unknown> = {
      recoveryUpdatedAt: FieldValue.serverTimestamp(),
      recoveryUpdatedById: actor.userId,
      updatedAt: FieldValue.serverTimestamp(),
    };
    if (input.stage !== undefined) patch.recoveryStage = input.stage;
    if (input.note !== undefined) {
      const trimmed = (input.note ?? '').trim();
      patch.recoveryNote = trimmed ? trimmed.slice(0, NOTE_MAX) : null;
    }
    await ref.update(patch);

    const { auditService } = await import('./audit.service.js');
    await auditService.log({
      userId: actor.userId,
      userName: actor.userName ?? null,
      action: 'UPDATE',
      category: 'ABANDONED_CHECKOUTS',
      entityType: 'DELIVERY_ORDER',
      entityId: id,
      details: {
        orderNumber: data.orderNumber,
        ...(input.stage !== undefined
          ? { from: data.recoveryStage ?? 'NEW', to: input.stage }
          : {}),
        ...(input.note !== undefined ? { noteChanged: true } : {}),
      },
    });

    const fresh = await ref.get();
    return toCard(id, fresh.data() as DeliveryOrderDoc, await loadItems(id));
  },

  /**
   * Honour an abandoned order the shop has decided to take: lift the payment
   * veil by hand so staff can finally act on it.
   *
   * Deliberately does NOT record a payment. `paymentStatus` stays PENDING, so
   * the register's prepaid credit (`paymentStatus === COMPLETED` in
   * pos.service.ts) reads zero and the cashier collects the FULL amount at
   * settle — the order behaves exactly like a pay-on-delivery one from here.
   * Marking it paid instead would hand the customer free food and quietly
   * inflate takings.
   *
   * Everything else mirrors the Paystack path via buildRevealPatch(): the order
   * is revived if the sweep already wrote it off, dispatched to the kitchen if
   * the KDS is on, and its held coupon is finally redeemed (the customer was
   * quoted a discounted total, so the coupon has to be counted).
   */
  async release(id: string, actor: { userId: string; userName?: string | null }) {
    const ref = deliveryOrders().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Order not found');
    const data = doc.data() as DeliveryOrderDoc;
    if (!isAwaitingPayment(data)) {
      throw new AppError(409, 'That order is already visible to staff');
    }

    const wasAutoCancelled = data.status === DeliveryOrderStatus.CANCELLED;
    await ref.update({
      ...(await buildRevealPatch(data)),
      recoveryReleasedAt: FieldValue.serverTimestamp(),
      recoveryReleasedById: actor.userId,
      updatedAt: FieldValue.serverTimestamp(),
    });
    // Held until payment at create(); this is the moment it becomes real.
    // Called with the PRE-update doc — redeemCouponForOrder no-ops on an order
    // that is no longer awaiting payment.
    await deliveryOrderService.redeemCouponForOrder(id, data);

    await statusHistory().add({
      orderId: id,
      status: wasAutoCancelled ? DeliveryOrderStatus.PENDING : data.status,
      notes: 'Unpaid order accepted from Abandoned checkouts — collect payment on fulfilment',
      changedById: actor.userId,
      changedAt: FieldValue.serverTimestamp(),
    });

    const { auditService } = await import('./audit.service.js');
    await auditService.log({
      userId: actor.userId,
      userName: actor.userName ?? null,
      action: 'RELEASE',
      category: 'ABANDONED_CHECKOUTS',
      entityType: 'DELIVERY_ORDER',
      entityId: id,
      details: {
        orderNumber: data.orderNumber,
        total: (data.totalCents ?? 0) / 100,
        revivedFromAutoCancel: wasAutoCancelled,
        isPrivateOrder: data.isPrivateOrder === true,
      },
    });

    const fresh = await ref.get();
    return {
      ...shapeOrder(id, fresh.data() as DeliveryOrderDoc, await loadItems(id)),
      // Where the shop should now look for it.
      landedOn: data.isPrivateOrder === true ? 'PRIVATE_ORDERS' : 'POS',
    };
  },
};
