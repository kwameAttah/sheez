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
class ApiClient {
  ApiClient({
    FirebaseAuth? auth,
    Dio? dio,
    this.onUnauthorized,
    this.onPaymentRequired,
    this.onPasswordExpired,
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
          final user = _auth.currentUser;
          if (user != null) {
            try {
              final token = await user.getIdToken();
              if (token != null) {
                options.headers['Authorization'] = 'Bearer $token';
              }
            } catch (_) {
              // Token retrieval failed (network/revoked). Let the request go;
              // the 401 handler will redirect to login.
            }
          }
          // Active branch (multi-branch). Mirrors the web client: sent ONLY when
          // multi-branch is enabled (branchHeaderSyncProvider keeps this in sync);
          // single-location tenants send nothing and get the default branch.
          final bid = branchId;
          if (bid != null && bid.isNotEmpty) {
            options.headers['x-branch-id'] = bid;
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

  /// Invoked on a 401 (after `/auth/*` endpoints, which handle their own).
  final Future<void> Function()? onUnauthorized;

  /// Invoked on a 402 (empty credit wallet).
  final void Function()? onPaymentRequired;

  /// Invoked on a 403 `PASSWORD_EXPIRED` (outside `/auth/*`) — the tenant's
  /// password policy elapsed mid-session. Refreshes the session so the router
  /// redirects to the change-password screen (rather than logging out).
  final void Function()? onPasswordExpired;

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

  void _maybeHandleStatus(Response<dynamic> res, String path) {
    final status = res.statusCode ?? 0;
    if (status == 402 && !path.contains('/credits/')) {
      onPaymentRequired?.call();
    }
    if (status == 401 && !path.contains('/auth/')) {
      onUnauthorized?.call();
    }
    if (status == 403 && !path.contains('/auth/')) {
      final body = res.data;
      if (body is Map<String, dynamic> && body['code'] == 'PASSWORD_EXPIRED') {
        onPasswordExpired?.call();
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
    required T Function(dynamic data) parse,
  }) async {
    final res = await _request('GET', path, query: query);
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
    required T Function(dynamic data) parse,
  }) async {
    final res = await _request('PATCH', path, data: body);
    return parse(_data(res));
  }

  Future<T> put<T>(
    String path, {
    Object? body,
    required T Function(dynamic data) parse,
  }) async {
    final res = await _request('PUT', path, data: body);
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
      if (status == 401 && !path.contains('/auth/')) onUnauthorized?.call();
      if (status >= 400) {
        throw ApiException('Download failed ($status).', statusCode: status);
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
    required T Function(Map<String, dynamic> json) parseItem,
  }) async {
    final res = await _request('GET', path, query: query);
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
