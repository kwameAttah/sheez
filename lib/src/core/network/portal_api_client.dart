import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config/app_config.dart';
import '../providers.dart';
import 'api_exception.dart';

/// HTTP client for the hirobase-admin portal's tenant API (`/api/v1/tenant`).
///
/// Authenticates with the tenant's GoFoodBase Firebase ID token (same session
/// as [ApiClient]) — the portal verifies it and derives the tenantId from the
/// token's claims. Unlike the GoFoodBase backend, the portal returns plain JSON
/// and `{ error }` on failure (no `{ success, data }` envelope).
class PortalApiClient {
  PortalApiClient({FirebaseAuth? auth, Dio? dio})
      : _auth = auth ?? FirebaseAuth.instance,
        _dio = dio ??
            Dio(
              BaseOptions(
                baseUrl: AppConfig.portalApiBaseUrl,
                connectTimeout: AppConfig.requestTimeout,
                receiveTimeout: AppConfig.requestTimeout,
                contentType: 'application/json',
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
              // Token retrieval failed — let the request go; portal returns 401.
            }
          }
          handler.next(options);
        },
      ),
    );
  }

  final Dio _dio;
  final FirebaseAuth _auth;

  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, dynamic>? query,
  }) =>
      _send('GET', path, query: query);

  Future<Map<String, dynamic>> post(String path, {Object? body}) =>
      _send('POST', path, data: body);

  Future<Map<String, dynamic>> _send(
    String method,
    String path, {
    Object? data,
    Map<String, dynamic>? query,
  }) async {
    try {
      final res = await _dio.request<dynamic>(
        path,
        data: data,
        queryParameters: query,
        options: Options(method: method),
      );
      final status = res.statusCode ?? 0;
      final body = res.data;
      if (status >= 400) throw _error(body, status);
      return body is Map<String, dynamic> ? body : <String, dynamic>{};
    } on DioException catch (e) {
      if (e.response != null) {
        throw _error(e.response!.data, e.response!.statusCode);
      }
      throw ApiException(
        e.message ?? 'Could not reach the server.',
        isNetworkError: true,
      );
    }
  }

  ApiException _error(dynamic body, int? status) {
    final msg = body is Map && (body['error'] ?? body['message']) != null
        ? (body['error'] ?? body['message']).toString()
        : 'Request failed (${status ?? '—'}).';
    return ApiException(msg, statusCode: status);
  }
}

final portalApiClientProvider = Provider<PortalApiClient>(
  (ref) => PortalApiClient(auth: ref.watch(firebaseAuthProvider)),
);
