import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart' as fb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../../../models/user.dart';
import '../../system/application/acting_tenant_controller.dart';
import '../data/auth_repository.dart';

/// App-level session state, the analogue of the web app's `authStore` (Zustand).
///
/// Firebase's `authStateChanges` is the source of truth for *whether* a user is
/// signed in; when it emits a user we hydrate the app `User` + `TenantInfo`
/// from the backend.
class AuthState {
  const AuthState({this.user, this.tenant, this.firebaseUid});

  final User? user;
  final TenantInfo? tenant;
  final String? firebaseUid;

  bool get isAuthenticated => user != null && tenant != null;
  bool get mustChangePassword => user?.mustChangePassword ?? false;

  /// The tenant's password-expiry policy has elapsed for this user. Same forced
  /// gate as [mustChangePassword], but the reset requires the current password.
  bool get passwordExpired => user?.passwordExpired ?? false;

  /// Any reason the user must be held on the change-password screen.
  bool get forcedPasswordChange => mustChangePassword || passwordExpired;

  AuthState copyWith({User? user, TenantInfo? tenant, String? firebaseUid}) =>
      AuthState(
        user: user ?? this.user,
        tenant: tenant ?? this.tenant,
        firebaseUid: firebaseUid ?? this.firebaseUid,
      );

  static const empty = AuthState();
}

class AuthController extends AsyncNotifier<AuthState> {
  AuthRepository get _repo => ref.read(authRepositoryProvider);

  /// How long to wait for Firebase's FIRST auth emission before concluding that
  /// no session can be restored on this device.
  ///
  /// `ApiClient._resolvedUser()` already guards "the pathological case where
  /// Firebase never reports at all" with this same shape. The wait that gates
  /// the ENTIRE UI did not, and that was much worse: the router holds every
  /// route on `/splash` while auth is `isLoading && !hasValue`
  /// (`app_router.dart`), and `SplashPage` awaits this very future — so a
  /// stream that never emits pins the app on the brand splash permanently, with
  /// no error, no retry, and nothing the person holding the device can do.
  /// Reported 2026-09-09: fine on the operator's laptop, hung forever on a
  /// tablet, in a normal tab as well as the installed PWA.
  ///
  /// On web that first emission needs Firebase Auth's own persistence
  /// (IndexedDB) and its gstatic-hosted helper frame; a locked-down or
  /// storage-restricted browser satisfies neither and the stream simply stays
  /// silent. It is a LOCAL read, so this budget is generous — it is not waiting
  /// on a slow connection.
  static const firstAuthEmissionTimeout = Duration(seconds: 8);

  @override
  Future<AuthState> build() async {
    // Re-run whenever Firebase auth state flips (sign-in / sign-out / token).
    // Await the first emission rather than peeking valueOrNull: mid-restore the
    // stream hasn't emitted yet and valueOrNull is null, which would look
    // "logged out" and flash /login on refresh before the session resolves.
    //
    // Timing out RESOLVES to signed-out instead of leaving the state
    // value-less, and that distinction IS the fix: a value-less state is what
    // sends the router back to `/splash`, so bounding the wait anywhere else
    // (in `SplashPage`, say) would only produce a loop. Resolved means the
    // guard routes to `/login` — recoverable, and self-correcting, because a
    // late emission re-runs this build and hydrates the session properly.
    final fbUser = await ref
        .watch(authStateChangesProvider.future)
        .timeout(firstAuthEmissionTimeout, onTimeout: () => null);
    if (fbUser == null) return AuthState.empty;
    return _hydrate(fbUser);
  }

  Future<AuthState> _hydrate(fb.User fbUser) async {
    final token = await fbUser.getIdTokenResult();
    final claims = token.claims ?? const {};
    if (claims['tenantId'] == null) {
      // Signed into Firebase but no tenant claim — treat as unauthenticated.
      return AuthState.empty;
    }
    final user = await _repo.getMe();
    return AuthState(
      user: user,
      tenant: TenantInfo.fromClaims(Map<String, dynamic>.from(claims)),
      firebaseUid: fbUser.uid,
    );
  }

