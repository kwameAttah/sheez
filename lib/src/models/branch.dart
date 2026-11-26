import '../core/utils/json_utils.dart';

/// A shop location. Mirrors the server `branchService` shape and
/// `../client/src/api/branches.ts`.
class Branch {
  const Branch({
    required this.id,
    required this.name,
    required this.code,
    required this.isActive,
    this.address,
    this.phone,
    this.email,
    this.kitchenDisplay = true,
  });

  final String id;
  final String name;
  final String code;
  final bool isActive;
  final String? address;
  final String? phone;
  final String? email;

  /// Whether orders taken at this branch go to the Kitchen Display. Off for a
  /// counter that sells straight over it (a pastry shop beside a restaurant).
  /// Absent reads as on.
  final bool kitchenDisplay;

  factory Branch.fromJson(Map<String, dynamic> json) => Branch(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        code: (json['code'] ?? '').toString(),
        isActive: asBool(json['isActive'], true),
        address: asStringOrNull(json['address']),
        phone: asStringOrNull(json['phone']),
        email: asStringOrNull(json['email']),
        kitchenDisplay: asBool(json['kitchenDisplay'], true),
      );
}

/// Tenant branching configuration (`tenants/{t}/settings/branching`).
/// `stockMode`/`identityMode` are kept as the raw wire strings
/// (`SHARED`/`PER_BRANCH`, `CENTRAL`/`PER_BRANCH`) the API expects.
class BranchingConfig {
  const BranchingConfig({
    required this.multiBranchEnabled,
    required this.stockMode,
    required this.identityMode,
    required this.billingMode,
    required this.defaultBranchId,
  });

  final bool multiBranchEnabled;
  final String stockMode;
  final String identityMode;

  /// 'CENTRAL' = one subscription for the whole store; 'PER_BRANCH' = each
  /// branch billed separately. Only settable when multi-branch is on.
  final String billingMode;
  final String defaultBranchId;

  bool get perBranchBilling => billingMode == 'PER_BRANCH';

  factory BranchingConfig.fromJson(Map<String, dynamic> json) => BranchingConfig(
        multiBranchEnabled: asBool(json['multiBranchEnabled']),
        stockMode: (json['stockMode'] ?? 'SHARED').toString(),
        identityMode: (json['identityMode'] ?? 'CENTRAL').toString(),
        billingMode: (json['billingMode'] ?? 'CENTRAL').toString(),
        defaultBranchId: (json['defaultBranchId'] ?? 'main').toString(),
      );

  static const off = BranchingConfig(
    multiBranchEnabled: false,
    stockMode: 'SHARED',
    identityMode: 'CENTRAL',
    billingMode: 'CENTRAL',
    defaultBranchId: 'main',
  );
}
