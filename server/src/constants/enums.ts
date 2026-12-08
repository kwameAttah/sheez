/**
 * Domain enums for the (Firestore-only) backend.
 *
 * These were previously imported from `@prisma/client` (generated from the old
 * Postgres schema). Postgres/Prisma has been removed — this is now the single
 * source of truth. Values are identical to the former Prisma enum names so
 * existing Firestore string data continues to match.
 */

// ── Tenant domain ──────────────────────────────────────────────────────────
export enum UserRole {
  SYSTEM_ADMIN = 'SYSTEM_ADMIN',
  OWNER = 'OWNER',
  ADMIN = 'ADMIN',
  MANAGER = 'MANAGER',
  CASHIER = 'CASHIER',
  DRIVER = 'DRIVER',
  KITCHEN = 'KITCHEN',
}

export enum PaymentMethod {
  CASH = 'CASH',
  CARD = 'CARD',
  MOBILE_MONEY = 'MOBILE_MONEY',
}

export enum PaymentStatus {
  PENDING = 'PENDING',
  COMPLETED = 'COMPLETED',
  REFUNDED = 'REFUNDED',
}

export enum StockAdjustmentType {
  PURCHASE = 'PURCHASE',
  SALE = 'SALE',
  RETURN = 'RETURN',
  DAMAGED = 'DAMAGED',
  ADJUSTMENT = 'ADJUSTMENT',
  // Paired records written by a per-branch stock transfer.
  TRANSFER_IN = 'TRANSFER_IN',
  TRANSFER_OUT = 'TRANSFER_OUT',
}

export enum SessionStatus {
  OPEN = 'OPEN',
  CLOSED = 'CLOSED',
}

export enum OrderType {
  DINE_IN = 'DINE_IN',
  TAKE_AWAY = 'TAKE_AWAY',
  DELIVERY = 'DELIVERY',
}

export enum KitchenStatus {
  NEW = 'NEW',
  PREPARING = 'PREPARING',
  READY = 'READY',
  SERVED = 'SERVED',
}

export enum TableStatus {
  AVAILABLE = 'AVAILABLE',
  OCCUPIED = 'OCCUPIED',
  RESERVED = 'RESERVED',
  CLEANING = 'CLEANING',
}

export enum IngredientUnit {
  KG = 'KG',
  G = 'G',
  L = 'L',
  ML = 'ML',
  PCS = 'PCS',
  BAG = 'BAG',
  CRATE = 'CRATE',
  CARTON = 'CARTON',
}

// Optional grouping bucket for a kitchen ingredient (Proteins, Packaging, …).
// Stored as the string value on the ingredient doc; nullable = uncategorized.
export enum IngredientCategory {
  PROTEIN = 'PROTEIN',
  SEAFOOD = 'SEAFOOD',
  PRODUCE = 'PRODUCE',
  STAPLES = 'STAPLES',
  DAIRY = 'DAIRY',
  CONDIMENTS = 'CONDIMENTS',
  PANTRY = 'PANTRY',
  BEVERAGE = 'BEVERAGE',
  PREPARED = 'PREPARED',
  PACKAGING = 'PACKAGING',
  DISPOSABLES = 'DISPOSABLES',
}

export enum PrepItemStatus {
  ACTIVE = 'ACTIVE',
  DEPLETED = 'DEPLETED',
  EXPIRED = 'EXPIRED',
}

export enum WasteReason {
  SPOILAGE = 'SPOILAGE',
  OVER_PREP = 'OVER_PREP',
  CUSTOMER_RETURN = 'CUSTOMER_RETURN',
  DAMAGED = 'DAMAGED',
  EXPIRED = 'EXPIRED',
  SPILL = 'SPILL',
  OTHER = 'OTHER',
}

export enum OrderChannel {
  PHONE = 'PHONE',
  WALK_IN = 'WALK_IN',
  ONLINE = 'ONLINE',
}

export enum DeliveryOrderStatus {
  PENDING = 'PENDING',
  CONFIRMED = 'CONFIRMED',
  PREPARING = 'PREPARING',
  READY = 'READY',
  DISPATCHED = 'DISPATCHED',
  DELIVERED = 'DELIVERED',
  CANCELLED = 'CANCELLED',
}

export enum DriverStatus {
  AVAILABLE = 'AVAILABLE',
  ON_DELIVERY = 'ON_DELIVERY',
  OFFLINE = 'OFFLINE',
}

export enum TransactionType {
  INCOME = 'INCOME',
  EXPENSE = 'EXPENSE',
}

