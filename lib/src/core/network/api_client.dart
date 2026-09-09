import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../config/app_config.dart';
import 'api_exception.dart';
import 'api_response.dart';

/// Thin wrapper around Dio that reproduces the web client's axios setup
/// (`../client/src/api/client.ts`):
///
///  - A request interceptor that attaches a **fresh Firebase ID token** as a
///    `Bearer` header on every call (the SDK refreshes the underlying token).
///  - A response/error interceptor that normalizes errors and runs the global
///    401 (sign-out) / 402 (credits) hooks.
///  - Helpers that unwrap the `{ success, data }` envelope centrally so call
///    sites work with plain decoded JSON.
/// Marks (in Dio's `extra`) whether a request actually carried an Authorization
/// header, so a 401 can be told apart from "we fired before auth finished loading".
const _sentTokenKey = '__sentToken';

class ApiClient {
  ApiClient({
    FirebaseAuth? auth,
    Dio? dio,
    this.onUnauthorized,
    this.onPaymentRequired,
    this.onPasswordExpired,
    this.onSubscriptionExpired,
  })  : _auth = auth ?? FirebaseAuth.instance,
        _dio = dio ??
            Dio(
              BaseOptions(
                baseUrl: AppConfig.apiBaseUrl,
                connectTimeout: AppConfig.requestTimeout,
                receiveTimeout: AppConfig.requestTimeout,
                contentType: 'application/json',
                // We validate status ourselves so the error interceptor owns
                // all non-2xx handling.
                validateStatus: (s) => s != null && s < 500,
              ),
            ) {
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final user = await _resolvedUser();
          // Record whether this request actually carried credentials. A 401 on a
          // request that sent NO token says nothing about whether the session is
          // valid — see _maybeHandleStatus, where signing out on one of those was
          // destroying the very session Firebase was busy restoring.
          options.extra[_sentTokenKey] = false;
          if (user != null) {
            try {
              final token = await user.getIdToken();
              if (token != null && token.isNotEmpty) {
                options.headers['Authorization'] = 'Bearer $token';
                options.extra[_sentTokenKey] = true;
              }
            } catch (_) {
              // Token retrieval failed (network/revoked). Let the request go; with
              // no token attached the 401 below is treated as "too early", not as a
              // dead session.
            }
          }
          // Active branch (multi-branch). Mirrors the web client: sent ONLY when
          // multi-branch is enabled (branchHeaderSyncProvider keeps this in sync);
          // single-location tenants send nothing and get the default branch.
          final bid = branchId;
          if (bid != null && bid.isNotEmpty) {
            options.headers['x-branch-id'] = bid;
          }
          // Acting tenant (platform staff only). The server honours this header
          // solely for a real SYSTEM_ADMIN session (resolveActingTenant), so
          // attaching it for anyone else is inert. Kept in sync by
          // actingTenantHeaderSyncProvider / ActingTenantController.
          //
          // A per-request `x-acting-tenant` (passed explicitly, e.g. the SMS
          // wallet master-detail browsing one store while "managing" another)
          // WINS — only fall back to the global one when none was set.
          if (!options.headers.containsKey('x-acting-tenant')) {
            final acting = actingTenantId;
            if (acting != null && acting.isNotEmpty) {
              options.headers['x-acting-tenant'] = acting;
            }
          }
          handler.next(options);
        },
      ),
    );
  }

  final Dio _dio;
  final FirebaseAuth _auth;

  /// Active branch id attached as `x-branch-id` on every request. Kept in sync
  /// by `branchHeaderSyncProvider` (null when multi-branch is off or unresolved,
  /// so the request omits the header and the server uses the default branch).
  String? branchId;

  /// Acting tenant id attached as `x-acting-tenant` (platform staff acting on
  /// another tenant — support session / console picker). Null for everyone
  /// else; the server ignores the header unless the REAL session role is
  /// SYSTEM_ADMIN, so this is a selector, not a credential.
  String? actingTenantId;

  /// Invoked on a 401 (after `/auth/*` endpoints, which handle their own).
  final Future<void> Function()? onUnauthorized;

  /// Invoked on a 402 (empty credit wallet).
  final void Function()? onPaymentRequired;

  /// Invoked on a 403 `PASSWORD_EXPIRED` (outside `/auth/*`) — the tenant's
  /// password policy elapsed mid-session. Refreshes the session so the router
  /// redirects to the change-password screen (rather than logging out).
  final void Function()? onPasswordExpired;

  /// Invoked on a 403 `SUBSCRIPTION_EXPIRED` (outside `/subscription*`) — the
  /// store's trial/subscription ran past its grace period and the server is
  /// blocking. Routes the user to the Subscription page, which stays exempt
  /// server-side so they can pay their way back in.
  final void Function()? onSubscriptionExpired;

  // ---- raw verbs ----

  Future<Response<dynamic>> _request(
    String method,
    String path, {
    Object? data,
    Map<String, dynamic>? query,
    Map<String, dynamic>? headers,
  }) async {
    try {
      var res = await _dio.request<dynamic>(
        path,
        data: data,
        queryParameters: query,
        options: Options(method: method, headers: headers),
      );

      // A 401 is usually NOT a dead session — it's a stale Firebase ID token.
      // They expire hourly, and `getIdToken()` hands back its cached copy, which
      // can be a moment past expiry by the time the server checks it. We used to
      // treat that as fatal and call signOut(), which dumped the user on the home
      // page mid-task and left pollers hammering the API with no token at all.
      //
      // Force-refresh and replay the request ONCE. The onRequest interceptor picks
      // up the freshly-cached token automatically. Only if the retry ALSO 401s do
      // we conclude the session is genuinely gone and let _maybeHandleStatus sign
      // the user out.
      if ((res.statusCode ?? 0) == 401 &&
          !path.contains('/auth/') &&
          _auth.currentUser != null) {
        final refreshed = await _forceRefreshToken();
        if (refreshed) {
          res = await _dio.request<dynamic>(
            path,
            data: data,
            queryParameters: query,
            options: Options(method: method, headers: headers),
          );
        }
      }

      _maybeHandleStatus(res, path);
      return res;
    } on DioException catch (e) {
      throw _toApiException(e);
    }
  }

  /// Whether Firebase has reported its initial auth state at least once.
  bool _authResolved = false;

  /// The signed-in user, WAITING for the persisted session to be restored if that
  /// hasn't happened yet.
  ///
  /// Firebase restores a session from storage asynchronously, so `currentUser` is
  /// null for a few hundred ms after boot. Every provider that fired in that window
  /// sent an untokenized request and got a 401 — the app then looked signed out even
  /// though it wasn't. Awaiting the first `authStateChanges()` emission makes those
  /// boot requests carry the token instead of failing.
  ///
  /// For a genuinely signed-out visitor (the public storefront) the stream emits
  /// `null` immediately, so this costs nothing. The timeout only guards the
  /// pathological case where Firebase never reports at all.
  Future<User?> _resolvedUser() async {
    final current = _auth.currentUser;
    if (current != null) {
      _authResolved = true;
      return current;
    }
    if (_authResolved) return null; // genuinely signed out — don't wait again
    try {
      final first = await _auth
          .authStateChanges()
          .first
          .timeout(const Duration(seconds: 5), onTimeout: () => null);
      return first ?? _auth.currentUser;
    } catch (_) {
      return _auth.currentUser;
    } finally {
      _authResolved = true;
    }
  }

  /// Force Firebase to mint a new ID token. Returns false when there's nothing to
  /// refresh (signed out) or the refresh itself fails — in which case the caller
  /// leaves the original 401 to be handled as a real sign-out.
  Future<bool> _forceRefreshToken() async {
    try {
      final token = await _auth.currentUser?.getIdToken(true);
      return token != null && token.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Did the request that produced [res] actually carry an Authorization header?
  ///
  /// Firebase restores a persisted session ASYNCHRONOUSLY, so `currentUser` is null
  /// for a few hundred ms at boot. Providers that fire in that window send requests
  /// with no token and get a 401 — and we used to answer that by calling signOut(),
  /// which destroyed the very session Firebase was in the middle of restoring. Every
  /// page load logged the user out.
  ///
  /// A 401 on a request that sent NO credentials means "we asked too early", not
  /// "the session is dead". Only a rejected *token* is evidence of a dead session.
  static bool _sentToken(Response<dynamic> res) =>
      res.requestOptions.extra[_sentTokenKey] == true;

  void _maybeHandleStatus(Response<dynamic> res, String path) {
    final status = res.statusCode ?? 0;
    if (status == 402 && !path.contains('/credits/')) {
      onPaymentRequired?.call();
    }
    if (status == 401 && !path.contains('/auth/') && _sentToken(res)) {
      onUnauthorized?.call();
    }
    if (status == 403 && !path.contains('/auth/')) {
      final body = res.data;
      if (body is Map<String, dynamic> && body['code'] == 'PASSWORD_EXPIRED') {
        onPasswordExpired?.call();
      }
      if (body is Map<String, dynamic> &&
          body['code'] == 'SUBSCRIPTION_EXPIRED' &&
          !path.contains('/subscription')) {
        onSubscriptionExpired?.call();
      }
    }
    if (status >= 400) {
      throw _fromErrorBody(res);
    }
  }

  // ---- envelope-unwrapping helpers ----

  /// GET returning the unwrapped `data` field, decoded by [parse].
  Future<T> get<T>(
    String path, {
    Map<String, dynamic>? query,
    Map<String, dynamic>? headers,
    required T Function(dynamic data) parse,
  }) async {
    final res = await _request('GET', path, query: query, headers: headers);
    return parse(_data(res));
  }

  Future<T> post<T>(
    String path, {
    Object? body,
    Map<String, dynamic>? headers,
    required T Function(dynamic data) parse,
  }) async {
    final res = await _request('POST', path, data: body, headers: headers);
    return parse(_data(res));
  }

  Future<T> patch<T>(
    String path, {
    Object? body,
    Map<String, dynamic>? headers,
    required T Function(dynamic data) parse,
  }) async {
    final res = await _request('PATCH', path, data: body, headers: headers);
    return parse(_data(res));
  }

  Future<T> put<T>(
    String path, {
    Object? body,
    Map<String, dynamic>? headers,
    required T Function(dynamic data) parse,
  }) async {
    final res = await _request('PUT', path, data: body, headers: headers);
    return parse(_data(res));
  }

  Future<void> delete(String path, {Object? body}) async {
    await _request('DELETE', path, data: body);
  }

  /// DELETE returning the server's `message` — for endpoints whose outcome
  /// text matters to the UI (e.g. finance categories reply "Category deleted"
  /// vs "Category deactivated" when transactions still reference one).
  Future<String?> deleteWithMessage(String path) async {
    final res = await _request('DELETE', path);
    final body = res.data;
    return body is Map<String, dynamic> ? body['message']?.toString() : null;
  }

  /// Pull `message` out of a JSON error envelope that arrived as raw bytes.
  /// Returns null when the body is not JSON (an HTML error page, a truncated
  /// binary) so the caller can fall back to a generic message.
  String? _messageFromBytes(List<int>? body) {
    if (body == null || body.isEmpty) return null;
    try {
      final decoded = jsonDecode(utf8.decode(body));
      if (decoded is Map && decoded['message'] != null) {
        final message = decoded['message'].toString().trim();
        if (message.isNotEmpty) return message;
      }
    } catch (_) {
      // Not a JSON envelope — the generic message is the best we have.
    }
    return null;
  }

  /// GET raw bytes (e.g. a file download). Bypasses the `{ success, data }`
  /// envelope; used for binary responses like the import template.
  Future<Uint8List> getBytes(String path, {Map<String, dynamic>? query}) async {
    try {
      var res = await _dio.request<List<int>>(
        path,
        queryParameters: query,
        options: Options(method: 'GET', responseType: ResponseType.bytes),
      );

      // Same stale-token retry as _request(): refresh once before treating a 401
      // as a dead session, so a download can't log the user out either.
      if ((res.statusCode ?? 0) == 401 &&
          !path.contains('/auth/') &&
          _auth.currentUser != null &&
          await _forceRefreshToken()) {
        res = await _dio.request<List<int>>(
          path,
          queryParameters: query,
          options: Options(method: 'GET', responseType: ResponseType.bytes),
        );
      }

      final status = res.statusCode ?? 0;
      if (status == 401 && !path.contains('/auth/') && _sentToken(res)) {
        onUnauthorized?.call();
      }
      if (status >= 400) {
        // A refused download still answers with the ordinary
        // `{ success:false, message }` envelope — it just arrived as bytes
        // because we asked for bytes. Decode it so the server's reason reaches
        // the user instead of a bare status code they cannot act on.
        throw ApiException(
          _messageFromBytes(res.data) ?? 'Download failed ($status).',
          statusCode: status,
        );
      }
      return Uint8List.fromList(res.data ?? const <int>[]);
    } on DioException catch (e) {
      throw _toApiException(e);
    }
  }

  /// GET a paginated list (`{ data: [...], pagination: {...} }`).
  Future<Paginated<T>> getPaginated<T>(
    String path, {
    Map<String, dynamic>? query,
    Map<String, dynamic>? headers,
    required T Function(Map<String, dynamic> json) parseItem,
  }) async {
    final res = await _request('GET', path, query: query, headers: headers);
    final body = res.data as Map<String, dynamic>;
    final list = (body['data'] as List? ?? const [])
        .map((e) => parseItem(e as Map<String, dynamic>))
        .toList();
    final pag = body['pagination'] as Map<String, dynamic>?;
    return Paginated(
      items: list,
      pagination: pag != null
          ? Pagination.fromJson(pag)
          : Pagination(page: 1, limit: list.length, total: list.length, totalPages: 1),
    );
  }

  dynamic _data(Response<dynamic> res) {
    final body = res.data;
    if (body is Map<String, dynamic> && body.containsKey('data')) {
      return body['data'];
    }
    return body;
  }

  // ---- error mapping ----

  ApiException _fromErrorBody(Response<dynamic> res) {
    final body = res.data;
    String message = 'Request failed (${res.statusCode}).';
    String? code;
    Map<String, String>? fieldErrors;
    if (body is Map<String, dynamic>) {
      if (body['message'] is String) message = body['message'] as String;
      if (body['code'] is String) code = body['code'] as String;
      final errs = body['errors'];
      if (errs is List && errs.isNotEmpty) {
        fieldErrors = {
          for (final e in errs)
            if (e is Map && e['field'] != null)
              e['field'].toString(): (e['message'] ?? '').toString(),
        };
      }
    }
    return ApiException(message,
        statusCode: res.statusCode, code: code, fieldErrors: fieldErrors);
  }

  ApiException _toApiException(DioException e) {
    if (e.response != null) return _fromErrorBody(e.response!);
    final isNetwork = switch (e.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout ||
      DioExceptionType.connectionError =>
        true,
      _ => false,
    };
    final msg = switch (e.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout =>
        'The request timed out. Check your connection and try again.',
      DioExceptionType.connectionError =>
        'Could not reach the server. Check your connection.',
      _ => e.message ?? 'Something went wrong. Please try again.',
    };
    return ApiException(msg, isNetworkError: isNetwork);
  }
}
