import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import {
  CouponStatus,
  CouponType,
  CouponChannel,
  CouponAudienceType,
  CouponAppliesTo,
  CouponRedemptionStatus,
  CouponAuditAction,
} from '../constants/enums.js';
import { getTenantRoot } from '../lib/tenant-context.js';
import { toCents, fromCents } from '../lib/money.js';
import { AppError } from '../middleware/errorHandler.js';

// ───────── Types ─────────

interface CreateCouponInput {
  code?: string;
  name: string;
  description?: string;
  type: CouponType;
  value: number;
  maxDiscountCap?: number;
  freeItemProductId?: string;
  freeItemQuantity?: number;
  startDate: string;
  endDate?: string;
  timezone?: string;
  maxRedemptions?: number;
  maxPerCustomer?: number;
  maxPerPhone?: number;
  maxPerOrder?: number;
  audienceType?: CouponAudienceType;
  audienceTierIds?: string[];
  audienceSegmentIds?: string[];
  audienceCustomerIds?: string[];
  minSpend?: number;
  minQuantity?: number;
  eligibleProductIds?: string[];
  excludedProductIds?: string[];
  eligibleCategoryIds?: string[];
  excludedCategoryIds?: string[];
  channel?: CouponChannel;
  appliesTo?: 'ORDER_ITEMS' | 'DELIVERY_FEE' | 'ENTIRE_ORDER';
  isStackable?: boolean;
}

interface UpdateCouponInput {
  name?: string;
  description?: string;
  type?: CouponType;
  value?: number;
  maxDiscountCap?: number | null;
  freeItemProductId?: string | null;
  freeItemQuantity?: number;
  startDate?: string;
  endDate?: string | null;
  timezone?: string;
  maxRedemptions?: number | null;
  maxPerCustomer?: number | null;
  maxPerPhone?: number | null;
  maxPerOrder?: number;
  audienceType?: CouponAudienceType;
  audienceTierIds?: string[];
  audienceSegmentIds?: string[];
  audienceCustomerIds?: string[];
  minSpend?: number | null;
  minQuantity?: number | null;
  eligibleProductIds?: string[];
  excludedProductIds?: string[];
  eligibleCategoryIds?: string[];
  excludedCategoryIds?: string[];
  channel?: CouponChannel;
  appliesTo?: 'ORDER_ITEMS' | 'DELIVERY_FEE' | 'ENTIRE_ORDER';
  isStackable?: boolean;
}

interface ValidateInput {
  code: string;
  channel: CouponChannel | string;
  customerId?: string;
  customerPhone?: string;
  cartSubtotal?: number;
  cartItemCount?: number;
  cartProductIds?: string[];
  cartCategoryIds?: string[];
  hasManualDiscount?: boolean;
  deliveryFee?: number;
  // Per-line cart contents. Optional — only needed to scope an item discount to
  // the eligible lines (e.g. "20% off Pizza" discounts only the pizza). When
  // omitted, an item discount applies to the whole cart subtotal (legacy behaviour).
  cartItems?: Array<{
    productId?: string;
    categoryId?: string | null;
    lineTotal: number; // extended price incl. modifiers, in major currency
    quantity?: number;
  }>;
}

interface ValidateResult {
  valid: boolean;
  reason?: string;
  couponId?: string;
  code?: string;
  name?: string;
  type?: CouponType;
  appliesTo?: string;
  discountAmount?: number;
  itemDiscount?: number;
  deliveryDiscount?: number;
  freeItemProductId?: string;
  freeItemProductName?: string;
  freeItemQuantity?: number;
}

interface RedeemInput {
  couponId: string;
  saleId?: string;
  deliveryOrderId?: string;
  customerId?: string;
  customerPhone?: string;
  discountAmount: number;
}

interface ListParams {
  status?: CouponStatus;
  type?: CouponType;
  channel?: CouponChannel;
  search?: string;
  page?: number;
  limit?: number;
}

interface CouponDoc {
  code: string;
  codeUpper: string;
  name: string;
  nameLower: string;
  description: string | null;
  type: CouponType;
  valueCents: number; // for FIXED_AMOUNT/DELIVERY_FEE; for PERCENTAGE this is a number*100 (i.e. 15.00% → 1500)
  maxDiscountCapCents: number | null;
  freeItemProductId: string | null;
  freeItemProductName: string | null;
  freeItemProductSellingPriceCents: number | null;
  freeItemQuantity: number;
  startDate: Timestamp;
  endDate: Timestamp | null;
  timezone: string;
  maxRedemptions: number | null;
  currentRedemptions: number;
  maxPerCustomer: number | null;
  maxPerPhone: number | null;
  maxPerOrder: number;
  audienceType: CouponAudienceType;
  audienceTierIds: string[];
  audienceSegmentIds: string[];
  audienceCustomerIds: string[];
  minSpendCents: number | null;
  minQuantity: number | null;
  eligibleProductIds: string[];
  excludedProductIds: string[];
  eligibleCategoryIds: string[];
  excludedCategoryIds: string[];
  channel: CouponChannel;
  appliesTo: CouponAppliesTo;
  isStackable: boolean;
  status: CouponStatus;
  createdById: string;
  createdAt: Timestamp;
  updatedAt: Timestamp;
}

