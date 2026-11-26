import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../models/branch.dart';
import '../../auth/application/auth_controller.dart';
import '../../offline/data/offline_db.dart';

/// Port of `../client/src/api/branches.ts`.
class BranchesRepository {
  BranchesRepository(this._api);
  final ApiClient _api;

  Future<List<Branch>> list({bool includeInactive = false}) =>
      _api.get<List<Branch>>(
        '/branches',
        query: {'includeInactive': includeInactive},
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Branch.fromJson)
            .toList(),
      );

  Future<BranchingConfig> getConfig() => _api.get<BranchingConfig>(
        '/branches/config',
        parse: (d) => BranchingConfig.fromJson(d as Map<String, dynamic>),
      );

  Future<BranchingConfig> updateConfig({
    bool? multiBranchEnabled,
    String? stockMode,
    String? identityMode,
    String? billingMode,
  }) =>
      _api.put<BranchingConfig>(
        '/branches/config',
        body: {
          if (multiBranchEnabled != null) 'multiBranchEnabled': multiBranchEnabled,
          if (stockMode != null) 'stockMode': stockMode,
          if (identityMode != null) 'identityMode': identityMode,
          if (billingMode != null) 'billingMode': billingMode,
        },
        parse: (d) => BranchingConfig.fromJson(d as Map<String, dynamic>),
      );

  Future<Branch> create({
    required String name,
    required String code,
    String? address,
    String? phone,
    String? email,
  }) =>
      _api.post<Branch>(
        '/branches',
        body: {
          'name': name,
          'code': code,
          if (address != null && address.isNotEmpty) 'address': address,
          if (phone != null && phone.isNotEmpty) 'phone': phone,
          if (email != null && email.isNotEmpty) 'email': email,
        },
        parse: (d) => Branch.fromJson(d as Map<String, dynamic>),
      );

  Future<Branch> update(
    String id, {
    String? name,
    String? address,
    String? phone,
    String? email,
    bool? isActive,
    bool? kitchenDisplay,
  }) =>
      _api.patch<Branch>(
        '/branches/$id',
        body: {
          if (name != null) 'name': name,
          if (address != null) 'address': address,
          if (phone != null) 'phone': phone,
          if (email != null) 'email': email,
          if (isActive != null) 'isActive': isActive,
          if (kitchenDisplay != null) 'kitchenDisplay': kitchenDisplay,
        },
        parse: (d) => Branch.fromJson(d as Map<String, dynamic>),
      );

  Future<void> deactivate(String id) => _api.delete('/branches/$id');
}

final branchesRepositoryProvider = Provider<BranchesRepository>(
  (ref) => BranchesRepository(ref.watch(apiClientProvider)),
);

/// Tenant branching config. NOT autoDispose — the switcher, header sync and
/// per-page guards all read it app-wide; watches the tenant id so it refetches
/// on a logout→login tenant switch.
final branchingConfigProvider = FutureProvider<BranchingConfig>((ref) {
  ref.watch(currentTenantIdProvider);
  return ref.watch(branchesRepositoryProvider).getConfig();
});

/// All branches the caller can reach (membership-filtered server-side). Tenant
/// scoped like the config.
final branchesListProvider = FutureProvider<List<Branch>>((ref) {
  ref.watch(currentTenantIdProvider);
  return ref.watch(branchesRepositoryProvider).list();
});

/// All branches incl. inactive — for the management page (admins see every one).
final manageBranchesProvider = FutureProvider.autoDispose<List<Branch>>((ref) {
  ref.watch(currentTenantIdProvider);
  return ref.watch(branchesRepositoryProvider).list(includeInactive: true);
});

/// Active branches only, in list order — what the switcher offers.
final activeBranchesProvider = Provider<List<Branch>>((ref) {
  final all = ref.watch(branchesListProvider).valueOrNull ?? const <Branch>[];
  return all.where((b) => b.isActive).toList();
});

/// The user's chosen active branch, persisted per-tenant in the offline `meta`
/// Hive box so it survives an app restart and resets on a tenant switch.
final activeBranchIdProvider =
    NotifierProvider<ActiveBranchNotifier, String?>(ActiveBranchNotifier.new);

class ActiveBranchNotifier extends Notifier<String?> {
  static const _key = 'activeBranchId';

  @override
  String? build() {
    final tenantId = ref.watch(currentTenantIdProvider);
    if (tenantId != null) _restore(tenantId); // hydrate asynchronously
    return null;
  }

  Future<void> _restore(String tenantId) async {
    try {
      final box = await OfflineDb.openBox(tenantId, OfflineDb.meta);
      final saved = box.get(_key);
      if (saved is String && saved.isNotEmpty) state = saved;
    } catch (_) {/* best-effort — falls back to first active branch */}
  }

  Future<void> select(String id) async {
    state = id;
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null) return;
    try {
      final box = await OfflineDb.openBox(tenantId, OfflineDb.meta);
      await box.put(_key, id);
    } catch (_) {/* best-effort */}
  }
}

/// The branch the app is currently acting as: the user's selection if still
/// valid, else the first active branch. null when there are no branches yet.
final currentBranchProvider = Provider<Branch?>((ref) {
  final active = ref.watch(activeBranchesProvider);
  if (active.isEmpty) return null;
  final selected = ref.watch(activeBranchIdProvider);
  return active.firstWhere((b) => b.id == selected, orElse: () => active.first);
});

/// Whether the branch switcher / branch UI should show at all: multi-branch
/// enabled AND more than one active branch to switch between.
final isMultiBranchActiveProvider = Provider<bool>((ref) {
  final cfg = ref.watch(branchingConfigProvider).valueOrNull;
  final active = ref.watch(activeBranchesProvider);
  return (cfg?.multiBranchEnabled ?? false) && active.length > 1;
});

/// Side-effect provider: pushes the resolved active-branch id onto the shared
/// [ApiClient] so its request interceptor sends `x-branch-id`. Kept alive by the
/// app shell. Header is omitted (null) whenever multi-branch is off, so
/// single-location tenants are byte-identical to before.
final branchHeaderSyncProvider = Provider<String?>((ref) {
  final cfg = ref.watch(branchingConfigProvider).valueOrNull;
  final api = ref.watch(apiClientProvider);
  final header = (cfg?.multiBranchEnabled ?? false)
      ? ref.watch(currentBranchProvider)?.id
      : null;
  api.branchId = header;
  return header;
});
