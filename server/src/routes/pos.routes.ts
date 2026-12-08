import { Router } from 'express';
import { z } from 'zod';
import { PaymentMethod, OrderType } from '../constants/enums.js';
import { posService } from '../services/pos.service.js';
import { deliveryOrderService } from '../services/delivery-order.service.js';
import { smsReceiptService } from '../services/sms-receipt.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { getTenantRoot } from '../lib/tenant-context.js';

const router = Router();

const openSessionSchema = z.object({
  openingCash: z.number().min(0),
});

const closeSessionSchema = z.object({
  closingCash: z.number().min(0),
  closingNotes: z.string().optional(),
});

// Payment input for split payments
const paymentInputSchema = z.object({
  paymentMethod: z.nativeEnum(PaymentMethod),
  amount: z.number().positive(),
  amountTendered: z.number().min(0).optional(),  // For cash payments
  reference: z.string().optional(),               // Card auth code, mobile money ref
});

const createSaleSchema = z.object({
  items: z.array(
    z.object({
      productId: z.string(),
      quantity: z.number().int().positive(),
      modifiers: z.array(
        z.object({
          modifierId: z.string(),
          groupId: z.string(),
        })
      ).optional(),
    })
  ).min(1),
  // New split payment support
  payments: z.array(paymentInputSchema).min(1).optional(),
  // Legacy single payment fields (for backwards compatibility)
  paymentMethod: z.nativeEnum(PaymentMethod).optional(),
  amountPaid: z.number().min(0).optional(),
  discount: z.number().min(0).optional(),
  discountType: z.enum(['PERCENTAGE', 'FIXED']).optional(),
  discountValue: z.number().min(0).optional(),
  notes: z.string().optional(),
  // Optional customer association
  customerId: z.string().optional(),
  newCustomer: z.object({
    name: z.string().min(1),
    phone: z.string().min(1),
    email: z.string().email().optional(),
  }).optional(),
  // Order type (dine-in, take-away, delivery)
  orderType: z.nativeEnum(OrderType).optional(),
  tableNumber: z.string().optional(),
  tableId: z.string().optional(),
  kitchenNotes: z.string().optional(),
}).refine(
  (data) => data.payments || (data.paymentMethod && data.amountPaid !== undefined),
  { message: 'Either payments array or paymentMethod + amountPaid is required' }
);

// GET /api/pos/tax-rates — active tax rates for POS calculation
router.get(
  '/tax-rates',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (_req, res) => {
    // Tax rates live in Firestore (tenants/{id}/tax_rates). The collection is
    // tiny, so filter active + appliesToAll and sort in memory (no index needed).
    const snap = await getTenantRoot().collection('tax_rates').get();
    const rates = snap.docs
      .map((d) => {
        const t = d.data() as {
          name: string;
          code: string | null;
          rate: number;
          computeOrder: number;
          isCompounding: boolean;
          showOnReceipt: boolean;
          isActive: boolean;
          appliesToAll: boolean;
        };
        return { id: d.id, ...t };
      })
      .filter((t) => t.isActive && t.appliesToAll)
      .sort((a, b) => (a.computeOrder ?? 0) - (b.computeOrder ?? 0))
      .map((t) => ({
        id: t.id,
        name: t.name,
        code: t.code,
        rate: t.rate,
        computeOrder: t.computeOrder,
        isCompounding: t.isCompounding,
        showOnReceipt: t.showOnReceipt,
      }));
    res.json({ success: true, data: rates });
  })
);

// GET /api/pos/products
router.get(
  '/products',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const { search, categoryId } = req.query;
    const products = await posService.getProducts(
      search as string,
      categoryId as string
    );
    res.json({ success: true, data: products });
  })
);

// GET /api/pos/categories
router.get(
  '/categories',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (_req, res) => {
    const categories = await posService.getCategories();
    res.json({ success: true, data: categories });
  })
);

// GET /api/pos/sessions/current
router.get(
  '/sessions/current',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const session = await posService.getCurrentSession(req.user!.id);
    res.json({ success: true, data: session });
  })
);

// GET /api/pos/sessions/open
router.get(
  '/sessions/open',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (_req, res) => {
    const session = await posService.getOpenSession();
    res.json({ success: true, data: session });
  })
);

