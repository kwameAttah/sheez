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
    this.lastLoginAt,
  });

  final String id;
  final String email;
  final String name;
  final UserRole role;
  final bool isActive;
  final String? phone;
  final bool mustChangePassword;
  final DateTime? lastLoginAt;

  factory User.fromJson(Map<String, dynamic> json) => User(
        id: json['id'].toString(),
        email: (json['email'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        role: UserRole.fromWire(json['role'] as String?),
        isActive: asBool(json['isActive'], true),
        phone: asStringOrNull(json['phone']),
        mustChangePassword: asBool(json['mustChangePassword']),
        lastLoginAt: asDateOrNull(json['lastLoginAt']),
      );

  bool get isAdmin => role == UserRole.admin;
  bool get isManager => role == UserRole.manager;

  User copyWith({bool? mustChangePassword}) => User(
        id: id,
        email: email,
        name: name,
        role: role,
        isActive: isActive,
        phone: phone,
        mustChangePassword: mustChangePassword ?? this.mustChangePassword,
        lastLoginAt: lastLoginAt,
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
