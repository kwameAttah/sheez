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
  final double totalSales;
  final int totalTransactions;

  factory DashboardActiveSession.fromJson(Map<String, dynamic> json) =>
      DashboardActiveSession(
        id: json['id'].toString(),
        sessionNumber: (json['sessionNumber'] ?? '').toString(),
        openedBy: (json['openedBy'] ?? '').toString(),
        openedAt: asDate(json['openedAt']),
        totalSales: asDouble(json['totalSales']),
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

  final double todaySales;
  final double weekSales;
  final double monthSales;
  final int todayTransactions;
  final int activeProducts;
  final int lowStockCount;
  final DashboardActiveSession? activeSession;

  factory DashboardStats.fromJson(Map<String, dynamic> json) => DashboardStats(
        todaySales: asDouble(json['todaySales']),
        weekSales: asDouble(json['weekSales']),
        monthSales: asDouble(json['monthSales']),
        todayTransactions: asInt(json['todayTransactions']),
        activeProducts: asInt(json['activeProducts']),
        lowStockCount: asInt(json['lowStockCount']),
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
