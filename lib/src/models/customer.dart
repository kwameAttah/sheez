import '../core/utils/json_utils.dart';

class CustomerTier {
  const CustomerTier({
    required this.id,
    required this.name,
    required this.color,
    required this.sortOrder,
    required this.isDefault,
    required this.isActive,
    this.minOrders,
    this.minSpent,
    this.customerCount,
  });

  final String id;
  final String name;
  final String color;
  final int sortOrder;
  final bool isDefault;
  final bool isActive;
  final int? minOrders;
  final double? minSpent;
  final int? customerCount;

  factory CustomerTier.fromJson(Map<String, dynamic> json) {
    final count = json['_count'] as Map<String, dynamic>?;
    return CustomerTier(
      id: json['id'].toString(),
      name: (json['name'] ?? '').toString(),
      color: (json['color'] ?? '#677a54').toString(),
      sortOrder: asInt(json['sortOrder']),
      isDefault: asBool(json['isDefault']),
      isActive: asBool(json['isActive'], true),
      minOrders: json['minOrders'] == null ? null : asInt(json['minOrders']),
      minSpent: asDoubleOrNull(json['minSpent']),
      customerCount: count == null ? null : asInt(count['customers']),
    );
  }
}

class Customer {
  const Customer({
    required this.id,
    required this.name,
    required this.phone,
    required this.totalOrders,
    required this.totalSpent,
    this.email,
    this.defaultAddress,
    this.notes,
    this.gender,
    this.tierName,
    this.tierColor,
    this.lastOrderAt,
  });

  final String id;
  final String name;
  final String phone;
  final int totalOrders;
  final double totalSpent;
  final String? email;
  final String? defaultAddress;
  final String? notes;

  /// `'MALE'` / `'FEMALE'` / null. Null = legacy or POS/storefront-created.
  final String? gender;
  final String? tierName;
  final String? tierColor;
  final DateTime? lastOrderAt;

  String get genderLabel =>
      gender == 'MALE' ? 'Male' : gender == 'FEMALE' ? 'Female' : 'Unspecified';

  factory Customer.fromJson(Map<String, dynamic> json) {
    final tier = json['tier'] as Map<String, dynamic>?;
    return Customer(
      id: json['id'].toString(),
      name: (json['name'] ?? '').toString(),
      phone: (json['phone'] ?? '').toString(),
      totalOrders: asInt(json['totalOrders']),
      totalSpent: asDouble(json['totalSpent']),
      email: asStringOrNull(json['email']),
      defaultAddress: asStringOrNull(json['defaultAddress']),
      notes: asStringOrNull(json['notes']),
      gender: asStringOrNull(json['gender']),
      tierName: tier?['name']?.toString(),
      tierColor: tier?['color']?.toString(),
      lastOrderAt: asDateOrNull(json['lastOrderAt']),
    );
  }
}

/// Aggregate customer counts for the Customers page stat cards. Recomputed per
/// selected period (server `GET /customers/stats?period=`).
class CustomerStats {
  const CustomerStats({
    required this.total,
    required this.male,
    required this.female,
  });

  final int total;
  final int male;
  final int female;

  /// Customers with no recorded gender (legacy / POS / storefront / import).
  int get unspecified => (total - male - female).clamp(0, total);

  factory CustomerStats.fromJson(Map<String, dynamic> json) => CustomerStats(
        total: asInt(json['total']),
        male: asInt(json['male']),
        female: asInt(json['female']),
      );
}
