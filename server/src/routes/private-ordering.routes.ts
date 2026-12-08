import { Router } from 'express';
import { z } from 'zod';
import { asyncHandler } from '../middleware/errorHandler.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { privateLinkService, WEEKDAY_KEYS } from '../services/private-link.service.js';
import { privateOrderConfigService } from '../services/private-order-config.service.js';
import { privateOrderCancelService } from '../services/private-order-cancel.service.js';
import { deliveryOrderService } from '../services/delivery-order.service.js';
import { getTenantSlug, getTenantPublicBaseUrl } from '../lib/tenant-context.js';

/**
 * Admin API for the private (link-only) pre-ordering module: module config +
 * refund policy, link management (with availability rules and per-date
 * overrides), the orders-by-day calendar, and refund follow-up actions.
 * Status changes on individual orders go through the existing
 * /delivery-orders routes — private orders ARE delivery orders.
 */

const router = Router();

const cutoffSchema = z.object({
  daysBefore: z.number().int().min(0).max(30),
  time: z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/),
});

const dayRuleSchema = z.object({
  enabled: z.boolean(),
  orderCutoff: cutoffSchema,
  cancelCutoff: cutoffSchema,
  menuProductIds: z.array(z.string().min(1)).nullable(),
});

const availabilitySchema = z.object(
  Object.fromEntries(WEEKDAY_KEYS.map((k) => [k, dayRuleSchema])) as Record<
    (typeof WEEKDAY_KEYS)[number],
    typeof dayRuleSchema
  >
);

const checkoutFormSchema = z.object({
  email: z.object({ enabled: z.boolean(), required: z.boolean() }),
  notes: z.object({ enabled: z.boolean(), required: z.boolean() }),
  deliveryZone: z
    .object({ enabled: z.boolean(), required: z.boolean() })
    .optional(),
  customFields: z
    .array(
      z.object({
        id: z.string().min(1),
        label: z.string().min(1).max(120),
        type: z.enum(['TEXT', 'NUMBER', 'SELECT', 'CHECKBOX']),
        required: z.boolean(),
        options: z.array(z.string().min(1).max(120)).max(30).optional(),
        enabled: z.boolean(),
        sortOrder: z.number().int(),
      })
    )
    .max(20),
});

const notificationChannelSchema = z.object({
  enabled: z.boolean(),
  template: z.string().max(640).nullable(),
});

const notificationsSchema = z.object({
  sms: notificationChannelSchema,
  email: notificationChannelSchema,
});

const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

function linkUrl(token: string) {
  const baseUrl = getTenantPublicBaseUrl();
  return `${baseUrl}/p/${getTenantSlug()}/${token}`;
}

// ==================== Module config ====================

// GET /api/private-ordering/config
router.get(
  '/config',
  requirePermission('private_orders.view'),
  asyncHandler(async (_req, res) => {
    const config = await privateOrderConfigService.get();
    res.json({ success: true, data: config });
  })
);

// PUT /api/private-ordering/config
router.put(
  '/config',
  requirePermission('private_orders.manage'),
  asyncHandler(async (req, res) => {
    const input = z
      .object({
        enabled: z.boolean().optional(),
        payLaterEnabled: z.boolean().optional(),
        onlinePayEnabled: z.boolean().optional(),
        refundPolicy: z
          .object({
            beforeCutoffPct: z.number().min(0).max(100),
            afterCutoffPct: z.number().min(0).max(100),
            selfCancelUntil: cutoffSchema,
            storeCreditEnabled: z.boolean().optional(),
            storeCreditPct: z.number().min(0).max(100).optional(),
          })
          .optional(),
        checkoutForm: checkoutFormSchema.optional(),
        notifications: notificationsSchema.optional(),
        preorderKitchenLeadHours: z.number().min(0).max(168).optional(),
      })
      .parse(req.body);
    const config = await privateOrderConfigService.update(input);
    res.json({ success: true, data: config });
  })
);

// ==================== Links ====================

// GET /api/private-ordering/links
router.get(
  '/links',
  requirePermission('private_orders.view'),
  asyncHandler(async (_req, res) => {
    const links = await privateLinkService.list();
    res.json({
      success: true,
      data: links.map((l) => ({ ...l, url: linkUrl(l.token) })),
    });
  })
);

// POST /api/private-ordering/links
router.post(
  '/links',
  requirePermission('private_orders.manage'),
  asyncHandler(async (req, res) => {
    const input = z
      .object({ name: z.string().min(1), branchId: z.string().nullable().optional() })
      .parse(req.body);
    const link = await privateLinkService.create(input, req.user!.id);
    res.status(201).json({ success: true, data: { ...link, url: linkUrl(link.token) } });
  })
);

// PATCH /api/private-ordering/links/:id
router.patch(
  '/links/:id',
  requirePermission('private_orders.manage'),
  asyncHandler(async (req, res) => {
    const input = z
      .object({
        name: z.string().min(1).optional(),
        isActive: z.boolean().optional(),
        branchId: z.string().nullable().optional(),
        availability: availabilitySchema.optional(),
        // null clears the per-link form back to the tenant default.
        checkoutForm: checkoutFormSchema.nullable().optional(),
      })
      .parse(req.body);
    const link = await privateLinkService.update(req.params.id, input);
    res.json({ success: true, data: { ...link, url: linkUrl(link.token) } });
  })
);

// GET /api/private-ordering/links/:id/overrides?from=YYYY-MM-DD&to=YYYY-MM-DD
router.get(
  '/links/:id/overrides',
  requirePermission('private_orders.view'),
  asyncHandler(async (req, res) => {
    const { from, to } = z
      .object({ from: z.string().regex(DATE_RE), to: z.string().regex(DATE_RE) })
      .parse(req.query);
    const overrides = await privateLinkService.listOverrides(req.params.id, from, to);
    res.json({ success: true, data: overrides });
  })
);