// PERCENTAGE values are stored as integer hundredths-of-a-percent (so 15.5%
// becomes 1550) — same precision pattern as money. This avoids float drift in
// the math.
function pctToInt(value: number): number {
  return Math.round(value * 100);
}
function pctFromInt(value: number): number {
  return value / 100;
}

/**
 * Sum of the cart line totals a product/category-scoped coupon may discount.
 * A line counts when it passes the eligible list (if any is set) and is not on
 * an excluded list. Pure — unit-tested by scripts/test-coupon-item-scope.ts.
 */
export function eligibleItemsBase(
  scope: {
    eligibleProductIds: string[];
    eligibleCategoryIds: string[];
    excludedProductIds: string[];
    excludedCategoryIds: string[];
  },
  cartItems: Array<{ productId?: string; categoryId?: string | null; lineTotal: number }>
): number {
  const hasEligibleList =
    scope.eligibleProductIds.length > 0 || scope.eligibleCategoryIds.length > 0;
  return cartItems.reduce((sum, line) => {
    const pid = line.productId;
    const cid = line.categoryId ?? undefined;
    const passesEligible = hasEligibleList
      ? (!!pid && scope.eligibleProductIds.includes(pid)) ||
        (!!cid && scope.eligibleCategoryIds.includes(cid))
      : true;
    const isExcluded =
      (!!pid && scope.excludedProductIds.includes(pid)) ||
      (!!cid && scope.excludedCategoryIds.includes(cid));
    return passesEligible && !isExcluded ? sum + (line.lineTotal || 0) : sum;
  }, 0);
}

function coupons() {
  return getTenantRoot().collection('coupons');
}

function couponRedemptions() {
  return getTenantRoot().collection('coupon_redemptions');
}

function couponValidationLogs() {
  return getTenantRoot().collection('coupon_validation_logs');
}

function couponAuditLogs() {
  return getTenantRoot().collection('coupon_audit_logs');
}

function customers() {
  return getTenantRoot().collection('customers');
}

function customerSegmentMembers() {
  return getTenantRoot().collection('customer_segment_members');
}

function products() {
  return getTenantRoot().collection('products');
}

const ALPHANUMERIC = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';

async function generateCode(): Promise<string> {
  for (let i = 0; i < 10; i++) {
    let code = '';
    for (let j = 0; j < 8; j++) {
      code += ALPHANUMERIC[Math.floor(Math.random() * ALPHANUMERIC.length)];
    }
    const snap = await coupons().where('codeUpper', '==', code).limit(1).get();
    if (snap.empty) return code;
  }
  return `C${Date.now().toString(36).toUpperCase().slice(-7)}`;
}

async function loadFreeItemSnapshot(productId: string | null | undefined) {
  if (!productId) {
    return { name: null, sellingPriceCents: null };
  }
  const snap = await products().doc(productId).get();
  if (!snap.exists) return { name: null, sellingPriceCents: null };
  const data = snap.data() as { name: string; sellingPriceCents: number };
  return { name: data.name, sellingPriceCents: data.sellingPriceCents };
}

