/// Domain enums, ported from `../client/src/types/index.ts`.
///
/// Each enum carries the exact backend wire value (`wire`) so (de)serialization
/// is lossless, plus a human label for the UI.
library;

enum UserRole {
  systemAdmin('SYSTEM_ADMIN', 'System Admin'),
  owner('OWNER', 'Owner'),
  admin('ADMIN', 'Admin'),
  manager('MANAGER', 'Manager'),
  cashier('CASHIER', 'Cashier'),
  driver('DRIVER', 'Driver'),
  kitchen('KITCHEN', 'Kitchen');

  const UserRole(this.wire, this.label);
  final String wire;
  final String label;

  static UserRole fromWire(String? v) =>
      UserRole.values.firstWhere((e) => e.wire == v, orElse: () => UserRole.cashier);
}

enum PaymentMethod {
  cash('CASH', 'Cash'),
  card('CARD', 'Card'),
  mobileMoney('MOBILE_MONEY', 'Mobile Money');

  const PaymentMethod(this.wire, this.label);
  final String wire;
  final String label;

  static PaymentMethod fromWire(String? v) => PaymentMethod.values
      .firstWhere((e) => e.wire == v, orElse: () => PaymentMethod.cash);
}

enum PaymentStatus {
  pending('PENDING', 'Pending'),
  completed('COMPLETED', 'Completed'),
  refunded('REFUNDED', 'Refunded');

  const PaymentStatus(this.wire, this.label);
  final String wire;
  final String label;

  static PaymentStatus fromWire(String? v) => PaymentStatus.values
      .firstWhere((e) => e.wire == v, orElse: () => PaymentStatus.pending);
}

enum OrderType {
  dineIn('DINE_IN', 'Dine-in'),
  takeAway('TAKE_AWAY', 'Take-away'),
  delivery('DELIVERY', 'Delivery');

  const OrderType(this.wire, this.label);
  final String wire;
  final String label;

  static OrderType fromWire(String? v) => OrderType.values
      .firstWhere((e) => e.wire == v, orElse: () => OrderType.dineIn);
}

enum KitchenStatus {
  newOrder('NEW', 'New'),
  preparing('PREPARING', 'Preparing'),
  ready('READY', 'Ready'),
  served('SERVED', 'Served');

  const KitchenStatus(this.wire, this.label);
  final String wire;
  final String label;

  static KitchenStatus fromWire(String? v) => KitchenStatus.values
      .firstWhere((e) => e.wire == v, orElse: () => KitchenStatus.newOrder);
}

enum SessionStatus {
  open('OPEN', 'Open'),
  closed('CLOSED', 'Closed');

  const SessionStatus(this.wire, this.label);
  final String wire;
  final String label;

  static SessionStatus fromWire(String? v) => SessionStatus.values
      .firstWhere((e) => e.wire == v, orElse: () => SessionStatus.closed);
}

enum SmsCampaignStatus {
  draft('DRAFT', 'Draft'),
  scheduled('SCHEDULED', 'Scheduled'),
  sending('SENDING', 'Sending'),
  completed('COMPLETED', 'Completed'),
  cancelled('CANCELLED', 'Cancelled'),
  failed('FAILED', 'Failed');

  const SmsCampaignStatus(this.wire, this.label);
  final String wire;
  final String label;

  static SmsCampaignStatus fromWire(String? v) => SmsCampaignStatus.values
      .firstWhere((e) => e.wire == v, orElse: () => SmsCampaignStatus.draft);
}

enum SmsTemplateType {
  marketing('MARKETING', 'Marketing'),
  orderCash('ORDER_CASH', 'Order (cash)'),
  orderPaid('ORDER_PAID', 'Order (paid)');

  const SmsTemplateType(this.wire, this.label);
  final String wire;
  final String label;

  static SmsTemplateType fromWire(String? v) => SmsTemplateType.values
      .firstWhere((e) => e.wire == v, orElse: () => SmsTemplateType.marketing);
}

enum CouponType {
  fixedAmount('FIXED_AMOUNT', 'Fixed amount'),
  percentage('PERCENTAGE', 'Percentage'),
  freeItem('FREE_ITEM', 'Free item'),
  deliveryFee('DELIVERY_FEE', 'Free delivery');

  const CouponType(this.wire, this.label);
  final String wire;
  final String label;

  static CouponType fromWire(String? v) => CouponType.values
      .firstWhere((e) => e.wire == v, orElse: () => CouponType.percentage);
}

