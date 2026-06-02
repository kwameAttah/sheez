/// Domain enums, ported from `../client/src/types/index.ts`.
///
/// Each enum carries the exact backend wire value (`wire`) so (de)serialization
/// is lossless, plus a human label for the UI.
library;

enum UserRole {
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