// PUT /api/private-ordering/links/:id/overrides/:date
// Body: partial day rule (+ closed flag), or null to clear the override.
router.put(
  '/links/:id/overrides/:date',
  requirePermission('private_orders.manage'),
  asyncHandler(async (req, res) => {
    const override =
      req.body === null || req.body?.clear === true
        ? null
        : z
            .object({
              closed: z.boolean().optional(),
              enabled: z.boolean().optional(),
              orderCutoff: cutoffSchema.optional(),
              cancelCutoff: cutoffSchema.optional(),
              menuProductIds: z.array(z.string().min(1)).nullable().optional(),
            })
            .parse(req.body);
    const result = await privateLinkService.setOverride(req.params.id, req.params.date, override);
    res.json({ success: true, data: result });
  })
);

// POST /api/private-ordering/links/:id/overrides/duplicate
// Copy one week's per-date overrides onto another week (same weekday offsets).
router.post(
  '/links/:id/overrides/duplicate',
  requirePermission('private_orders.manage'),
  asyncHandler(async (req, res) => {
    const { fromWeekStart, toWeekStart } = z
      .object({
        fromWeekStart: z.string().regex(DATE_RE),
        toWeekStart: z.string().regex(DATE_RE),
      })
      .parse(req.body);
    const result = await privateLinkService.duplicateWeek(
      req.params.id,
      fromWeekStart,
      toWeekStart,
    );
    res.json({ success: true, data: result });
  })
);

// ==================== Orders by day ====================

// GET /api/private-ordering/orders?month=YYYY-MM[&linkId][&date=YYYY-MM-DD]
// Pre-orders grouped by their delivery day — the admin calendar view.
router.get(
  '/orders',
  requirePermission('private_orders.view'),
  asyncHandler(async (req, res) => {
    const params = z
      .object({
        month: z.string().regex(/^\d{4}-(0[1-9]|1[0-2])$/).optional(),
        date: z.string().regex(DATE_RE).optional(),
        linkId: z.string().optional(),
      })
      .refine((p) => p.month || p.date, { message: 'month or date is required' })
      .parse(req.query);

    let from: string;
    let to: string;
    if (params.date) {
      from = params.date;
      to = params.date;
    } else {
      const [y, m] = params.month!.split('-').map(Number);
      const daysInMonth = new Date(Date.UTC(y, m, 0)).getUTCDate();
      from = `${params.month}-01`;
      to = `${params.month}-${String(daysInMonth).padStart(2, '0')}`;
    }

    const orders = await deliveryOrderService.listPrivateOrders({
      from,
      to,
      linkId: params.linkId,
    });

    const byDay = new Map<string, typeof orders>();
    for (const order of orders) {
      const date = (order as any).deliveryDate as string;
      if (!byDay.has(date)) byDay.set(date, []);
      byDay.get(date)!.push(order);
    }

    const days = Array.from(byDay.entries()).map(([date, dayOrders]) => ({
      date,
      counts: {
        total: dayOrders.length,
        active: dayOrders.filter(
          (o) => o.status !== 'CANCELLED' && o.status !== 'DELIVERED'
        ).length,
        cancelled: dayOrders.filter((o) => o.status === 'CANCELLED').length,
      },
      totals: {
        // Cancelled orders don't count toward the day's expected revenue.
        amount: dayOrders
          .filter((o) => o.status !== 'CANCELLED')
          .reduce((sum, o) => sum + Number(o.total), 0),
      },
      orders: dayOrders,
    }));

    res.json({ success: true, data: { from, to, days } });
  })
);

// ==================== Cancellation & refund follow-up ====================

// POST /api/private-ordering/orders/:id/cancel
// Staff cancellation — not bound by the customer refund-policy windows; staff
// pick the refund percentage (default 100% of what was paid). Paid orders run
// the automatic Paystack refund with the usual REFUND_PENDING fallback.
router.post(
  '/orders/:id/cancel',
  requirePermission('private_orders.manage'),
  asyncHandler(async (req, res) => {
    const input = z
      .object({
        refundPct: z.number().min(0).max(100).default(100),
        reason: z.string().max(300).optional(),
        // Issue store credit instead of a cash refund. `creditAmount` (major
        // units) defaults to the full amount paid when omitted.
        storeCredit: z.boolean().optional(),
        creditAmount: z.number().min(0).optional(),
      })
      .parse(req.body ?? {});
    const result = await privateOrderCancelService.cancelByStaff(
      req.params.id,
      req.user!.id,
      input.refundPct,
      input.reason,
      input.storeCredit
        ? {
            storeCredit: true,
            creditCents:
              input.creditAmount !== undefined
                ? Math.round(input.creditAmount * 100)
                : undefined,
          }
        : undefined
    );
    res.json({
      success: true,
      data: {
        order: result.order,
        refundAmount: result.refundCents / 100,
        refunded: result.refunded,
        storeCreditAmount: result.creditCents / 100,
      },
    });
  })
);

// POST /api/private-ordering/orders/:id/refund/retry
router.post(
  '/orders/:id/refund/retry',
  requirePermission('private_orders.manage'),
  asyncHandler(async (req, res) => {
    const result = await privateOrderCancelService.retryRefund(req.params.id);
    res.json({ success: true, data: result });
  })
);

// POST /api/private-ordering/orders/:id/refund/mark-manual
router.post(
  '/orders/:id/refund/mark-manual',
  requirePermission('private_orders.manage'),
  asyncHandler(async (req, res) => {
    const order = await privateOrderCancelService.markManualRefund(req.params.id);
    res.json({ success: true, data: order });
  })
);

export default router;
