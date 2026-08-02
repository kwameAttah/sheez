import '../core/utils/json_utils.dart';

class DashboardActiveSession {
  const DashboardActiveSession({
    required this.id,
    required this.sessionNumber,
    required this.openedBy,
    required this.openedAt,
    required this.totalSales,
    required this.totalTransactions,
  });

  final String id;
  final String sessionNumber;
  final String openedBy;
  final DateTime openedAt;

  /// Null when the viewer lacks `dashboard.sales_today` — the session is still
  /// shown (identity is not sensitive) but its takings are withheld.
  final double? totalSales;
  final int totalTransactions;

  factory DashboardActiveSession.fromJson(Map<String, dynamic> json) =>
      DashboardActiveSession(
        id: json['id'].toString(),
        sessionNumber: (json['sessionNumber'] ?? '').toString(),
        openedBy: (json['openedBy'] ?? '').toString(),
        openedAt: asDate(json['openedAt']),
        totalSales: asDoubleOrNull(json['totalSales']),
        totalTransactions: asInt(json['totalTransactions']),
      );
}

class DashboardStats {
  const DashboardStats({
    required this.todaySales,
    required this.weekSales,
    required this.monthSales,
    required this.todayTransactions,
    required this.activeProducts,
    required this.lowStockCount,
    this.activeSession,
  });

  // Figures the caller's role may not see arrive as null (the server strips
  // them per the `dashboard.*` permissions). The dashboard page also hides the
  // matching card, so a null here is never rendered — it just means "withheld".
  final double? todaySales;
  final double? weekSales;
  final double? monthSales;
  final int? todayTransactions;
  final int activeProducts;
  final int? lowStockCount;
  final DashboardActiveSession? activeSession;

  factory DashboardStats.fromJson(Map<String, dynamic> json) => DashboardStats(
        todaySales: asDoubleOrNull(json['todaySales']),
        weekSales: asDoubleOrNull(json['weekSales']),
        monthSales: asDoubleOrNull(json['monthSales']),
        todayTransactions: asIntOrNull(json['todayTransactions']),
        activeProducts: asInt(json['activeProducts']),
        lowStockCount: asIntOrNull(json['lowStockCount']),
        activeSession: json['activeSession'] is Map<String, dynamic>
            ? DashboardActiveSession.fromJson(
                json['activeSession'] as Map<String, dynamic>)
            : null,
      );
}

// ---------------------------------------------------------------------------
// Stat-card drill-downs — the detail behind each tappable dashboard card.
// Every figure here is a decomposition of the number on the card, computed
// server-side from the SAME query, so the parts always add up to the whole.
// ---------------------------------------------------------------------------

/// One slice of a breakdown: a payment method, an order type. [key] is the raw
/// wire enum (`CASH`, `TAKE_AWAY`, …) — the UI maps it to a label.
class DashboardSlice {
  const DashboardSlice({
    required this.key,
    required this.total,
    required this.count,
  });

  final String key;
  final double total;
  final int count;

  factory DashboardSlice.fromJson(Map<String, dynamic> json) => DashboardSlice(
        key: (json['key'] ?? '').toString(),
        total: asDouble(json['total']),
        count: asInt(json['count']),
      );
}

/// One of today's receipts, as listed in the "Today's sales" detail sheet.
class DashboardReceipt {
  const DashboardReceipt({
    required this.id,
    required this.receiptNumber,
    required this.createdAt,
    required this.total,
    required this.paymentMethod,
    required this.orderType,
    this.cashier,
  });

  final String id;
  final String receiptNumber;
  final DateTime createdAt;
  final double total;
  final String paymentMethod;
  final String orderType;
  final String? cashier;

  factory DashboardReceipt.fromJson(Map<String, dynamic> json) =>
      DashboardReceipt(
        id: (json['id'] ?? '').toString(),
        receiptNumber: (json['receiptNumber'] ?? '').toString(),
        createdAt: asDate(json['createdAt']),
        total: asDouble(json['total']),
        paymentMethod: (json['paymentMethod'] ?? 'CASH').toString(),
        orderType: (json['orderType'] ?? 'DINE_IN').toString(),
        cashier: asStringOrNull(json['cashier']),
      );
}

/// Detail behind the "Today's sales" and "Transactions" cards.
class DashboardTodayBreakdown {
  const DashboardTodayBreakdown({
    required this.total,
    required this.count,
    required this.average,
    required this.byPaymentMethod,
    required this.byOrderType,
    required this.receiptScope,
    required this.receiptCount,
    required this.receipts,
  });

  final double total;
  final int count;
  final double average;
  final List<DashboardSlice> byPaymentMethod;
  final List<DashboardSlice> byOrderType;

  /// Whose receipts [receipts] holds: `all` (the store's), `own` (just this
  /// user's — the rule non-managers get on the Sales page too), or `none` (the
  /// viewer can see the day's totals but not individual sales records).
  final String receiptScope;