enum CouponStatus {
  draft('DRAFT', 'Draft'),
  active('ACTIVE', 'Active'),
  paused('PAUSED', 'Paused'),
  expired('EXPIRED', 'Expired'),
  archived('ARCHIVED', 'Archived');

  const CouponStatus(this.wire, this.label);
  final String wire;
  final String label;

  static CouponStatus fromWire(String? v) => CouponStatus.values
      .firstWhere((e) => e.wire == v, orElse: () => CouponStatus.draft);
}

/// Where a percentage / fixed-amount reward lands.
enum CouponAppliesTo {
  orderItems('ORDER_ITEMS', 'Order items'),
  deliveryFee('DELIVERY_FEE', 'Delivery fee'),
  entireOrder('ENTIRE_ORDER', 'Entire order');

  const CouponAppliesTo(this.wire, this.label);
  final String wire;
  final String label;

  static CouponAppliesTo fromWire(String? v) => CouponAppliesTo.values
      .firstWhere((e) => e.wire == v, orElse: () => CouponAppliesTo.orderItems);
}

/// Which sales channel a coupon can be redeemed on.
enum CouponChannel {
  all('ALL', 'POS & Online'),
  pos('POS', 'POS only'),
  online('ONLINE', 'Online only');

  const CouponChannel(this.wire, this.label);
  final String wire;
  final String label;

  static CouponChannel fromWire(String? v) => CouponChannel.values
      .firstWhere((e) => e.wire == v, orElse: () => CouponChannel.all);
}

/// Who is allowed to use a coupon.
enum CouponAudienceType {
  all('ALL', 'Everyone'),
  customers('CUSTOMERS', 'Specific customers'),
  tiers('TIERS', 'Customer tiers'),
  segments('SEGMENTS', 'Segments');

  const CouponAudienceType(this.wire, this.label);
  final String wire;
  final String label;

  static CouponAudienceType fromWire(String? v) => CouponAudienceType.values
      .firstWhere((e) => e.wire == v, orElse: () => CouponAudienceType.all);
}

enum TransactionType {
  income('INCOME', 'Income'),
  expense('EXPENSE', 'Expense');

  const TransactionType(this.wire, this.label);
  final String wire;
  final String label;

  static TransactionType fromWire(String? v) => TransactionType.values
      .firstWhere((e) => e.wire == v, orElse: () => TransactionType.expense);
}

enum ReconciliationStatus {
  pending('PENDING', 'Pending'),
  balanced('BALANCED', 'Balanced'),
  variance('VARIANCE', 'Variance');

  const ReconciliationStatus(this.wire, this.label);
  final String wire;
  final String label;

  static ReconciliationStatus fromWire(String? v) => ReconciliationStatus.values
      .firstWhere((e) => e.wire == v, orElse: () => ReconciliationStatus.pending);
}

enum InvoiceStatus {
  draft('DRAFT', 'Draft'),
  pending('PENDING', 'Pending'),
  partiallyPaid('PARTIALLY_PAID', 'Part-paid'),
  paid('PAID', 'Paid'),
  overdue('OVERDUE', 'Overdue'),
  cancelled('CANCELLED', 'Cancelled');

  const InvoiceStatus(this.wire, this.label);
  final String wire;
  final String label;

  static InvoiceStatus fromWire(String? v) => InvoiceStatus.values
      .firstWhere((e) => e.wire == v, orElse: () => InvoiceStatus.pending);
}

enum OrderChannel {
  phone('PHONE', 'Phone'),
  walkIn('WALK_IN', 'Walk-in'),
  online('ONLINE', 'Online');

  const OrderChannel(this.wire, this.label);
  final String wire;
  final String label;

  static OrderChannel fromWire(String? v) => OrderChannel.values
      .firstWhere((e) => e.wire == v, orElse: () => OrderChannel.phone);
}

enum DeliveryOrderStatus {
  pending('PENDING', 'Pending'),
  confirmed('CONFIRMED', 'Confirmed'),
  preparing('PREPARING', 'Preparing'),
  ready('READY', 'Ready'),
  dispatched('DISPATCHED', 'Dispatched'),
  delivered('DELIVERED', 'Delivered'),
  cancelled('CANCELLED', 'Cancelled');

  const DeliveryOrderStatus(this.wire, this.label);
  final String wire;
  final String label;

  static DeliveryOrderStatus fromWire(String? v) => DeliveryOrderStatus.values
      .firstWhere((e) => e.wire == v, orElse: () => DeliveryOrderStatus.pending);
}