function toDto(id: string, data: CouponDoc, redemptionsCount?: number, validationLogsCount?: number) {
  return {
    id,
    code: data.code,
    name: data.name,
    description: data.description,
    type: data.type,
    value: data.type === CouponType.PERCENTAGE ? pctFromInt(data.valueCents) : fromCents(data.valueCents),
    maxDiscountCap: data.maxDiscountCapCents !== null ? fromCents(data.maxDiscountCapCents) : null,
    freeItemProductId: data.freeItemProductId,
    freeItemQuantity: data.freeItemQuantity,
    freeItemProduct: data.freeItemProductId
      ? {
          id: data.freeItemProductId,
          name: data.freeItemProductName,
          sellingPrice:
            data.freeItemProductSellingPriceCents !== null
              ? fromCents(data.freeItemProductSellingPriceCents)
              : null,
        }
      : null,
    startDate: data.startDate.toDate(),
    endDate: data.endDate?.toDate() ?? null,
    timezone: data.timezone,
    maxRedemptions: data.maxRedemptions,
    currentRedemptions: data.currentRedemptions,
    maxPerCustomer: data.maxPerCustomer,
    maxPerPhone: data.maxPerPhone,
    maxPerOrder: data.maxPerOrder,
    audienceType: data.audienceType,
    audienceTierIds: data.audienceTierIds,
    audienceSegmentIds: data.audienceSegmentIds,
    audienceCustomerIds: data.audienceCustomerIds,
    minSpend: data.minSpendCents !== null ? fromCents(data.minSpendCents) : null,
    minQuantity: data.minQuantity,
    eligibleProductIds: data.eligibleProductIds,
    excludedProductIds: data.excludedProductIds,
    eligibleCategoryIds: data.eligibleCategoryIds,
    excludedCategoryIds: data.excludedCategoryIds,
    channel: data.channel,
    appliesTo: data.appliesTo,
    isStackable: data.isStackable,
    status: data.status,
    createdById: data.createdById,
    createdAt: data.createdAt.toDate(),
    updatedAt: data.updatedAt.toDate(),
    ...(redemptionsCount !== undefined || validationLogsCount !== undefined
      ? {
          _count: {
            ...(redemptionsCount !== undefined ? { redemptions: redemptionsCount } : {}),
            ...(validationLogsCount !== undefined ? { validationLogs: validationLogsCount } : {}),
          },
        }
      : {}),
  };
}

async function findByCode(code: string) {
  const snap = await coupons().where('codeUpper', '==', code.toUpperCase()).limit(1).get();
  return snap.empty ? null : snap.docs[0];
}

async function countRedemptions(couponId: string) {
  const snap = await couponRedemptions().where('couponId', '==', couponId).count().get();
  return snap.data().count;
}

