import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../../../models/enums.dart';
import '../../auth/application/auth_controller.dart';
import '../../dashboard/data/dashboard_repository.dart';
import '../../inventory/data/inventory_repository.dart';
import '../../pos/data/pos_repository.dart';
import '../../sales/data/sales_repository.dart';
import '../data/system_repository.dart';

/// The tenant a SYSTEM_ADMIN operator is currently acting on (support session /
/// console picker), or null. This is the CLIENT half of the acting-tenant
/// mechanism: the server half is the `x-acting-tenant` header, honoured only
/// for a real SYSTEM_ADMIN session.
class ActingTenant {
  const ActingTenant({
    required this.tenantId,
    required this.name,
    required this.slug,
    required this.mode,
    this.expiresAt,
  });

  final String tenantId;
  final String name;
  final String slug;
  final String mode; // SUPPORT (full-app) | CONSOLE (picked in the console)
  final DateTime? expiresAt;

  factory ActingTenant.fromSession(SupportSession s) => ActingTenant(
        tenantId: s.tenantId,
        name: s.tenantName ?? s.tenantId,
        slug: s.tenantSlug ?? '',
        mode: s.mode,
        expiresAt: s.expiresAt,
      );
}

/// Owns the acting-tenant session lifecycle.
///
/// `build` restores an unexpired session from the server on boot (the session
/// row IS the persistence — no local storage, works across devices, and the
/// 8h TTL is enforced server-side), but only when the signed-in user really is
/// SYSTEM_ADMIN; everyone else resolves to null without a network call.
///
/// `start`/`stop` flip the ApiClient header FIRST, then rebuild the data layer:
/// every keep-alive tenant-scoped provider watches `currentTenantIdProvider`
/// (which prefers this state), and the on-screen eager list mirrors the branch
/// switcher's.
class ActingTenantController extends AsyncNotifier<ActingTenant?> {
  @override
  Future<ActingTenant?> build() async {
    final auth = await ref.watch(authControllerProvider.future);
    if (auth.user?.role != UserRole.systemAdmin) {
      _syncHeader(null);
      return null;
    }
    // Restore an active session across reloads. Fail-safe: any error means
    // "not acting" rather than a broken console.
    try {
      final session =
          await ref.read(systemRepositoryProvider).supportStatus();
      final acting =
          session == null ? null : ActingTenant.fromSession(session);
      _syncHeader(acting?.tenantId);
      return acting;
    } catch (_) {
      _syncHeader(null);
      return null;
    }
  }

  /// Start acting on [tenant]. `mode` is 'CONSOLE' when picked from the System
  /// console (config-targeting) and 'SUPPORT' for a full "see what they see"
  /// session; server-side both retarget identically — the mode is audit
  /// metadata and banner copy.
  Future<void> start(
    SystemTenant tenant, {
    required String mode,
    String? reason,
  }) async {
    final session = await ref.read(systemRepositoryProvider).supportStart(
          tenantId: tenant.id,
          reason: reason?.trim().isNotEmpty == true
              ? reason!.trim()
              : (mode == 'CONSOLE' ? 'Console targeting' : 'Support session'),
          mode: mode,
        );
    final acting = ActingTenant.fromSession(session);
    state = AsyncData(acting);
    _syncHeader(acting.tenantId);
    _refreshDataLayer();
  }

  /// Exit the session (idempotent). Always clears the client state, even if
  /// the server call fails — being stuck acting on another tenant is worse
  /// than a stale session row (which expires server-side anyway).
  Future<void> stop() async {
    try {
      await ref.read(systemRepositoryProvider).supportStop();
    } catch (_) {
      // Ignore: the row ages out via its server-side TTL.
    }
    state = const AsyncData(null);
    _syncHeader(null);
    _refreshDataLayer();
  }

  /// Push the header straight onto the ApiClient so the very next request is
  /// already retargeted (the sync provider below also converges, but lazily).
  void _syncHeader(String? tenantId) {
    final api = ref.read(apiClientProvider);
    api.actingTenantId = tenantId;
    // Branch selection belongs to a tenant; carrying the operator's own branch
    // header into another tenant 403s in resolveBranch. Cleared here, then
    // branchHeaderSyncProvider recomputes it for the acting tenant.
    api.branchId = null;
  }

  /// Rebuild what's likely on screen. Everything keep-alive rebuilds through
  /// `currentTenantIdProvider`; this eager list mirrors BranchSwitcher's.
  void _refreshDataLayer() {
    ref.invalidate(dashboardStatsProvider);
    ref.invalidate(topProductsProvider);
    ref.invalidate(salesListProvider);
    ref.invalidate(currentSessionProvider);
    ref.invalidate(stockLevelsProvider);
    // NOT branchingConfigProvider: it watches currentTenantIdProvider (which
    // watches this controller), so invalidating it from here is a circular
    // dependency — and redundant, since it auto-rebuilds on the tenant change.
  }
}

final actingTenantControllerProvider =
    AsyncNotifierProvider<ActingTenantController, ActingTenant?>(
  ActingTenantController.new,
);

/// Keeps `ApiClient.actingTenantId` converged with the controller state (the
/// controller also sets it imperatively for zero-latency switches; this
/// provider covers restore-on-boot and any external state change). Watched by
/// the app shell alongside `branchHeaderSyncProvider`.
final actingTenantHeaderSyncProvider = Provider<String?>((ref) {
  final api = ref.watch(apiClientProvider);
  final acting = ref.watch(actingTenantControllerProvider).valueOrNull;
  api.actingTenantId = acting?.tenantId;
  return acting?.tenantId;
});