export enum ExpenseCategory {
  FOOD_PURCHASES = 'FOOD_PURCHASES',
  BEVERAGE_PURCHASES = 'BEVERAGE_PURCHASES',
  PACKAGING = 'PACKAGING',
  SALARIES = 'SALARIES',
  WAGES = 'WAGES',
  PAYROLL_TAX = 'PAYROLL_TAX',
  STAFF_BENEFITS = 'STAFF_BENEFITS',
  RENT = 'RENT',
  UTILITIES_ELECTRIC = 'UTILITIES_ELECTRIC',
  UTILITIES_WATER = 'UTILITIES_WATER',
  UTILITIES_GAS = 'UTILITIES_GAS',
  UTILITIES_INTERNET = 'UTILITIES_INTERNET',
  EQUIPMENT_MAINTENANCE = 'EQUIPMENT_MAINTENANCE',
  EQUIPMENT_PURCHASE = 'EQUIPMENT_PURCHASE',
  CLEANING_SUPPLIES = 'CLEANING_SUPPLIES',
  KITCHEN_SUPPLIES = 'KITCHEN_SUPPLIES',
  OFFICE_SUPPLIES = 'OFFICE_SUPPLIES',
  ADVERTISING = 'ADVERTISING',
  PROMOTIONS = 'PROMOTIONS',
  INSURANCE = 'INSURANCE',
  LICENSES_PERMITS = 'LICENSES_PERMITS',
  PROFESSIONAL_FEES = 'PROFESSIONAL_FEES',
  BANK_CHARGES = 'BANK_CHARGES',
  SOFTWARE_SUBSCRIPTIONS = 'SOFTWARE_SUBSCRIPTIONS',
  DELIVERY_COSTS = 'DELIVERY_COSTS',
  PETTY_CASH = 'PETTY_CASH',
  MISCELLANEOUS = 'MISCELLANEOUS',
}

export enum IncomeCategory {
  POS_SALES = 'POS_SALES',
  DELIVERY_SALES = 'DELIVERY_SALES',
  CATERING = 'CATERING',
  OTHER_INCOME = 'OTHER_INCOME',
}

export enum ReconciliationStatus {
  PENDING = 'PENDING',
  BALANCED = 'BALANCED',
  VARIANCE = 'VARIANCE',
}

export enum BudgetPeriod {
  WEEKLY = 'WEEKLY',
  MONTHLY = 'MONTHLY',
  QUARTERLY = 'QUARTERLY',
  YEARLY = 'YEARLY',
}

export enum InvoiceStatus {
  DRAFT = 'DRAFT',
  PENDING = 'PENDING',
  PARTIALLY_PAID = 'PARTIALLY_PAID',
  PAID = 'PAID',
  OVERDUE = 'OVERDUE',
  CANCELLED = 'CANCELLED',
}

export enum TaxType {
  VAT = 'VAT',
  GST = 'GST',
  SALES_TAX = 'SALES_TAX',
  SERVICE_TAX = 'SERVICE_TAX',
  NHIL = 'NHIL',
  GETFUND_LEVY = 'GETFUND_LEVY',
  COVID_LEVY = 'COVID_LEVY',
  TOURISM_LEVY = 'TOURISM_LEVY',
}

export enum CreditTxnType {
  PURCHASE = 'PURCHASE',
  ADMIN_GRANT = 'ADMIN_GRANT',
  TRIAL_GRANT = 'TRIAL_GRANT',
  DEBIT = 'DEBIT',
  REFUND = 'REFUND',
  ADJUSTMENT = 'ADJUSTMENT',
}

export enum CreditTxnStatus {
  PENDING = 'PENDING',
  SUCCESS = 'SUCCESS',
  FAILED = 'FAILED',
  ABANDONED = 'ABANDONED',
}

export enum CreditFeatureType {
  SMS_SEND = 'SMS_SEND',
  DELIVERY_ORDER = 'DELIVERY_ORDER',
  REPORT_EXPORT = 'REPORT_EXPORT',
  KITCHEN_ORDER = 'KITCHEN_ORDER',
  COUPON_REDEMPTION = 'COUPON_REDEMPTION',
  FEEDBACK_SUBMISSION = 'FEEDBACK_SUBMISSION',
}

export enum FeatureFlagScope {
  GLOBAL = 'GLOBAL',
  ROLE = 'ROLE',
  USER = 'USER',
}

export enum FeatureFlagEnvironment {
  DEVELOPMENT = 'DEVELOPMENT',
  STAGING = 'STAGING',
  PRODUCTION = 'PRODUCTION',
}

export enum FeatureFlagAuditAction {
  FLAG_CREATED = 'FLAG_CREATED',
  FLAG_UPDATED = 'FLAG_UPDATED',
  FLAG_TOGGLED = 'FLAG_TOGGLED',
  FLAG_DELETED = 'FLAG_DELETED',
  RULE_CREATED = 'RULE_CREATED',
  RULE_UPDATED = 'RULE_UPDATED',
  RULE_DELETED = 'RULE_DELETED',
}