enum DriverStatus {
  available('AVAILABLE', 'Available'),
  onDelivery('ON_DELIVERY', 'On delivery'),
  offline('OFFLINE', 'Offline');

  const DriverStatus(this.wire, this.label);
  final String wire;
  final String label;

  static DriverStatus fromWire(String? v) => DriverStatus.values
      .firstWhere((e) => e.wire == v, orElse: () => DriverStatus.offline);
}

enum TableStatus {
  available('AVAILABLE', 'Available'),
  occupied('OCCUPIED', 'Occupied'),
  reserved('RESERVED', 'Reserved'),
  cleaning('CLEANING', 'Cleaning');

  const TableStatus(this.wire, this.label);
  final String wire;
  final String label;

  static TableStatus fromWire(String? v) => TableStatus.values
      .firstWhere((e) => e.wire == v, orElse: () => TableStatus.available);
}

enum IngredientUnit {
  kg('KG', 'kg'),
  g('G', 'g'),
  l('L', 'L'),
  ml('ML', 'ml'),
  pcs('PCS', 'pcs'),
  bag('BAG', 'bag'),
  crate('CRATE', 'crate'),
  carton('CARTON', 'carton');

  const IngredientUnit(this.wire, this.label);
  final String wire;
  final String label;

  static IngredientUnit fromWire(String? v) => IngredientUnit.values
      .firstWhere((e) => e.wire == v, orElse: () => IngredientUnit.pcs);
}

/// Optional grouping bucket for a kitchen ingredient (Proteins, Packaging, …).
/// Nullable on the model — an ingredient may be uncategorized, so [fromWire]
/// returns null (not a fallback value) for a missing/unknown wire value.
enum IngredientCategory {
  protein('PROTEIN', 'Proteins'),
  seafood('SEAFOOD', 'Fish & Seafood'),
  produce('PRODUCE', 'Produce'),
  staples('STAPLES', 'Starches'),
  dairy('DAIRY', 'Dairy & Eggs'),
  condiments('CONDIMENTS', 'Sauces'),
  pantry('PANTRY', 'Pantry & Canned'),
  beverage('BEVERAGE', 'Drinks'),
  prepared('PREPARED', 'Prepared'),
  packaging('PACKAGING', 'Packaging'),
  disposables('DISPOSABLES', 'Disposables');

  const IngredientCategory(this.wire, this.label);
  final String wire;
  final String label;

  static IngredientCategory? fromWire(String? v) {
    if (v == null) return null;
    for (final c in IngredientCategory.values) {
      if (c.wire == v) return c;
    }
    return null;
  }
}

enum PrepItemStatus {
  active('ACTIVE', 'Active'),
  depleted('DEPLETED', 'Depleted'),
  expired('EXPIRED', 'Expired');

  const PrepItemStatus(this.wire, this.label);
  final String wire;
  final String label;

  static PrepItemStatus fromWire(String? v) => PrepItemStatus.values
      .firstWhere((e) => e.wire == v, orElse: () => PrepItemStatus.active);
}

enum WasteReason {
  spoilage('SPOILAGE', 'Spoilage'),
  overPrep('OVER_PREP', 'Over-prep'),
  customerReturn('CUSTOMER_RETURN', 'Customer return'),
  damaged('DAMAGED', 'Damaged'),
  expired('EXPIRED', 'Expired'),
  spill('SPILL', 'Spill'),
  other('OTHER', 'Other');

  const WasteReason(this.wire, this.label);
  final String wire;
  final String label;

  static WasteReason fromWire(String? v) => WasteReason.values
      .firstWhere((e) => e.wire == v, orElse: () => WasteReason.other);
}

enum StockAdjustmentType {
  purchase('PURCHASE', 'Purchase'),
  sale('SALE', 'Sale'),
  returned('RETURN', 'Return'),
  damaged('DAMAGED', 'Damaged'),
  adjustment('ADJUSTMENT', 'Adjustment');

  const StockAdjustmentType(this.wire, this.label);
  final String wire;
  final String label;

  /// Whether this type adds to stock (vs subtracts).
  bool get addsStock =>
      this == StockAdjustmentType.purchase || this == StockAdjustmentType.returned;

  static StockAdjustmentType fromWire(String? v) => StockAdjustmentType.values
      .firstWhere((e) => e.wire == v, orElse: () => StockAdjustmentType.adjustment);
}
