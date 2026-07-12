import '../core/utils/json_utils.dart';
import 'enums.dart';

class User {
  const User({
    required this.id,
    required this.email,
    required this.name,
    required this.role,
    required this.isActive,
    this.phone,
    this.mustChangePassword = false,
    this.passwordExpired = false,
    this.lastLoginAt,
    this.branchIds = const [],
    this.allBranches = false,
  });

  final String id;
  final String email;
  final String name;
  final UserRole role;
  final bool isActive;
  final String? phone;
  final bool mustChangePassword;

  /// True once the tenant's password-expiry policy has elapsed for this user.
  /// Drives the same forced-reset gate as [mustChangePassword], but the reset
  /// additionally requires the current password.
  final bool passwordExpired;
  final DateTime? lastLoginAt;

  /// Branch ids this user belongs to (empty for all-branches users).
  final List<String> branchIds;

  /// Whether the user can act across every branch (admins by default).
  final bool allBranches;

  factory User.fromJson(Map<String, dynamic> json) => User(
        id: json['id'].toString(),
        email: (json['email'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        role: UserRole.fromWire(json['role'] as String?),
        isActive: asBool(json['isActive'], true),
        phone: asStringOrNull(json['phone']),
        mustChangePassword: asBool(json['mustChangePassword']),
        passwordExpired: asBool(json['passwordExpired']),
        lastLoginAt: asDateOrNull(json['lastLoginAt']),
        branchIds: (json['branchIds'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(),
        allBranches: asBool(json['allBranches'],
            const {'ADMIN', 'OWNER', 'SYSTEM_ADMIN'}
                .contains(json['role'] as String?)),
      );

  /// Top-level roles that get full admin UI access. OWNER is business-full;
  /// SYSTEM_ADMIN and ADMIN bypass every check. Billing-only surfaces are gated
  /// separately via `permissions.can('billing.manage')`.
  bool get isAdmin =>
      role == UserRole.admin ||
      role == UserRole.owner ||
      role == UserRole.systemAdmin;
  bool get isManager => role == UserRole.manager;

  /// Branch SETUP — multi-branch mode, stock/receipt-identity modes, and
  /// creating or deactivating locations.
  ///
  /// Platform staff only, so NARROWER than [isAdmin] on both sides: the shop's
  /// OWNER and its tenant-side ADMIN are both excluded. Branch setup is
  /// provisioning, not a shop setting — turning on PER_BRANCH stock rewires the POS
  /// money path — so no shop-side account performs it. Mirrors the server's role
  /// guard in `branches.routes.ts`; that guard is the boundary, this is UX.
  /// Everyone still USES branches (the switcher, branch reports, stock transfers)
  /// through `branches.view`.
  bool get canSetupBranches => role == UserRole.systemAdmin;

  User copyWith({bool? mustChangePassword, bool? passwordExpired}) => User(
        id: id,
        email: email,
        name: name,
        role: role,
        isActive: isActive,
        phone: phone,
        mustChangePassword: mustChangePassword ?? this.mustChangePassword,
        passwordExpired: passwordExpired ?? this.passwordExpired,
        lastLoginAt: lastLoginAt,
        branchIds: branchIds,
        allBranches: allBranches,
      );
}

/// Tenant context resolved from the Firebase ID-token custom claims
/// (`tenantId`, `tenantSlug`) — see `../client/src/api/auth.ts`.
class TenantInfo {
  const TenantInfo({required this.id, required this.name, required this.slug});

  final String id;
  final String name;
  final String slug;

  factory TenantInfo.fromClaims(Map<String, dynamic> claims) => TenantInfo(
        id: (claims['tenantId'] ?? '').toString(),
        name: (claims['tenantSlug'] ?? '').toString(),
        slug: (claims['tenantSlug'] ?? '').toString(),
      );
}