export enum FeedbackFormStatus {
  ACTIVE = 'ACTIVE',
  INACTIVE = 'INACTIVE',
  DRAFT = 'DRAFT',
}

export enum FeedbackQuestionType {
  ICON_CARDS = 'ICON_CARDS',
  TEXT_INPUT = 'TEXT_INPUT',
  RATING = 'RATING',
}

export enum OptionAction {
  NEXT_QUESTION = 'NEXT_QUESTION',
  THANK_YOU = 'THANK_YOU',
  FOLLOW_UP_TEXT = 'FOLLOW_UP_TEXT',
}

export enum SentimentValue {
  POSITIVE = 'POSITIVE',
  NEUTRAL = 'NEUTRAL',
  NEGATIVE = 'NEGATIVE',
}

export enum SmsProvider {
  HUBTEL = 'HUBTEL',
  BMS = 'BMS',
  TWILIO = 'TWILIO',
  ARKESEL = 'ARKESEL',
  // WhatsApp via waapi.app. Not an SMS carrier — a message CHANNEL that reuses the
  // same dispatcher/wallet/rows. Selected by the tenant's transactional toggle or
  // a campaign's `channel`, never by computeActiveProvider (which stays SMS-only).
  WHATSAPP = 'WHATSAPP',
}

/** The delivery channel a message went out on. SMS = Hubtel/BMS; WHATSAPP = waapi. */
export enum MessageChannel {
  SMS = 'SMS',
  WHATSAPP = 'WHATSAPP',
}

export enum SmsTemplateType {
  MARKETING = 'MARKETING',
  ORDER_CASH = 'ORDER_CASH',
  ORDER_PAID = 'ORDER_PAID',
}

export enum SmsCampaignStatus {
  DRAFT = 'DRAFT',
  SCHEDULED = 'SCHEDULED',
  SENDING = 'SENDING',
  COMPLETED = 'COMPLETED',
  CANCELLED = 'CANCELLED',
  FAILED = 'FAILED',
}

export enum SmsMessageStatus {
  QUEUED = 'QUEUED',
  SENT = 'SENT',
  DELIVERED = 'DELIVERED',
  // WhatsApp read receipt (ack level 3). SMS never reaches this state.
  READ = 'READ',
  FAILED = 'FAILED',
  REJECTED = 'REJECTED',
  EXPIRED = 'EXPIRED',
}

export enum WalletTxnType {
  TOP_UP = 'TOP_UP',
  DEBIT = 'DEBIT',
  REFUND = 'REFUND',
  ADJUSTMENT = 'ADJUSTMENT',
}

export enum PaystackPaymentStatus {
  PENDING = 'PENDING',
  SUCCESS = 'SUCCESS',
  FAILED = 'FAILED',
  ABANDONED = 'ABANDONED',
}

export enum CustomerSegmentType {
  TIER_BASED = 'TIER_BASED',
  RULE_BASED = 'RULE_BASED',
  MANUAL = 'MANUAL',
  ALL = 'ALL',
  GROUP_BASED = 'GROUP_BASED',
}

export enum SmsAuditAction {
  CONFIG_CREATED = 'CONFIG_CREATED',
  CONFIG_UPDATED = 'CONFIG_UPDATED',
  WALLET_TOPPED_UP = 'WALLET_TOPPED_UP',
  WALLET_DEBITED = 'WALLET_DEBITED',
  WALLET_ADJUSTED = 'WALLET_ADJUSTED',
  CAMPAIGN_CREATED = 'CAMPAIGN_CREATED',
  CAMPAIGN_SENT = 'CAMPAIGN_SENT',
  CAMPAIGN_CANCELLED = 'CAMPAIGN_CANCELLED',
  TEMPLATE_CREATED = 'TEMPLATE_CREATED',
  TEMPLATE_UPDATED = 'TEMPLATE_UPDATED',
  QUOTA_UPDATED = 'QUOTA_UPDATED',
  PROVIDER_TOGGLED = 'PROVIDER_TOGGLED',
}

export enum CouponType {
  FIXED_AMOUNT = 'FIXED_AMOUNT',
  PERCENTAGE = 'PERCENTAGE',
  FREE_ITEM = 'FREE_ITEM',
  DELIVERY_FEE = 'DELIVERY_FEE',
}

export enum CouponStatus {
  DRAFT = 'DRAFT',
  ACTIVE = 'ACTIVE',
  PAUSED = 'PAUSED',
  EXPIRED = 'EXPIRED',
  ARCHIVED = 'ARCHIVED',
}

