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

/// A tenant-defined customer label (e.g. "VIP", "Wholesale") used to segment
/// customers. The server auto-mirrors each group to an SMS audience segment.
/// Mirrors [CustomerTier]'s shape.
class CustomerGroup {
  const CustomerGroup({
    required this.id,
    required this.name,
    required this.color,
    this.description,
    this.isActive = true,
    this.customerCount,
  });

  final String id;
  final String name;
  final String color;
  final String? description;
  final bool isActive;
  final int? customerCount;

  factory CustomerGroup.fromJson(Map<String, dynamic> json) {
    final count = json['_count'] as Map<String, dynamic>?;
    return CustomerGroup(
      id: json['id'].toString(),
      name: (json['name'] ?? '').toString(),
      color: (json['color'] ?? '#677a54').toString(),
      description: asStringOrNull(json['description']),
      isActive: asBool(json['isActive'], true),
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
    this.groupIds = const [],
    this.smsOptIn = true,
    this.smsOptInAt,
    this.smsOptOutAt,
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

  /// Ids of the customer groups this customer belongs to.
  final List<String> groupIds;

  /// Whether the customer has opted in to SMS marketing. Defaults to true when
  /// absent (existing customers are opted in unless they explicitly opt out).
  final bool smsOptIn;
  final DateTime? smsOptInAt;
  final DateTime? smsOptOutAt;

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
      groupIds:
          (json['groupIds'] as List?)?.map((e) => e.toString()).toList() ??
              const [],
      smsOptIn: asBool(json['smsOptIn'], true),
      smsOptInAt: asDateOrNull(json['smsOptInAt']),
      smsOptOutAt: asDateOrNull(json['smsOptOutAt']),
    );
  }
}

/// A soft-deleted customer sitting in the trash (`GET /customers/deleted`).
/// Deleting moves the record out of the live customer collection entirely — it
/// stops showing up in the list, POS lookup, SMS audiences and reports — but it
/// keeps its original id, so [restore] puts it back with its order history
/// still attached.
class DeletedCustomer {
  const DeletedCustomer({
    required this.id,
    required this.name,
    required this.phone,
    required this.totalOrders,
    required this.totalSpent,
    this.email,
    this.deletedAt,
    this.deletedBy,
  });

  final String id;
  final String name;
  final String phone;
  final int totalOrders;
  final double totalSpent;
  final String? email;
  final DateTime? deletedAt;

  /// Name of the staff member who deleted it (null for older entries).
  final String? deletedBy;

  factory DeletedCustomer.fromJson(Map<String, dynamic> json) => DeletedCustomer(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        phone: (json['phone'] ?? '').toString(),
        totalOrders: asInt(json['totalOrders']),
        totalSpent: asDouble(json['totalSpent']),
        email: asStringOrNull(json['email']),
        deletedAt: asDateOrNull(json['deletedAt']),
        deletedBy: asStringOrNull(json['deletedBy']),
      );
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
