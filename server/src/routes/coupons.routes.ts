import { Router } from 'express';
import { z } from 'zod';
import { couponService } from '../services/coupon.service.js';
import { couponReportService } from '../services/coupon-report.service.js';
import { authenticate } from '../middleware/auth.js';
import { requirePermission } from '../middleware/permissionGuard.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

// All coupon routes require authentication
router.use(authenticate);

// ────────── Validation schemas ──────────

const couponTypeEnum = z.enum(['FIXED_AMOUNT', 'PERCENTAGE', 'FREE_ITEM', 'DELIVERY_FEE']);
const couponStatusEnum = z.enum(['DRAFT', 'ACTIVE', 'PAUSED', 'EXPIRED', 'ARCHIVED']);
const couponChannelEnum = z.enum(['POS', 'ONLINE', 'ALL']);
const couponAppliesToEnum = z.enum(['ORDER_ITEMS', 'DELIVERY_FEE', 'ENTIRE_ORDER']);
const audienceTypeEnum = z.enum(['ALL', 'TIERS', 'SEGMENTS', 'CUSTOMERS']);

const createCouponSchema = z.object({
  code: z.string().optional(),
  name: z.string().min(1, 'Name is required'),
  description: z.string().optional(),
  type: couponTypeEnum,
  value: z.number().min(0),
  maxDiscountCap: z.number().min(0).optional(),
  freeItemProductId: z.string().optional(),
  freeItemQuantity: z.number().int().min(1).optional(),
  startDate: z.string().min(1, 'Start date is required'),
  endDate: z.string().optional(),
  timezone: z.string().optional(),
  maxRedemptions: z.number().int().min(1).optional(),
  maxPerCustomer: z.number().int().min(1).optional(),
  maxPerPhone: z.number().int().min(1).optional(),
  maxPerOrder: z.number().int().min(1).optional(),
  audienceType: audienceTypeEnum.optional(),
  audienceTierIds: z.array(z.string()).optional(),
  audienceSegmentIds: z.array(z.string()).optional(),
  audienceCustomerIds: z.array(z.string()).optional(),
  minSpend: z.number().min(0).optional(),
  minQuantity: z.number().int().min(1).optional(),
  eligibleProductIds: z.array(z.string()).optional(),
  excludedProductIds: z.array(z.string()).optional(),
  eligibleCategoryIds: z.array(z.string()).optional(),
  excludedCategoryIds: z.array(z.string()).optional(),
  channel: couponChannelEnum.optional(),
  appliesTo: couponAppliesToEnum.optional(),
  isStackable: z.boolean().optional(),
});

const updateCouponSchema = z.object({
  name: z.string().min(1).optional(),
  description: z.string().optional(),
  type: couponTypeEnum.optional(),
  value: z.number().min(0).optional(),
  maxDiscountCap: z.number().min(0).nullable().optional(),
  freeItemProductId: z.string().nullable().optional(),
  freeItemQuantity: z.number().int().min(1).optional(),
  startDate: z.string().optional(),
  endDate: z.string().nullable().optional(),
  timezone: z.string().optional(),
  maxRedemptions: z.number().int().min(1).nullable().optional(),
  maxPerCustomer: z.number().int().min(1).nullable().optional(),
  maxPerPhone: z.number().int().min(1).nullable().optional(),
  maxPerOrder: z.number().int().min(1).optional(),
  audienceType: audienceTypeEnum.optional(),
  audienceTierIds: z.array(z.string()).optional(),
  audienceSegmentIds: z.array(z.string()).optional(),
  audienceCustomerIds: z.array(z.string()).optional(),
  minSpend: z.number().min(0).nullable().optional(),
  minQuantity: z.number().int().min(1).nullable().optional(),
  eligibleProductIds: z.array(z.string()).optional(),
  excludedProductIds: z.array(z.string()).optional(),
  eligibleCategoryIds: z.array(z.string()).optional(),
  excludedCategoryIds: z.array(z.string()).optional(),
  channel: couponChannelEnum.optional(),
  appliesTo: couponAppliesToEnum.optional(),
  isStackable: z.boolean().optional(),
});