export enum CouponChannel {
  POS = 'POS',
  ONLINE = 'ONLINE',
  ALL = 'ALL',
}

export enum CouponAudienceType {
  ALL = 'ALL',
  TIERS = 'TIERS',
  SEGMENTS = 'SEGMENTS',
  CUSTOMERS = 'CUSTOMERS',
}

export enum CouponRedemptionStatus {
  APPLIED = 'APPLIED',
  VOIDED = 'VOIDED',
}

export enum CouponAppliesTo {
  ORDER_ITEMS = 'ORDER_ITEMS',
  DELIVERY_FEE = 'DELIVERY_FEE',
  ENTIRE_ORDER = 'ENTIRE_ORDER',
}

export enum CouponAuditAction {
  COUPON_CREATED = 'COUPON_CREATED',
  COUPON_UPDATED = 'COUPON_UPDATED',
  COUPON_STATUS_CHANGED = 'COUPON_STATUS_CHANGED',
  COUPON_DELETED = 'COUPON_DELETED',
  COUPON_REDEEMED = 'COUPON_REDEEMED',
  COUPON_VOIDED = 'COUPON_VOIDED',
}

export enum PublicLinkEventType {
  PAGE_VIEW = 'PAGE_VIEW',
  MENU_VIEW = 'MENU_VIEW',
  CHECKOUT_START = 'CHECKOUT_START',
  ORDER_PLACED = 'ORDER_PLACED',
}

/**
 * Refund lifecycle for a customer-cancelled private (pre-)order. Tracked
 * separately from PaymentStatus so the async Paystack refund can fail and be
 * retried without disturbing the payment-state semantics the POS relies on.
 * NONE = cancelled with nothing to refund (unpaid, or 0% policy window).
 */
export type PrivateRefundStatus = 'NONE' | 'PROCESSING' | 'REFUNDED' | 'REFUND_PENDING';

// ── Central / super-admin domain ───────────────────────────────────────────
export enum TenantStatus {
  PENDING_SETUP = 'PENDING_SETUP',
  TRIAL = 'TRIAL',
  ACTIVE = 'ACTIVE',
  SUSPENDED = 'SUSPENDED',
  ARCHIVED = 'ARCHIVED',
}

export enum PlanTier {
  FREE = 'FREE',
  STARTER = 'STARTER',
  PROFESSIONAL = 'PROFESSIONAL',
  ENTERPRISE = 'ENTERPRISE',
}

export enum BillingCycle {
  MONTHLY = 'MONTHLY',
  ANNUAL = 'ANNUAL',
}

export enum SubscriptionStatus {
  ACTIVE = 'ACTIVE',
  PAST_DUE = 'PAST_DUE',
  CANCELLED = 'CANCELLED',
  EXPIRED = 'EXPIRED',
}

export enum SuperAdminRole {
  OWNER = 'OWNER',
  SUPPORT = 'SUPPORT',
  BILLING = 'BILLING',
}

export enum AuditCategory {
  TENANT = 'TENANT',
  SUBSCRIPTION = 'SUBSCRIPTION',
  BILLING = 'BILLING',
  IMPERSONATION = 'IMPERSONATION',
  SUPER_ADMIN = 'SUPER_ADMIN',
  PLATFORM_CONFIG = 'PLATFORM_CONFIG',
  FEATURE = 'FEATURE',
  WALLET = 'WALLET',
  API_KEY = 'API_KEY',
}

export enum BillingModel {
  SUBSCRIPTION = 'SUBSCRIPTION',
  CREDIT = 'CREDIT',
}

/**
 * Hardware the platform lends a store. The runtime source of truth is
 * `DEVICE_TYPES` in device-management.service.ts (the routes' zod enum reads
 * from it); keep the two in step.
 */
export enum DeviceType {
  LAPTOP = 'LAPTOP',
  DESKTOP = 'DESKTOP',
  TABLET = 'TABLET',
  PHONE = 'PHONE',
  PRINTER = 'PRINTER',
  SCANNER = 'SCANNER',
  MONITOR = 'MONITOR',
  CASH_DRAWER = 'CASH_DRAWER',
  ROUTER = 'ROUTER',
  OTHER = 'OTHER',
}

/** Where a lent unit is now — only ASSIGNED is "out with the store". */
export enum DeviceAssignmentStatus {
  ASSIGNED = 'ASSIGNED',
  RETURNED = 'RETURNED',
  LOST = 'LOST',
  DAMAGED = 'DAMAGED',
}

export enum LeadStatus {
  NEW = 'NEW',
  CONTACTED = 'CONTACTED',
  CONVERTED = 'CONVERTED',
  DISMISSED = 'DISMISSED',
}
