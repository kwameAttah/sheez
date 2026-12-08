import { Router } from 'express';
import { reportsService } from '../services/reports.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';
import { billingContextService } from '../services/billing-context.service.js';

const router = Router();

// All report endpoints require authentication + reports.view permission
router.use(authenticate, requirePermission('reports.view'));

// ==================== BRANCHES ====================

// Cross-branch comparison (revenue/orders/avg/voids per branch). Requires the
// view_all permission on top of reports.view.
router.get(
  '/branch-comparison',
  requirePermission('branches.view_all'),
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query as { startDate?: string; endDate?: string };
    const data = await reportsService.branchComparison(startDate, endDate);
    res.json({ success: true, data });
  })
);

// ==================== SALES ====================

// The Performance report: time buckets + a per-source split, counting ORDERS
// (paid or not) as well as revenue. `granularity` follows the period the user
// picked — hourly for a day, daily for a week or month, monthly for a year —
// so the chart always has a readable number of columns instead of 365.
router.get(
  '/performance',
  asyncHandler(async (req, res) => {
    const { startDate, endDate, granularity } = req.query as Record<string, string>;
    const g = ['hourly', 'daily', 'weekly', 'monthly'].includes(granularity) ? granularity : 'daily';
    const data = await reportsService.performance(startDate, endDate, g);
    res.json({ success: true, data });
  })
);

router.get(
  '/sales/heatmap',
  asyncHandler(async (req, res) => {
    const year = req.query.year ? parseInt(req.query.year as string, 10) : new Date().getFullYear();
    const metric = (req.query.metric as string) === 'count' ? 'count' : 'revenue';
    const data = await reportsService.salesHeatmap(year, metric);
    res.json({ success: true, data });
  })
);

router.get(
  '/sales/trends',
  asyncHandler(async (req, res) => {
    const { startDate, endDate, granularity, comparePrior } = req.query as Record<string, string>;
    const data = await reportsService.salesTrends(startDate, endDate, granularity, comparePrior === 'true');
    res.json({ success: true, data });
  })
);

router.get(
  '/sales/by-category',
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query as Record<string, string>;
    const data = await reportsService.salesByCategory(startDate, endDate);
    res.json({ success: true, data });
  })
);

// Pre-order (link-only) revenue for the period — not part of POS `sales`, so it
// is reported separately and folded into the P&L view alongside sales revenue.
router.get(
  '/pre-orders/revenue',
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query as Record<string, string>;
    const data = await reportsService.preOrderRevenue(startDate, endDate);
    res.json({ success: true, data });
  })
);

router.get(
  '/sales/by-product',
  asyncHandler(async (req, res) => {
    const { startDate, endDate, sortBy, order } = req.query as Record<string, string>;
    const limit = req.query.limit ? parseInt(req.query.limit as string, 10) : 50;
    const data = await reportsService.salesByProduct(startDate, endDate, sortBy, order, limit);
    res.json({ success: true, data });
  })
);

router.get(
  '/sales/payment-methods',
  asyncHandler(async (req, res) => {
    const { startDate, endDate, granularity } = req.query as Record<string, string>;
    const data = await reportsService.paymentMethods(startDate, endDate, granularity);
    res.json({ success: true, data });
  })
);

router.get(
  '/sales/order-types',
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query as Record<string, string>;
    const data = await reportsService.orderTypes(startDate, endDate);
    res.json({ success: true, data });
  })
);

router.get(
  '/sales/discounts',
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query as Record<string, string>;
    const data = await reportsService.discounts(startDate, endDate);
    res.json({ success: true, data });
  })
);

router.get(
  '/sales/voids',
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query as Record<string, string>;
    const data = await reportsService.voids(startDate, endDate);
    res.json({ success: true, data });
  })
);

// ==================== INVENTORY ====================

router.get(
  '/inventory/valuation',
  asyncHandler(async (req, res) => {
    const categoryId = req.query.categoryId as string | undefined;
    const data = await reportsService.stockValuation(categoryId);
    res.json({ success: true, data });
  })
);

router.get(
  '/inventory/movement',
  asyncHandler(async (req, res) => {
    const { startDate, endDate, productId } = req.query as Record<string, string>;
    const data = await reportsService.stockMovement(startDate, endDate, productId);
    res.json({ success: true, data });
  })
);

router.get(
  '/inventory/low-stock',
  asyncHandler(async (_req, res) => {
    const data = await reportsService.lowStock();
    res.json({ success: true, data });
  })
);

// ==================== CUSTOMERS ====================

router.get(
  '/customers/top',
  asyncHandler(async (req, res) => {
    const { startDate, endDate, sortBy } = req.query as Record<string, string>;
    const limit = req.query.limit ? parseInt(req.query.limit as string, 10) : 50;
    const data = await reportsService.topCustomers(startDate, endDate, sortBy, limit);
    res.json({ success: true, data });
  })
);

router.get(
  '/customers/growth',
  asyncHandler(async (req, res) => {
    const { startDate, endDate, granularity } = req.query as Record<string, string>;
    const data = await reportsService.customerGrowth(startDate, endDate, granularity);
    res.json({ success: true, data });
  })
);

router.get(
  '/customers/retention',
  asyncHandler(async (req, res) => {
    const activeDays = req.query.activeDays ? parseInt(req.query.activeDays as string, 10) : 90;
    const data = await reportsService.customerRetention(activeDays);
    res.json({ success: true, data });
  })
);

router.get(
  '/customers/tier-distribution',
  asyncHandler(async (_req, res) => {
    const data = await reportsService.tierDistribution();
    res.json({ success: true, data });
  })
);

// ==================== STAFF ====================

router.get(
  '/staff/cashier-sales',
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query as Record<string, string>;
    const data = await reportsService.cashierSales(startDate, endDate);
    res.json({ success: true, data });
  })
);

router.get(
  '/staff/session-reconciliation',
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query as Record<string, string>;
    const data = await reportsService.sessionReconciliation(startDate, endDate);
    res.json({ success: true, data });
  })
);

// GET /api/reports/session/:sessionId — full shift / Z-report for one POS
// session (sales scoped by sessionId, so a cross-midnight shift is one report).
router.get(
  '/session/:sessionId',
  asyncHandler(async (req, res) => {
    const data = await reportsService.sessionReport(req.params.sessionId as string);
    res.json({ success: true, data });
  })
);

// ==================== KITCHEN ====================

router.get(
  '/kitchen/waste',
  asyncHandler(async (req, res) => {
    const { startDate, endDate, kitchenId } = req.query as Record<string, string>;
    const data = await reportsService.wasteReport(startDate, endDate, kitchenId);
    res.json({ success: true, data });
  })
);

router.get(
  '/kitchen/food-cost',
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query as Record<string, string>;
    const data = await reportsService.foodCost(startDate, endDate);
    res.json({ success: true, data });
  })
);

// ==================== EXPORT TOKEN (Credit billing) ====================

// POST /api/reports/export-token — debit credits for report export (CREDIT tenants only)
router.post(
  '/export-token',
  asyncHandler(async (req: any, res) => {
    const reportName = (req.body.reportName as string) || 'report';
    await billingContextService.debitIfCredit(
      req.tenantId,
      'REPORT_EXPORT',
      `Report export: ${reportName}`,
      reportName,
      req.user!.id,
    );
    res.json({ success: true, data: { allowed: true } });
  })
);

export default router;
