import { Router } from 'express';
import { UserRole } from '../constants/enums.js';
import { dashboardService } from '../services/dashboard.service.js';
import { permissionService } from '../services/permission.service.js';
import { reportsService } from '../services/reports.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import {
  DASHBOARD_DRILLDOWN_GUARDS,
  filterDashboardStats,
} from '../lib/dashboard-visibility.js';

const router = Router();

// GET /api/dashboard
// NOT gated on dashboard.view: every signed-in user is redirected to /dashboard
// as their home (see app_router.dart), so guarding the endpoint would 403 a
// cashier on their own landing screen. Instead each figure is stripped per the
// caller's dashboard.* keys before it leaves the server — a role holding none of
// them just gets an empty shell. Client card-hiding is UX; THIS is the access
// control (it also plugs the old leak where drivers/kitchen saw full takings).
router.get(
  '/',
  authenticate,
  asyncHandler(async (req, res) => {
    const [stats, keys] = await Promise.all([
      dashboardService.getStats(),
      permissionService.getRolePermissions(req.user!.role),
    ]);
    res.json({ success: true, data: filterDashboardStats(stats, new Set(keys)) });
  })
);

// ---------------------------------------------------------------------------
// Stat-card drill-downs. Every dashboard stat card is tappable and opens the
// detail behind its figure; these are the endpoints those sheets read.
//
// Each is guarded by the SAME dashboard.* key as the card (see
// DASHBOARD_DRILLDOWN_GUARDS) — never by the permission of the page the detail
// resembles. A CASHIER holds `dashboard.sales_today` but not necessarily
// `sales.view`, so guarding /today on `sales.view` would 403 them on a card
// they are looking at. The figures returned are the card's own number
// decomposed, which the guard has already cleared them to see.
// ---------------------------------------------------------------------------

// Roles that see the whole store's individual sales — same list as GET /api/sales.
const SEES_ALL_SALES: readonly UserRole[] = [
  UserRole.SYSTEM_ADMIN,
  UserRole.OWNER,
  UserRole.ADMIN,
  UserRole.MANAGER,
];

// GET /api/dashboard/today — detail behind "Today's sales" / "Transactions"
router.get(
  '/today',
  authenticate,
  requirePermission(DASHBOARD_DRILLDOWN_GUARDS['/today']),
  asyncHandler(async (req, res) => {
    // The aggregates are store-wide (they decompose the card). The itemised
    // receipts follow the sales rules instead: `sales.view` to see any at all,
    // and non-managers see only their own — exactly what GET /api/sales does,
    // so this sheet can't become a side door around that scoping.
    const canSeeSales = await permissionService.hasPermission(req.user!.role, 'sales.view');
    const receipts = !canSeeSales
      ? 'none'
      : SEES_ALL_SALES.includes(req.user!.role as UserRole)
        ? 'all'
        : 'own';

    const data = await dashboardService.getTodayBreakdown({
      receipts,
      userId: req.user!.id,
      limit: req.query.limit ? parseInt(req.query.limit as string, 10) : undefined,
    });
    res.json({ success: true, data });
  })
);

// GET /api/dashboard/week — detail behind "This week"
router.get(
  '/week',
  authenticate,
  requirePermission(DASHBOARD_DRILLDOWN_GUARDS['/week']),
  asyncHandler(async (_req, res) => {
    const data = await dashboardService.getWeekBreakdown();
    res.json({ success: true, data });
  })
);

// GET /api/dashboard/low-stock — detail behind "Low stock"
router.get(
  '/low-stock',
  authenticate,
  requirePermission(DASHBOARD_DRILLDOWN_GUARDS['/low-stock']),
  asyncHandler(async (req, res) => {
    // Same list the Stock report renders (and the same source the card counts:
    // per-branch levels under PER_BRANCH stock, the maintained markers under
    // SHARED), so the two can never tell different stories.
    const items = await reportsService.lowStock();
    const limit = req.query.limit ? parseInt(req.query.limit as string, 10) : 100;
    res.json({
      success: true,
      data: { count: items.length, items: items.slice(0, limit) },
    });
  })
);

// GET /api/dashboard/sales-chart
router.get(
  '/sales-chart',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const days = req.query.days ? parseInt(req.query.days as string, 10) : 7;
    const chart = await dashboardService.getSalesChart(days);
    res.json({ success: true, data: chart });
  })
);

// GET /api/dashboard/top-products
// Gated by its own dashboard key (not reports.view) so a tenant can show the
// top-products widget on the dashboard independently of full Reports access.
router.get(
  '/top-products',
  authenticate,
  requirePermission('dashboard.top_products'),
  asyncHandler(async (req, res) => {
    const limit = req.query.limit ? parseInt(req.query.limit as string, 10) : 10;
    const days = req.query.days ? parseInt(req.query.days as string, 10) : 30;
    const topProducts = await dashboardService.getTopProducts(limit, days);
    res.json({ success: true, data: topProducts });
  })
);

// GET /api/dashboard/payment-breakdown
router.get(
  '/payment-breakdown',
  authenticate,
  requirePermission('reports.view'),
  asyncHandler(async (req, res) => {
    const days = req.query.days ? parseInt(req.query.days as string, 10) : 30;
    const breakdown = await dashboardService.getPaymentMethodBreakdown(days);
    res.json({ success: true, data: breakdown });
  })
);

export default router;
