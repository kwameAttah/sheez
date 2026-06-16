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
  });

  final String id;
  final String name;
  final String code;
  final bool isActive;
  final String? address;
  final String? phone;
  final String? email;

  factory Branch.fromJson(Map<String, dynamic> json) => Branch(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        code: (json['code'] ?? '').toString(),
        isActive: asBool(json['isActive'], true),
        address: asStringOrNull(json['address']),
        phone: asStringOrNull(json['phone']),
        email: asStringOrNull(json['email']),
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
    required this.defaultBranchId,
  });

  final bool multiBranchEnabled;
  final String stockMode;
  final String identityMode;
  final String defaultBranchId;

  factory BranchingConfig.fromJson(Map<String, dynamic> json) => BranchingConfig(
        multiBranchEnabled: asBool(json['multiBranchEnabled']),
        stockMode: (json['stockMode'] ?? 'SHARED').toString(),
        identityMode: (json['identityMode'] ?? 'CENTRAL').toString(),
        defaultBranchId: (json['defaultBranchId'] ?? 'main').toString(),
      );

  static const off = BranchingConfig(
    multiBranchEnabled: false,
    stockMode: 'SHARED',
    identityMode: 'CENTRAL',
    defaultBranchId: 'main',
  );
}