  /// Receipts in scope, which may exceed `receipts.length` (it is one page).
  final int receiptCount;
  final List<DashboardReceipt> receipts;

  factory DashboardTodayBreakdown.fromJson(Map<String, dynamic> json) =>
      DashboardTodayBreakdown(
        total: asDouble(json['total']),
        count: asInt(json['count']),
        average: asDouble(json['average']),
        byPaymentMethod:
            asMapList(json['byPaymentMethod']).map(DashboardSlice.fromJson).toList(),
        byOrderType:
            asMapList(json['byOrderType']).map(DashboardSlice.fromJson).toList(),
        receiptScope: (json['receiptScope'] ?? 'none').toString(),
        receiptCount: asInt(json['receiptCount']),
        receipts: asMapList(json['receipts']).map(DashboardReceipt.fromJson).toList(),
      );
}

/// One day of the week-to-date run. Zero-filled server-side, so a quiet day is
/// a ₵0 bar rather than a gap.
class DashboardDayTotal {
  const DashboardDayTotal({
    required this.date,
    required this.total,
    required this.count,
  });

  final DateTime date;
  final double total;
  final int count;

  factory DashboardDayTotal.fromJson(Map<String, dynamic> json) =>
      DashboardDayTotal(
        // `YYYY-MM-DD` from the server's local day key — parse as a plain local
        // date (DateTime.parse would read a bare date as local anyway, but be
        // explicit that this is a calendar day, not an instant).
        date: asDateOrNull(json['date']) ?? DateTime.now(),
        total: asDouble(json['total']),
        count: asInt(json['count']),
      );
}

/// Detail behind the "This week" card.
class DashboardWeekBreakdown {
  const DashboardWeekBreakdown({
    required this.total,
    required this.count,
    required this.average,
    required this.days,
    required this.byPaymentMethod,
    required this.previousTotal,
    required this.previousCount,
  });

  final double total;
  final int count;
  final double average;
  final List<DashboardDayTotal> days;
  final List<DashboardSlice> byPaymentMethod;

  /// The same elapsed slice of last week (Sunday → this weekday and time), so
  /// the comparison is like-for-like rather than week-to-date vs a full week.
  final double previousTotal;
  final int previousCount;

  factory DashboardWeekBreakdown.fromJson(Map<String, dynamic> json) =>
      DashboardWeekBreakdown(
        total: asDouble(json['total']),
        count: asInt(json['count']),
        average: asDouble(json['average']),
        days: asMapList(json['days']).map(DashboardDayTotal.fromJson).toList(),
        byPaymentMethod:
            asMapList(json['byPaymentMethod']).map(DashboardSlice.fromJson).toList(),
        previousTotal: asDouble(json['previousTotal']),
        previousCount: asInt(json['previousCount']),
      );
}

/// One product at or below its minimum stock.
class DashboardLowStockItem {
  const DashboardLowStockItem({
    required this.name,
    required this.quantity,
    required this.minStock,
    required this.deficit,
    this.sku,
    this.categoryName,
  });

  final String name;
  final double quantity;
  final double minStock;

  /// How far below the minimum this product is (`minStock - quantity`).
  final double deficit;
  final String? sku;
  final String? categoryName;

  factory DashboardLowStockItem.fromJson(Map<String, dynamic> json) =>
      DashboardLowStockItem(
        name: (json['name'] ?? '').toString(),
        quantity: asDouble(json['quantity']),
        minStock: asDouble(json['minStock']),
        deficit: asDouble(json['deficit']),
        sku: asStringOrNull(json['sku']),
        categoryName: asStringOrNull(json['categoryName']),
      );
}

/// Detail behind the "Low stock" card. [count] is the full total; [items] may
/// be a capped page of it.
class DashboardLowStock {
  const DashboardLowStock({required this.count, required this.items});

  final int count;
  final List<DashboardLowStockItem> items;

  factory DashboardLowStock.fromJson(Map<String, dynamic> json) =>
      DashboardLowStock(
        count: asInt(json['count']),
        items:
            asMapList(json['items']).map(DashboardLowStockItem.fromJson).toList(),
      );
}

class TopProduct {
  const TopProduct({
    required this.productId,
    required this.productName,
    required this.quantitySold,
    required this.totalRevenue,
  });

  final String productId;
  final String productName;
  final double quantitySold;
  final double totalRevenue;

  factory TopProduct.fromJson(Map<String, dynamic> json) => TopProduct(
        productId: (json['productId'] ?? '').toString(),
        productName: (json['productName'] ?? '').toString(),
        quantitySold: asDouble(json['quantitySold']),
        totalRevenue: asDouble(json['totalRevenue']),
      );
}

class SalesChartPoint {
  const SalesChartPoint({
    required this.date,
    required this.total,
    required this.count,
  });

  final String date;
  final double total;
  final int count;

  factory SalesChartPoint.fromJson(Map<String, dynamic> json) => SalesChartPoint(
        date: (json['date'] ?? '').toString(),
        total: asDouble(json['total']),
        count: asInt(json['count']),
      );
}
