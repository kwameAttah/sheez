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