const validateCouponSchema = z.object({
  code: z.string().min(1, 'Coupon code is required'),
  customerId: z.string().optional(),
  customerPhone: z.string().optional(),
  cartSubtotal: z.number().optional(),
  cartItemCount: z.number().int().optional(),
  cartProductIds: z.array(z.string()).optional(),
  cartCategoryIds: z.array(z.string()).optional(),
  hasManualDiscount: z.boolean().optional(),
  deliveryFee: z.number().optional(),
  cartItems: z
    .array(
      z.object({
        productId: z.string().optional(),
        categoryId: z.string().nullable().optional(),
        lineTotal: z.number(),
        quantity: z.number().int().optional(),
      })
    )
    .optional(),
});

// ────────── Static routes BEFORE /:id ──────────

// GET /api/coupons - List coupons
router.get(
  '/',
  requirePermission('coupons.view'),
  asyncHandler(async (req, res) => {
    const { status, type, channel, search, page, limit } = req.query;
    const result = await couponService.list({
      status: status as any,
      type: type as any,
      channel: channel as any,
      search: search as string,
      page: page ? Number(page) : undefined,
      limit: limit ? Number(limit) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/coupons/dashboard - Dashboard analytics
router.get(
  '/dashboard',
  requirePermission('coupons.view'),
  asyncHandler(async (req, res) => {
    const { startDate, endDate } = req.query;
    const data = await couponReportService.getDashboard({
      startDate: startDate as string,
      endDate: endDate as string,
    });
    res.json({ success: true, data });
  })
);

// GET /api/coupons/redemptions - Paginated redemption logs
router.get(
  '/redemptions',
  requirePermission('coupons.view'),
  asyncHandler(async (req, res) => {
    const { couponId, status, page, limit } = req.query;
    const result = await couponReportService.getRedemptions({
      couponId: couponId as string,
      status: status as any,
      page: page ? Number(page) : undefined,
      limit: limit ? Number(limit) : undefined,
    });
    res.json({ success: true, ...result });
  })
);

// GET /api/coupons/redemptions/export - CSV export
router.get(
  '/redemptions/export',
  requirePermission('coupons.view'),
  asyncHandler(async (req, res) => {
    const { couponId, status } = req.query;
    const data = await couponReportService.exportRedemptions({
      couponId: couponId as string,
      status: status as any,
    });
    res.json({ success: true, data });
  })
);

// GET /api/coupons/available/pos - Browse available coupons for POS
router.get(
  '/available/pos',
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const { customerId, customerPhone } = req.query;
    const data = await couponService.getAvailableForPOS(
      customerId as string,
      customerPhone as string
    );
    res.json({ success: true, data });
  })
);

// POST /api/coupons - Create coupon
router.post(
  '/',
  requirePermission('coupons.create'),
  asyncHandler(async (req, res) => {
    const input = createCouponSchema.parse(req.body);
    const coupon = await couponService.create(input, req.user!.id);
    res.status(201).json({ success: true, data: coupon });
  })
);

// POST /api/coupons/validate - Validate coupon (POS channel)
router.post(
  '/validate',
  requirePermission('pos.access'),
  asyncHandler(async (req, res) => {
    const input = validateCouponSchema.parse(req.body);
    const result = await couponService.validate({
      ...input,
      channel: 'POS',
    });
    res.json({ success: true, data: result });
  })
);

// ────────── Dynamic /:id routes ──────────

// GET /api/coupons/:id - Get coupon detail
router.get(
  '/:id',
  requirePermission('coupons.view'),
  asyncHandler(async (req, res) => {
    const coupon = await couponService.getById(req.params.id);
    res.json({ success: true, data: coupon });
  })
);

// PUT /api/coupons/:id - Update coupon
router.put(
  '/:id',
  requirePermission('coupons.edit'),
  asyncHandler(async (req, res) => {
    const input = updateCouponSchema.parse(req.body);
    const coupon = await couponService.update(req.params.id, input, req.user!.id);
    res.json({ success: true, data: coupon });
  })
);

// PATCH /api/coupons/:id/status - Change status
router.patch(
  '/:id/status',
  requirePermission('coupons.edit'),
  asyncHandler(async (req, res) => {
    const schema = z.object({
      status: couponStatusEnum,
    });
    const { status } = schema.parse(req.body);
    const coupon = await couponService.updateStatus(req.params.id, status, req.user!.id);
    res.json({ success: true, data: coupon });
  })
);

// DELETE /api/coupons/:id - Archive coupon
router.delete(
  '/:id',
  requirePermission('coupons.delete'),
  asyncHandler(async (req, res) => {
    await couponService.delete(req.params.id, req.user!.id);
    res.json({ success: true, message: 'Coupon archived' });
  })
);

export default router;