export const couponService = {
  async create(input: CreateCouponInput, userId: string) {
    const code = (input.code?.trim().toUpperCase() || (await generateCode()));
    if (await findByCode(code)) {
      throw new AppError(409, `Coupon code "${code}" already exists`);
    }

    const valueCents =
      input.type === CouponType.PERCENTAGE ? pctToInt(input.value) : toCents(input.value);

    const freeItem = await loadFreeItemSnapshot(input.freeItemProductId);

    const ref = coupons().doc();
    const now = FieldValue.serverTimestamp();
    const data = {
      code,
      codeUpper: code.toUpperCase(),
      name: input.name,
      nameLower: input.name.toLowerCase(),
      description: input.description ?? null,
      type: input.type,
      valueCents,
      maxDiscountCapCents: input.maxDiscountCap !== undefined ? toCents(input.maxDiscountCap) : null,
      freeItemProductId: input.freeItemProductId ?? null,
      freeItemProductName: freeItem.name,
      freeItemProductSellingPriceCents: freeItem.sellingPriceCents,
      freeItemQuantity: input.freeItemQuantity ?? 1,
      startDate: Timestamp.fromDate(new Date(input.startDate)),
      endDate: input.endDate ? Timestamp.fromDate(new Date(input.endDate)) : null,
      timezone: input.timezone ?? 'Africa/Accra',
      maxRedemptions: input.maxRedemptions ?? null,
      currentRedemptions: 0,
      maxPerCustomer: input.maxPerCustomer ?? null,
      maxPerPhone: input.maxPerPhone ?? null,
      maxPerOrder: input.maxPerOrder ?? 1,
      audienceType: input.audienceType ?? CouponAudienceType.ALL,
      audienceTierIds: input.audienceTierIds ?? [],
      audienceSegmentIds: input.audienceSegmentIds ?? [],
      audienceCustomerIds: input.audienceCustomerIds ?? [],
      minSpendCents: input.minSpend !== undefined ? toCents(input.minSpend) : null,
      minQuantity: input.minQuantity ?? null,
      eligibleProductIds: input.eligibleProductIds ?? [],
      excludedProductIds: input.excludedProductIds ?? [],
      eligibleCategoryIds: input.eligibleCategoryIds ?? [],
      excludedCategoryIds: input.excludedCategoryIds ?? [],
      channel: input.channel ?? CouponChannel.ALL,
      appliesTo: ((input.appliesTo as CouponAppliesTo) ?? CouponAppliesTo.ORDER_ITEMS),
      isStackable: input.isStackable ?? false,
      status: CouponStatus.ACTIVE,
      createdById: userId,
      createdAt: now,
      updatedAt: now,
    };
    await ref.set(data);

    await couponAuditLogs().add({
      action: CouponAuditAction.COUPON_CREATED,
      couponId: ref.id,
      previousValue: null,
      newValue: { code, name: input.name, type: input.type },
      userId,
      createdAt: now,
    });

    const after = await ref.get();
    return toDto(ref.id, after.data() as CouponDoc);
  },

  async update(id: string, input: UpdateCouponInput, userId: string) {
    const ref = coupons().doc(id);
    const existing = await ref.get();
    if (!existing.exists) throw new AppError(404, 'Coupon not found');
    const cur = existing.data() as CouponDoc;

    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (input.name !== undefined) {
      patch.name = input.name;
      patch.nameLower = input.name.toLowerCase();
    }
    if (input.description !== undefined) patch.description = input.description ?? null;
    if (input.type !== undefined) patch.type = input.type;
    if (input.value !== undefined) {
      const t = (input.type ?? cur.type) as CouponType;
      patch.valueCents = t === CouponType.PERCENTAGE ? pctToInt(input.value) : toCents(input.value);
    }
    if (input.maxDiscountCap !== undefined) {
      patch.maxDiscountCapCents = input.maxDiscountCap === null ? null : toCents(input.maxDiscountCap);
    }
    if (input.freeItemProductId !== undefined) {
      patch.freeItemProductId = input.freeItemProductId ?? null;
      const snap = await loadFreeItemSnapshot(input.freeItemProductId);
      patch.freeItemProductName = snap.name;
      patch.freeItemProductSellingPriceCents = snap.sellingPriceCents;
    }
    if (input.freeItemQuantity !== undefined) patch.freeItemQuantity = input.freeItemQuantity;
    if (input.startDate !== undefined) patch.startDate = Timestamp.fromDate(new Date(input.startDate));
    if (input.endDate !== undefined) {
      patch.endDate = input.endDate ? Timestamp.fromDate(new Date(input.endDate)) : null;
    }
    if (input.timezone !== undefined) patch.timezone = input.timezone;
    if (input.maxRedemptions !== undefined) patch.maxRedemptions = input.maxRedemptions ?? null;
    if (input.maxPerCustomer !== undefined) patch.maxPerCustomer = input.maxPerCustomer ?? null;
    if (input.maxPerPhone !== undefined) patch.maxPerPhone = input.maxPerPhone ?? null;
    if (input.maxPerOrder !== undefined) patch.maxPerOrder = input.maxPerOrder;
    if (input.audienceType !== undefined) patch.audienceType = input.audienceType;
    if (input.audienceTierIds !== undefined) patch.audienceTierIds = input.audienceTierIds;
    if (input.audienceSegmentIds !== undefined) patch.audienceSegmentIds = input.audienceSegmentIds;
    if (input.audienceCustomerIds !== undefined) patch.audienceCustomerIds = input.audienceCustomerIds;
    if (input.minSpend !== undefined) {
      patch.minSpendCents = input.minSpend === null ? null : toCents(input.minSpend);
    }
    if (input.minQuantity !== undefined) patch.minQuantity = input.minQuantity ?? null;
    if (input.eligibleProductIds !== undefined) patch.eligibleProductIds = input.eligibleProductIds;
    if (input.excludedProductIds !== undefined) patch.excludedProductIds = input.excludedProductIds;
    if (input.eligibleCategoryIds !== undefined) patch.eligibleCategoryIds = input.eligibleCategoryIds;
    if (input.excludedCategoryIds !== undefined) patch.excludedCategoryIds = input.excludedCategoryIds;
    if (input.channel !== undefined) patch.channel = input.channel;
    if (input.appliesTo !== undefined) patch.appliesTo = input.appliesTo;
    if (input.isStackable !== undefined) patch.isStackable = input.isStackable;

    await ref.update(patch);
    await couponAuditLogs().add({
      action: CouponAuditAction.COUPON_UPDATED,
      couponId: id,
      previousValue: { ...patch }, // best-effort; pre-image not snapshotted
      newValue: { ...patch },
      userId,
      createdAt: FieldValue.serverTimestamp(),
    });

    const after = await ref.get();
    return toDto(ref.id, after.data() as CouponDoc);
  },

  async getById(id: string) {
    const doc = await coupons().doc(id).get();
    if (!doc.exists) throw new AppError(404, 'Coupon not found');
    const [redemptions, validations] = await Promise.all([
      countRedemptions(id),
      couponValidationLogs().where('couponId', '==', id).count().get(),
    ]);
    return toDto(doc.id, doc.data() as CouponDoc, redemptions, validations.data().count);
  },

  async list(params: ListParams = {}) {
    const { status, type, channel, search, page = 1, limit = 20 } = params;
    const skip = (page - 1) * limit;

    let q: FirebaseFirestore.Query = coupons();
    if (status) q = q.where('status', '==', status);
    if (type) q = q.where('type', '==', type);
    if (channel) q = q.where('channel', '==', channel);

    if (search) {
      // Search across code (uppercase) and name. Firestore can't OR across
      // fields in one query, so fan out to two prefix queries and merge.
      const upper = search.toUpperCase();
      const lower = search.toLowerCase();
      const merged = new Map<string, FirebaseFirestore.QueryDocumentSnapshot>();
      const codeQ = await coupons()
        .where('codeUpper', '>=', upper)
        .where('codeUpper', '<=', upper + '')
        .limit(limit * 4)
        .get();
      const nameQ = await coupons()
        .where('nameLower', '>=', lower)
        .where('nameLower', '<=', lower + '')
        .limit(limit * 4)
        .get();
      [...codeQ.docs, ...nameQ.docs].forEach((d) => merged.set(d.id, d));
      let rows = Array.from(merged.values()).map((d) => ({
        id: d.id,
        data: d.data() as CouponDoc,
      }));
      if (status) rows = rows.filter((r) => r.data.status === status);
      if (type) rows = rows.filter((r) => r.data.type === type);
      if (channel) rows = rows.filter((r) => r.data.channel === channel);
      rows.sort((a, b) => b.data.createdAt.toMillis() - a.data.createdAt.toMillis());
      const total = rows.length;
      const paged = rows.slice(skip, skip + limit);
      const counts = await Promise.all(paged.map((r) => countRedemptions(r.id)));
      return {
        data: paged.map((r, i) => toDto(r.id, r.data, counts[i])),
        pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
      };
    }

    const totalSnap = await q.count().get();
    const total = totalSnap.data().count;
    const docsSnap = await q.orderBy('createdAt', 'desc').offset(skip).limit(limit).get();
    const counts = await Promise.all(docsSnap.docs.map((d) => countRedemptions(d.id)));
    return {
      data: docsSnap.docs.map((d, i) => toDto(d.id, d.data() as CouponDoc, counts[i])),
      pagination: { page, limit, total, totalPages: Math.ceil(total / limit) },
    };
  },

  async updateStatus(id: string, status: CouponStatus, userId: string) {
    const ref = coupons().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Coupon not found');
    const cur = doc.data() as CouponDoc;
    await ref.update({ status, updatedAt: FieldValue.serverTimestamp() });
    await couponAuditLogs().add({
      action: CouponAuditAction.COUPON_STATUS_CHANGED,
      couponId: id,
      previousValue: { status: cur.status },
      newValue: { status },
      userId,
      createdAt: FieldValue.serverTimestamp(),
    });
    const after = await ref.get();
    return toDto(ref.id, after.data() as CouponDoc);
  },

  async delete(id: string, userId: string) {
    const ref = coupons().doc(id);
    const doc = await ref.get();
    if (!doc.exists) throw new AppError(404, 'Coupon not found');
    const cur = doc.data() as CouponDoc;
    await ref.update({ status: CouponStatus.ARCHIVED, updatedAt: FieldValue.serverTimestamp() });
    await couponAuditLogs().add({
      action: CouponAuditAction.COUPON_DELETED,
      couponId: id,
      previousValue: { status: cur.status },
      newValue: { status: CouponStatus.ARCHIVED },
      userId,
      createdAt: FieldValue.serverTimestamp(),
    });
    const after = await ref.get();
    return toDto(ref.id, after.data() as CouponDoc);
  },

  async validate(input: ValidateInput): Promise<ValidateResult> {
    const fail = (reason: string, couponId?: string) => {
      // Fire-and-forget validation log.
      couponValidationLogs()
        .add({
          couponId: couponId ?? null,
          code: input.code,
          valid: false,
          reason,
          channel: input.channel as string,
          customerId: input.customerId ?? null,
          customerPhone: input.customerPhone ?? null,
          cartSubtotalCents: input.cartSubtotal !== undefined ? toCents(input.cartSubtotal) : null,
          cartItemCount: input.cartItemCount ?? null,
          createdAt: FieldValue.serverTimestamp(),
        })
        .catch(() => {});
      return { valid: false as const, reason };
    };

    const couponDoc = await findByCode(input.code);
    if (!couponDoc) return fail('Coupon not found');
    const coupon = couponDoc.data() as CouponDoc;

    if (coupon.status !== CouponStatus.ACTIVE) {
      return fail('Coupon is not active', couponDoc.id);
    }

    const now = new Date();
    if (coupon.endDate && now > coupon.endDate.toDate()) {
      return fail('Coupon has expired', couponDoc.id);
    }
    if (now < coupon.startDate.toDate()) {
      return fail('Coupon is not yet active', couponDoc.id);
    }

    if (coupon.channel !== CouponChannel.ALL && coupon.channel !== input.channel) {
      return fail('Coupon not valid for this channel', couponDoc.id);
    }

    if (input.hasManualDiscount && !coupon.isStackable) {
      return fail('Cannot combine with existing discount', couponDoc.id);
    }

    if (
      coupon.maxRedemptions !== null &&
      coupon.currentRedemptions >= coupon.maxRedemptions
    ) {
      return fail('Usage limit reached', couponDoc.id);
    }

    const [customerCount, phoneCount, tierCustomer, segmentCount] = await Promise.all([
      coupon.maxPerCustomer !== null && input.customerId
        ? couponRedemptions()
            .where('couponId', '==', couponDoc.id)
            .where('customerId', '==', input.customerId)
            .where('status', '==', CouponRedemptionStatus.APPLIED)
            .count()
            .get()
            .then((s) => s.data().count)
        : Promise.resolve(0),
      coupon.maxPerPhone !== null && input.customerPhone
        ? couponRedemptions()
            .where('couponId', '==', couponDoc.id)
            .where('customerPhone', '==', input.customerPhone)
            .where('status', '==', CouponRedemptionStatus.APPLIED)
            .count()
            .get()
            .then((s) => s.data().count)
        : Promise.resolve(0),
      coupon.audienceType === CouponAudienceType.TIERS && input.customerId
        ? customers()
            .doc(input.customerId)
            .get()
            .then((d) => (d.exists ? (d.data() as { tierId: string | null }) : null))
        : Promise.resolve(null),
      coupon.audienceType === CouponAudienceType.SEGMENTS &&
      input.customerId &&
      coupon.audienceSegmentIds.length > 0
        ? customerSegmentMembers()
            .where('customerId', '==', input.customerId)
            .where('segmentId', 'in', coupon.audienceSegmentIds.slice(0, 30))
            .count()
            .get()
            .then((s) => s.data().count)
        : Promise.resolve(0),
    ]);

    if (
      coupon.maxPerCustomer !== null &&
      input.customerId &&
      customerCount >= coupon.maxPerCustomer
    ) {
      return fail('You have already used this coupon', couponDoc.id);
    }
    if (
      coupon.maxPerPhone !== null &&
      input.customerPhone &&
      phoneCount >= coupon.maxPerPhone
    ) {
      return fail('This phone has already used this coupon', couponDoc.id);
    }

    if (coupon.audienceType !== CouponAudienceType.ALL) {
      if (coupon.audienceType === CouponAudienceType.TIERS && input.customerId) {
        if (!tierCustomer?.tierId || !coupon.audienceTierIds.includes(tierCustomer.tierId)) {
          return fail('Not eligible for this coupon', couponDoc.id);
        }
      } else if (coupon.audienceType === CouponAudienceType.SEGMENTS && input.customerId) {
        if (segmentCount === 0) return fail('Not eligible for this coupon', couponDoc.id);
      } else if (coupon.audienceType === CouponAudienceType.CUSTOMERS) {
        if (!input.customerId || !coupon.audienceCustomerIds.includes(input.customerId)) {
          return fail('Not eligible for this coupon', couponDoc.id);
        }
      } else {
        return fail('Not eligible for this coupon', couponDoc.id);
      }
    }

    const cartSubtotal = input.cartSubtotal ?? 0;
    if (coupon.minSpendCents !== null && toCents(cartSubtotal) < coupon.minSpendCents) {
      return fail(`Minimum spend of ${fromCents(coupon.minSpendCents)} required`, couponDoc.id);
    }

    const cartItemCount = input.cartItemCount ?? 0;
    if (coupon.minQuantity !== null && cartItemCount < coupon.minQuantity) {
      return fail(`Minimum ${coupon.minQuantity} items required`, couponDoc.id);
    }

    if (coupon.eligibleProductIds.length > 0 && input.cartProductIds) {
      if (!input.cartProductIds.some((pid) => coupon.eligibleProductIds.includes(pid))) {
        return fail('No eligible products in cart', couponDoc.id);
      }
    }
    if (coupon.excludedProductIds.length > 0 && input.cartProductIds) {
      if (input.cartProductIds.some((pid) => coupon.excludedProductIds.includes(pid))) {
        return fail('Cart contains excluded products', couponDoc.id);
      }
    }
    if (coupon.eligibleCategoryIds.length > 0 && input.cartCategoryIds) {
      if (!input.cartCategoryIds.some((cid) => coupon.eligibleCategoryIds.includes(cid))) {
        return fail('No eligible categories in cart', couponDoc.id);
      }
    }
    if (coupon.excludedCategoryIds.length > 0 && input.cartCategoryIds) {
      if (input.cartCategoryIds.some((cid) => coupon.excludedCategoryIds.includes(cid))) {
        return fail('Cart contains excluded categories', couponDoc.id);
      }
    }

    // Item-scoped discount base. When a coupon is limited to specific products or
    // categories AND it discounts order items, a percentage/fixed reward should
    // come off only the eligible lines — not the whole cart (otherwise "20% off
    // Pizza" would also discount everything else in the basket). Needs the caller
    // to pass per-line `cartItems`; when they're absent we fall back to the whole
    // subtotal below, so existing callers keep their current behaviour.
    let scopedItemBase: number | null = null;
    const hasItemScope =
      coupon.eligibleProductIds.length > 0 ||
      coupon.eligibleCategoryIds.length > 0 ||
      coupon.excludedProductIds.length > 0 ||
      coupon.excludedCategoryIds.length > 0;
    if (
      coupon.appliesTo === CouponAppliesTo.ORDER_ITEMS &&
      hasItemScope &&
      input.cartItems &&
      input.cartItems.length > 0
    ) {
      scopedItemBase = eligibleItemsBase(coupon, input.cartItems);
    }

    // Discount calculation
    const couponValueDecimal =
      coupon.type === CouponType.PERCENTAGE
        ? pctFromInt(coupon.valueCents)
        : fromCents(coupon.valueCents);
    const deliveryFee = input.deliveryFee ?? 0;
    const maxCap =
      coupon.maxDiscountCapCents !== null ? fromCents(coupon.maxDiscountCapCents) : Infinity;

    let discountAmount = 0;
    let itemDiscount = 0;
    let deliveryDiscount = 0;

    if (coupon.type === CouponType.FREE_ITEM) {
      if (coupon.freeItemProductSellingPriceCents !== null) {
        discountAmount =
          fromCents(coupon.freeItemProductSellingPriceCents) * (coupon.freeItemQuantity || 1);
      }
      itemDiscount = discountAmount;
      deliveryDiscount = 0;
    } else {
      switch (coupon.appliesTo as string) {
        case 'DELIVERY_FEE': {
          if (input.deliveryFee === undefined) {
            discountAmount = 0;
            itemDiscount = 0;
            deliveryDiscount = 0;
          } else if (deliveryFee <= 0) {
            return fail('This coupon applies to delivery fees only', couponDoc.id);
          } else {
            if (coupon.type === CouponType.PERCENTAGE) {
              discountAmount = Math.min(
                deliveryFee * (couponValueDecimal / 100),
                maxCap,
                deliveryFee
              );
            } else {
              discountAmount = Math.min(couponValueDecimal, deliveryFee);
            }
            itemDiscount = 0;
            deliveryDiscount = discountAmount;
          }
          break;
        }
        case 'ENTIRE_ORDER': {
          if (input.deliveryFee === undefined) {
            if (coupon.type === CouponType.PERCENTAGE) {
              discountAmount = Math.min(
                cartSubtotal * (couponValueDecimal / 100),
                maxCap,
                cartSubtotal
              );
            } else {
              discountAmount = Math.min(couponValueDecimal, cartSubtotal);
            }
            itemDiscount = discountAmount;
            deliveryDiscount = 0;
          } else {
            const orderTotal = cartSubtotal + deliveryFee;
            if (coupon.type === CouponType.PERCENTAGE) {
              discountAmount = Math.min(
                orderTotal * (couponValueDecimal / 100),
                maxCap,
                orderTotal
              );
            } else {
              discountAmount = Math.min(couponValueDecimal, orderTotal);
            }
            if (orderTotal > 0) {
              itemDiscount = discountAmount * (cartSubtotal / orderTotal);
              deliveryDiscount = discountAmount - itemDiscount;
            }
          }
          break;
        }
        default: {
          // ORDER_ITEMS. Discount off the eligible-item subtotal when the coupon
          // is product/category-scoped and the caller supplied line items;
          // otherwise off the whole cart subtotal.
          const base = scopedItemBase ?? cartSubtotal;
          if (coupon.type === CouponType.PERCENTAGE) {
            discountAmount = Math.min(base * (couponValueDecimal / 100), maxCap, base);
          } else {
            discountAmount = Math.min(couponValueDecimal, base);
          }
          itemDiscount = discountAmount;
          deliveryDiscount = 0;
          break;
        }
      }
    }

    discountAmount = Math.round(discountAmount * 100) / 100;
    itemDiscount = Math.round(itemDiscount * 100) / 100;
    deliveryDiscount = Math.round(deliveryDiscount * 100) / 100;

    couponValidationLogs()
      .add({
        couponId: couponDoc.id,
        code: input.code,
        valid: true,
        channel: input.channel as string,
        customerId: input.customerId ?? null,
        customerPhone: input.customerPhone ?? null,
        cartSubtotalCents: input.cartSubtotal !== undefined ? toCents(input.cartSubtotal) : null,
        cartItemCount: input.cartItemCount ?? null,
        createdAt: FieldValue.serverTimestamp(),
      })
      .catch(() => {});

    const result: ValidateResult = {
      valid: true,
      couponId: couponDoc.id,
      code: coupon.code,
      name: coupon.name,
      type: coupon.type,
      appliesTo: coupon.appliesTo as string,
      discountAmount,
      itemDiscount,
      deliveryDiscount,
    };
    if (coupon.type === CouponType.FREE_ITEM && coupon.freeItemProductId) {
      result.freeItemProductId = coupon.freeItemProductId;
      result.freeItemProductName = coupon.freeItemProductName ?? undefined;
      result.freeItemQuantity = coupon.freeItemQuantity;
    }
    return result;
  },

  /**
   * Atomic redeem: increments currentRedemptions if under maxRedemptions,
   * then writes a CouponRedemption doc. If a Firestore Transaction is provided
   * (from pos.service's outer transaction), use it; otherwise run our own.
   *
   * NOTE: pos.service.ts (Wave 3) will call this with its own Firestore
   * transaction. Until then it can be called standalone.
   */
  async redeem(input: RedeemInput, tx?: FirebaseFirestore.Transaction) {
    const ref = coupons().doc(input.couponId);
    const redemptionRef = couponRedemptions().doc();
    const now = FieldValue.serverTimestamp();
    const discountCents = toCents(input.discountAmount);

    const apply = (transaction: FirebaseFirestore.Transaction, couponSnap: FirebaseFirestore.DocumentSnapshot) => {
      if (!couponSnap.exists) {
        throw new AppError(404, 'Coupon not found');
      }
      const data = couponSnap.data() as CouponDoc;
      if (data.maxRedemptions !== null && data.currentRedemptions >= data.maxRedemptions) {
        throw new AppError(400, 'Usage limit reached');
      }
      transaction.update(ref, {
        currentRedemptions: FieldValue.increment(1),
        updatedAt: now,
      });
      transaction.set(redemptionRef, {
        couponId: input.couponId,
        saleId: input.saleId ?? null,
        deliveryOrderId: input.deliveryOrderId ?? null,
        customerId: input.customerId ?? null,
        customerPhone: input.customerPhone ?? null,
        discountAmountCents: discountCents,
        status: CouponRedemptionStatus.APPLIED,
        createdAt: now,
      });
    };

    if (tx) {
      const snap = await tx.get(ref);
      apply(tx, snap);
    } else {
      await ref.firestore.runTransaction(async (t) => {
        const snap = await t.get(ref);
        apply(t, snap);
      });
    }

    return {
      id: redemptionRef.id,
      couponId: input.couponId,
      saleId: input.saleId,
      deliveryOrderId: input.deliveryOrderId,
      customerId: input.customerId,
      customerPhone: input.customerPhone,
      discountAmount: input.discountAmount,
      status: CouponRedemptionStatus.APPLIED,
    };
  },

  async voidRedemption(
    saleId?: string,
    deliveryOrderId?: string,
    tx?: FirebaseFirestore.Transaction
  ) {
    let q: FirebaseFirestore.Query = couponRedemptions().where(
      'status',
      '==',
      CouponRedemptionStatus.APPLIED
    );
    if (saleId) q = q.where('saleId', '==', saleId);
    if (deliveryOrderId) q = q.where('deliveryOrderId', '==', deliveryOrderId);

    const snap = await q.limit(1).get();
    if (snap.empty) return;
    const redemption = snap.docs[0];
    const data = redemption.data() as { couponId: string };

    const updateRedemption = (transaction: FirebaseFirestore.Transaction) => {
      transaction.update(redemption.ref, {
        status: CouponRedemptionStatus.VOIDED,
        voidedAt: FieldValue.serverTimestamp(),
      });
      transaction.update(coupons().doc(data.couponId), {
        currentRedemptions: FieldValue.increment(-1),
        updatedAt: FieldValue.serverTimestamp(),
      });
    };

    if (tx) {
      updateRedemption(tx);
    } else {
      await redemption.ref.firestore.runTransaction(async (t) => updateRedemption(t));
    }
  },

  async getAvailableForPOS(_customerId?: string, _customerPhone?: string) {
    const now = Timestamp.now();
    const snap = await coupons()
      .where('status', '==', CouponStatus.ACTIVE)
      .where('startDate', '<=', now)
      .get();
    const available = snap.docs
      .map((d) => ({ id: d.id, data: d.data() as CouponDoc }))
      .filter((r) => {
        if (r.data.channel !== CouponChannel.POS && r.data.channel !== CouponChannel.ALL) return false;
        if (r.data.endDate && r.data.endDate.toMillis() < now.toMillis()) return false;
        if (r.data.maxRedemptions !== null && r.data.currentRedemptions >= r.data.maxRedemptions) {
          return false;
        }
        return true;
      });
    available.sort((a, b) => b.data.createdAt.toMillis() - a.data.createdAt.toMillis());
    const counts = await Promise.all(available.map((r) => countRedemptions(r.id)));
    return available.map((r, i) => toDto(r.id, r.data, counts[i]));
  },
};