// GET /api/pos/sessions
router.get(
  '/sessions',
  authenticate,
  requirePermission('pos.sessions.view_all'),
  asyncHandler(async (req, res) => {
    const { status, page, limit } = req.query;
    const result = await posService.listSessions({
      status: status as any,
      page: page ? parseInt(page as string, 10) : undefined,
      limit: limit ? parseInt(limit as string, 10) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// POST /api/pos/sessions/open
router.post(
  '/sessions/open',
  authenticate,
  requirePermission('pos.sessions.manage'),
  asyncHandler(async (req, res) => {
    const input = openSessionSchema.parse(req.body);
    const session = await posService.openSession({
      openingCash: input.openingCash,
      userId: req.user!.id,
    });
    res.status(201).json({ success: true, data: session });
  })
);

// POST /api/pos/sessions/:id/close
router.post(
  '/sessions/:id/close',
  authenticate,
  requirePermission('pos.sessions.manage'),
  asyncHandler(async (req, res) => {
    const input = closeSessionSchema.parse(req.body);
    const session = await posService.closeSession({
      sessionId: req.params.id,
      closingCash: input.closingCash,
      closingNotes: input.closingNotes,
      userId: req.user!.id,
    });
    res.json({ success: true, data: session });
  })
);

// POST /api/pos/sales
router.post(
  '/sales',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const input = createSaleSchema.parse(req.body);

    // Get the open session
    const session = await posService.getOpenSession();

    const sale = await posService.createSale({
      ...input,
      userId: req.user!.id,
      sessionId: session?.id,
    });
    res.status(201).json({ success: true, data: sale });
  })
);

// GET /api/pos/sales/:id/receipt
router.get(
  '/sales/:id/receipt',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const receipt = await posService.getReceipt(req.params.id);
    res.json({ success: true, data: receipt });
  })
);

// POST /api/pos/sales/:id/sms-receipt
const smsReceiptSchema = z.object({
  phone: z.string().min(10).max(15),
});

router.post(
  '/sales/:id/sms-receipt',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const { phone } = smsReceiptSchema.parse(req.body);
    const result = await smsReceiptService.sendReceipt({
      saleId: req.params.id,
      phone,
      userId: req.user!.id,
    });
    res.json({ success: true, data: result });
  })
);

// ─── Online orders (public storefront) handled from the POS register ──────
// These live under /pos so cashiers (pos.access) can settle/close public
// orders without needing the broader delivery.* permissions.

// GET /api/pos/online-orders — open public orders awaiting the cashier.
router.get(
  '/online-orders',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (_req, res) => {
    const orders = await deliveryOrderService.listOpenOnline();
    res.json({ success: true, data: orders });
  })
);

// POST /api/pos/online-orders/:id/settle — take payment + convert to a sale.
//
// Payment details are optional because a fully prepaid order has nothing left to
// collect; the service requires them whenever a balance IS due (and rejects an
// underpayment), so the guard lives where it can see the money.
//
// `items` is the cashier's edited line-up from the register — QUANTITIES ONLY.
// Prices are decided server-side (quoted price for a product that was on the
// order, live catalog price for one added at the counter), so this endpoint can
// never be talked into selling at a price the caller made up. A line carrying
// `orderItemId` is the order line it came from, so its options and note survive
// the edit; an older app omits it and sends one line per product.
const settleOnlineSchema = z.object({
  payments: z.array(paymentInputSchema).min(1).optional(),
  paymentMethod: z.nativeEnum(PaymentMethod).optional(),
  amountPaid: z.number().min(0).optional(),
  orderType: z.nativeEnum(OrderType).optional(),
  tableId: z.string().optional(),
  items: z
    .array(
      z.object({
        orderItemId: z.string().min(1).optional(),
        productId: z.string().min(1),
        quantity: z.number().positive(),
      })
    )
    .min(1)
    .optional(),
  // The cashier answered "close it anyway" to the KITCHEN_NOT_READY confirm.
  // Optional and defaulting to absent, so a caller that doesn't know about the
  // gate gets refused rather than closing an uncooked order silently.
  closeUnfinishedKitchen: z.boolean().optional(),
});

router.post(
  '/online-orders/:id/settle',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const input = settleOnlineSchema.parse(req.body);
    const session = await posService.getOpenSession();
    const sale = await posService.settleOnlineOrder({
      ...input,
      deliveryOrderId: req.params.id as string,
      userId: req.user!.id,
      sessionId: session?.id,
    });
    res.status(201).json({ success: true, data: sale });
  })
);

// POST /api/pos/online-orders/:id/accept — the counter takes the order on
// (PENDING → CONFIRMED). Fired when the cashier opens it in the register; the
// order is not charged or closed by this, it just stops looking unattended to
// the customer watching their order. Idempotent, so a re-focused tab is free.
router.post(
  '/online-orders/:id/accept',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const order = await deliveryOrderService.acceptOnline(req.params.id as string, req.user!.id);
    res.json({ success: true, data: order });
  })
);

// POST /api/pos/online-orders/:id/complete — close an already-paid (prepaid)
// online order without creating a sale.
//
// Takes the same `closeUnfinishedKitchen` acknowledgement as settle: prepaid or
// not, the food still has to be cooked before the ticket is cleared.
const completeOnlineSchema = z.object({
  closeUnfinishedKitchen: z.boolean().optional(),
});

router.post(
  '/online-orders/:id/complete',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const { closeUnfinishedKitchen } = completeOnlineSchema.parse(req.body ?? {});
    const order = await deliveryOrderService.completeOnline(
      req.params.id as string,
      req.user!.id,
      { closeUnfinishedKitchen }
    );
    res.json({ success: true, data: order });
  })
);

// POST /api/pos/online-orders/:id/dismiss — soft-remove an UNPAID online order
// the customer walked away from (cancels it, dropping it off the list). Paid
// orders are refused — those need the cancel-and-refund flow.
router.post(
  '/online-orders/:id/dismiss',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const order = await deliveryOrderService.dismissOnline(req.params.id as string, req.user!.id);
    res.json({ success: true, data: order });
  })
);

// POST /api/pos/online-orders/:id/restore — undo a dismiss, putting the order
// back on the cashier's list.
router.post(
  '/online-orders/:id/restore',
  authenticate,
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const order = await deliveryOrderService.reopenOnlineDismissed(
      req.params.id as string,
      req.user!.id
    );
    res.json({ success: true, data: order });
  })
);

export default router;
