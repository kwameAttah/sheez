import 'package:firebase_auth/firebase_auth.dart' as fb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/providers.dart';
import '../../../models/user.dart';

/// Result of a successful login: the app user + tenant context.
class LoginResult {
  const LoginResult({required this.user, required this.tenant, required this.firebaseUid});
  final User user;
  final TenantInfo tenant;
  final String firebaseUid;
}

/// Port of `../client/src/api/auth.ts`.
///
/// Login flow: sign in via the Firebase Auth SDK, read the tenant from the ID
/// token's custom claims, then fetch the app user from `/auth/me`.
class AuthRepository {
  AuthRepository(this._auth, this._api);

  final fb.FirebaseAuth _auth;
  final ApiClient _api;

  Future<LoginResult> login(String email, String password) async {
    final cred = await _signIn(email, password);
    final tenant = await _readTenantFromClaims(cred.user!);
    final user = await getMe();
    // Fire-and-forget: bump lastLoginAt server-side.
    _api.post<void>('/auth/touch', parse: (_) {}).catchError((_) {});
    return LoginResult(user: user, tenant: tenant, firebaseUid: cred.user!.uid);
  }

  Future<fb.UserCredential> _signIn(String email, String password) async {
    try {
      return await _auth.signInWithEmailAndPassword(
          email: email.trim(), password: password);
    } on fb.FirebaseAuthException catch (e) {
      throw ApiException(_friendlyAuthError(e));
    }
  }

  Future<TenantInfo> _readTenantFromClaims(fb.User user) async {
    // Force a fresh token so claims reflect the latest server state.
    final token = await user.getIdTokenResult(true);
    final claims = token.claims ?? const {};
    if (claims['tenantId'] == null || claims['tenantSlug'] == null) {
      throw ApiException(
          'Your account is not linked to a tenant. Contact support.');
    }
    return TenantInfo.fromClaims(Map<String, dynamic>.from(claims));
  }

  Future<User> getMe() =>
      _api.get<User>('/auth/me', parse: (d) => User.fromJson(d as Map<String, dynamic>));

  Future<void> logout() => _auth.signOut();

  Future<void> changePassword(String currentPassword, String newPassword) =>
      _api.post<void>('/auth/change-password',
          body: {'currentPassword': currentPassword, 'newPassword': newPassword},
          parse: (_) {});

  Future<void> forceChangePassword(String newPassword) =>
      _api.post<void>('/auth/force-change-password',
          body: {'newPassword': newPassword}, parse: (_) {});

  Future<void> requestPasswordReset(String email) async {
    try {
      await _auth.sendPasswordResetEmail(email: email.trim());
    } catch (_) {
      await _api.post<void>('/auth/password-reset',
          body: {'email': email.trim()}, parse: (_) {});
    }
  }

  String _friendlyAuthError(fb.FirebaseAuthException e) {
    switch (e.code) {
      case 'invalid-email':
        return 'That email address looks invalid.';
      case 'user-disabled':
        return 'This account has been disabled.';
      case 'user-not-found':
      case 'wrong-password':
      case 'invalid-credential':
        return 'Incorrect email or password.';
      case 'too-many-requests':
        return 'Too many attempts. Please wait a moment and try again.';
      case 'network-request-failed':
        return 'Network error. Check your connection and try again.';
      default:
        return e.message ?? 'Could not sign in. Please try again.';
    }
  }
}

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository(
    ref.watch(firebaseAuthProvider),
    ref.watch(apiClientProvider),
  );
});
