import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../models/enums.dart';
import '../../../models/user.dart';

/// Port of `../client/src/api/users.ts`.
class UsersRepository {
  UsersRepository(this._api);
  final ApiClient _api;

  Future<List<User>> list() => _api.get<List<User>>(
        '/users',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(User.fromJson)
            .toList(),
      );

  Future<User> create({
    required String name,
    required String email,
    required String password,
    required UserRole role,
    String? phone,
    List<String>? branchIds,
    bool? allBranches,
  }) =>
      _api.post<User>('/users',
          body: {
            'name': name,
            'email': email,
            'password': password,
            'role': role.wire,
            if (phone != null && phone.isNotEmpty) 'phone': phone,
            if (branchIds != null) 'branchIds': branchIds,
            if (allBranches != null) 'allBranches': allBranches,
          },
          parse: (d) => User.fromJson(d as Map<String, dynamic>));

  Future<User> update(String id,
          {String? name,
          UserRole? role,
          String? phone,
          bool? isActive,
          List<String>? branchIds,
          bool? allBranches}) =>
      _api.put<User>('/users/$id',
          body: {
            if (name != null) 'name': name,
            if (role != null) 'role': role.wire,
            if (phone != null) 'phone': phone,
            if (isActive != null) 'isActive': isActive,
            if (branchIds != null) 'branchIds': branchIds,
            if (allBranches != null) 'allBranches': allBranches,
          },
          parse: (d) => User.fromJson(d as Map<String, dynamic>));

  Future<void> resetPassword(String id, String password) =>
      _api.post<void>('/users/$id/reset-password',
          body: {'password': password}, parse: (_) {});

  Future<void> delete(String id) => _api.delete('/users/$id');
}

final usersRepositoryProvider = Provider<UsersRepository>(
  (ref) => UsersRepository(ref.watch(apiClientProvider)),
);

final usersListProvider = FutureProvider.autoDispose<List<User>>(
  (ref) => ref.watch(usersRepositoryProvider).list(),
);