  /// Sign in. The authStateChanges stream will trigger [build] to hydrate, but
  /// we also set state eagerly for a snappy transition.
  Future<void> login(String email, String password) async {
    // Keep the previous value during the eager loading so the router guard
    // doesn't mistake this in-flight login for the initial (value-less) auth
    // resolution and bounce to the splash.
    state = const AsyncLoading<AuthState>().copyWithPrevious(state);
    try {
      final result = await _repo.login(email, password);
      state = AsyncData(
        AuthState(
          user: result.user,
          tenant: result.tenant,
          firebaseUid: result.firebaseUid,
        ),
      );
    } catch (_) {
      // A failed sign-in (bad credentials, rate-limit, missing tenant doc)
      // resets us to a resolved logged-out state — a value-less AsyncError
      // would trip the router's "is-loading" guard and flash the splash — then
      // rethrows so the login page can surface the friendly message.
      state = AsyncData(state.valueOrNull ?? AuthState.empty);
      rethrow;
    }
  }

  Future<void> logout() async {
    await _repo.logout();
    state = const AsyncData(AuthState.empty);
  }

  Future<void> completeForcedPasswordChange(String newPassword) async {
    await _repo.forceChangePassword(newPassword);
    final current = state.valueOrNull;
    final user = current?.user?.copyWith(mustChangePassword: false);
    if (current != null && user != null) {
      state = AsyncData(current.copyWith(user: user));
    }
  }

  /// Reset an EXPIRED password: verify the current password + set a new one,
  /// then clear the expired flag locally so the router releases the user.
  Future<void> completeExpiredPasswordChange(
      String currentPassword, String newPassword) async {
    await _repo.changePassword(currentPassword, newPassword);
    final current = state.valueOrNull;
    final user = current?.user
        ?.copyWith(passwordExpired: false, mustChangePassword: false);
    if (current != null && user != null) {
      state = AsyncData(current.copyWith(user: user));
    }
  }

  /// Re-fetch `/auth/me` (e.g. after a profile/role change).
  Future<void> refreshUser() async {
    final current = state.valueOrNull;
    if (current == null || !current.isAuthenticated) return;
    final user = await _repo.getMe();
    state = AsyncData(current.copyWith(user: user));
  }
}

final authControllerProvider = AsyncNotifierProvider<AuthController, AuthState>(
  AuthController.new,
);

/// The tenant the app is currently OPERATING ON (null when logged out). Any
/// tenant-scoped provider that is NOT `autoDispose` must `ref.watch` this so it
/// rebuilds (and refetches) on a tenant switch instead of serving the previous
/// tenant's cached data. `autoDispose` page providers self-clear when their
/// page unmounts, so they don't need this.
///
/// Normally this is the signed-in tenant from the auth claims. When a
/// SYSTEM_ADMIN operator is ACTING on another tenant (support session /
/// console picker), it is the acting tenant instead — which is exactly what
/// makes a support session retarget the whole data layer in one seam.
final currentTenantIdProvider = Provider<String?>((ref) {
  final acting = ref.watch(actingTenantControllerProvider).valueOrNull;
  if (acting != null) return acting.tenantId;
  return ref.watch(authControllerProvider).valueOrNull?.tenant?.id;
});

/// The public storefront slug of the tenant the app is currently OPERATING ON.
///
/// The sibling of [currentTenantIdProvider], for the same reason: `auth.tenant`
/// is the OPERATOR's own tenant (from the Firebase claims), so building an
/// `/order/:slug` link from `auth.tenant.slug` shows the operator's store even
/// during a SYSTEM_ADMIN support session on another tenant. Anything that
/// renders the public ordering URL/QR must read the slug from here so a support
/// session shows the ACTING store's storefront, not the operator's.
final currentTenantSlugProvider = Provider<String>((ref) {
  final acting = ref.watch(actingTenantControllerProvider).valueOrNull;
  if (acting != null && acting.slug.isNotEmpty) return acting.slug;
  return ref.watch(authControllerProvider).valueOrNull?.tenant?.slug ?? '';
});
