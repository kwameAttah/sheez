import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';
import '../../../models/enums.dart';
import '../../auth/application/auth_controller.dart';

class PermissionItem {
  const PermissionItem({required this.key, required this.name, this.description});
  final String key;
  final String name;
  final String? description;

  factory PermissionItem.fromJson(Map<String, dynamic> json) => PermissionItem(
        key: (json['key'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        description: asStringOrNull(json['description']),
      );
}

class PermissionGroup {
  const PermissionGroup({required this.group, required this.permissions});
  final String group;
  final List<PermissionItem> permissions;

  factory PermissionGroup.fromJson(Map<String, dynamic> json) => PermissionGroup(
        group: (json['group'] ?? '').toString(),
        permissions:
            asMapList(json['permissions']).map(PermissionItem.fromJson).toList(),
      );
}

/// Port of `../client/src/api/permissions.ts`.
class RolesRepository {
  RolesRepository(this._api);
  final ApiClient _api;

  Future<List<PermissionGroup>> listPermissions() => _api.get<List<PermissionGroup>>(
        '/permissions',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(PermissionGroup.fromJson)
            .toList(),
      );

  Future<Set<String>> rolePermissions(String role) => _api.get<Set<String>>(
        '/permissions/roles/$role',
        parse: (d) =>
            (d as List? ?? const []).map((e) => e.toString()).toSet(),
      );

  Future<void> setRolePermissions(String role, Set<String> permissions) =>
      _api.put<void>('/permissions/roles/$role',
          body: {'permissions': permissions.toList()}, parse: (_) {});

  /// The signed-in user's own resolved permission keys (atomic privileges).
  /// `GET /permissions/me` returns a flat list of granted keys.
  Future<Set<String>> myPermissions() => _api.get<Set<String>>(
        '/permissions/me',
        parse: (d) =>
            (d as List? ?? const []).map((e) => e.toString()).toSet(),
      );
}

final rolesRepositoryProvider =
    Provider<RolesRepository>((ref) => RolesRepository(ref.watch(apiClientProvider)));

final permissionGroupsProvider =
    FutureProvider.autoDispose<List<PermissionGroup>>(
  (ref) => ref.watch(rolesRepositoryProvider).listPermissions(),
);

final rolePermissionsProvider =
    FutureProvider.autoDispose.family<Set<String>, String>(
  (ref, role) => ref.watch(rolesRepositoryProvider).rolePermissions(role),
);

/// The current user's resolved permissions — drives nav/feature gating.
/// ADMIN is granted everything (server-side, and bypassed client-side).
final myPermissionsProvider = FutureProvider<Set<String>>((ref) {
  ref.watch(currentTenantIdProvider); // rebuild on tenant switch (logout → login)
  return ref.watch(rolesRepositoryProvider).myPermissions();
});

/// Atomic-privilege checker with ADMIN bypass. Watch [permissionsProvider] and
/// call e.g. `perms.can('products.create')` to gate an individual action/button.
class Permissions {
  const Permissions({required this.isAdmin, required this.keys});
  final bool isAdmin;
  final Set<String> keys;
  bool can(String permission) => isAdmin || keys.contains(permission);
}

final permissionsProvider = Provider<Permissions>((ref) {
  final role = ref.watch(authControllerProvider).valueOrNull?.user?.role;
  final keys = ref.watch(myPermissionsProvider).valueOrNull ?? const <String>{};
  // ADMIN and SYSTEM_ADMIN bypass (always all permissions). OWNER is NOT a
  // bypass — it relies on its granted keys (all except feature flags + billing).
  final isAdmin = role == UserRole.admin || role == UserRole.systemAdmin;
  return Permissions(isAdmin: isAdmin, keys: keys);
});
