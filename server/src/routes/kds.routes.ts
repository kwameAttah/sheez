import { Router } from 'express';
import { z } from 'zod';
import { KitchenStatus, OrderType } from '../constants/enums.js';
import { kdsService } from '../services/kds.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler, AppError } from '../middleware/errorHandler.js';

const router = Router();

const updateStatusSchema = z.object({
  status: z.nativeEnum(KitchenStatus),
});

// GET /api/kds/orders
router.get(
  '/orders',
  authenticate,
  requirePermission('kds.access'),
  asyncHandler(async (req, res) => {
    const { status, orderType, limit, date } = req.query;

    // Parse status - can be comma-separated for multiple statuses
    let statusFilter: KitchenStatus | KitchenStatus[] | undefined;
    if (status) {
      const statuses = (status as string).split(',') as KitchenStatus[];
      statusFilter = statuses.length === 1 ? statuses[0] : statuses;
    }

    // History view: a single `date=YYYY-MM-DD` bounds the query to that calendar
    // day (server tz). Without it, getOrders returns the active board (today).
    let since: Date | undefined;
    let until: Date | undefined;
    if (date) {
      since = new Date(`${date as string}T00:00:00`);
      until = new Date(`${date as string}T23:59:59.999`);
      if (isNaN(since.getTime()) || isNaN(until.getTime())) {
        throw new AppError(400, 'Invalid date');
      }
    }

    const orders = await kdsService.getOrders({
      status: statusFilter,
      orderType: orderType as OrderType | undefined,
      limit: limit ? parseInt(limit as string) : undefined,
      since,
      until,
    });

    res.json({ success: true, data: orders });
  })
);

const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;
const MONTH_RE = /^\d{4}-(0[1-9]|1[0-2])$/;

// GET /api/kds/scheduled?date=YYYY-MM-DD
// A single delivery-day's pre-orders shaped as kitchen tickets (including ones
// not yet fired). Powers the Kitchen Display "Scheduled" view.
router.get(
  '/scheduled',
  authenticate,
  requirePermission('kds.access'),
  asyncHandler(async (req, res) => {
    const date = req.query.date as string | undefined;
    if (!date || !DATE_RE.test(date)) {
      throw new AppError(400, 'A valid date=YYYY-MM-DD is required');
    }
    const orders = await kdsService.getScheduled({ date });
    res.json({ success: true, data: orders });
  })
);

// GET /api/kds/scheduled/calendar?month=YYYY-MM
// Per-day pre-order counts for the month — drives the Scheduled calendar + day strip.
router.get(
  '/scheduled/calendar',
  authenticate,
  requirePermission('kds.access'),
  asyncHandler(async (req, res) => {
    const month = req.query.month as string | undefined;
    if (!month || !MONTH_RE.test(month)) {
      throw new AppError(400, 'A valid month=YYYY-MM is required');
    }
    const [y, m] = month.split('-').map(Number);
    const daysInMonth = new Date(Date.UTC(y, m, 0)).getUTCDate();
    const from = `${month}-01`;
    const to = `${month}-${String(daysInMonth).padStart(2, '0')}`;
    const days = await kdsService.getScheduledCalendar({ from, to });
    res.json({ success: true, data: { month, days } });
  })
);

// GET /api/kds/orders/:id
router.get(
  '/orders/:id',
  authenticate,
  requirePermission('kds.access'),
  asyncHandler(async (req, res) => {
    const source = req.query.source as string | undefined;
    const order = await kdsService.getOrderById(req.params.id as string, source);
    res.json({ success: true, data: order });
  })
);

// PATCH /api/kds/orders/:id/status
router.patch(
  '/orders/:id/status',
  authenticate,
  requirePermission('kds.access'),
  asyncHandler(async (req, res) => {
    const { status } = updateStatusSchema.parse(req.body);
    const source = req.query.source as string | undefined;
    const order = await kdsService.updateStatus(req.params.id as string, status, source);
    res.json({ success: true, data: order });
  })
);

// POST /api/kds/orders/:id/ready (shortcut)
router.post(
  '/orders/:id/ready',
  authenticate,
  requirePermission('kds.access'),
  asyncHandler(async (req, res) => {
    const source = req.query.source as string | undefined;
    const order = await kdsService.markReady(req.params.id as string, source);
    res.json({ success: true, data: order });
  })
);

// POST /api/kds/orders/:id/clear (remove one ticket from the board → History)
router.post(
  '/orders/:id/clear',
  authenticate,
  requirePermission('kds.access'),
  asyncHandler(async (req, res) => {
    const source =
      (req.body?.source as string | undefined) ?? (req.query.source as string | undefined);
    const order = await kdsService.clearOrder(req.params.id as string, source, {
      id: req.user!.id,
      name: req.user!.name ?? '',
    });
    res.json({ success: true, data: order });
  })
);

// POST /api/kds/clear (bulk clear the board → History)
const bulkClearSchema = z.object({
  scope: z.enum(['olderThanToday', 'allActive']),
});
router.post(
  '/clear',
  authenticate,
  requirePermission('kds.access'),
  asyncHandler(async (req, res) => {
    const { scope } = bulkClearSchema.parse(req.body);
    const result = await kdsService.bulkClear({
      scope,
      user: { id: req.user!.id, name: req.user!.name ?? '' },
    });
    res.json({ success: true, data: result });
  })
);

// GET /api/kds/stats
router.get(
  '/stats',
  authenticate,
  requirePermission('kds.access'),
  asyncHandler(async (_req, res) => {
    const stats = await kdsService.getStats();
    res.json({ success: true, data: stats });
  })
);

export default router;
