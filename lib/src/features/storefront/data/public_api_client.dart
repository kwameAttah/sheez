import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';

/// HTTP client for the **public storefront** endpoints (`/api/public/:slug/...`).
///
/// Deliberately separate from [ApiClient]: it attaches **no** Firebase bearer
/// token and **no** `x-branch-id` header. The customer placing an order is not
/// an authenticated staff user, and the tenant is resolved server-side from the
/// `:slug` in the path. Keeping a dedicated client guarantees a staff member who
/// happens to be signed in (e.g. previewing a link) never leaks their token or
/// active branch onto a public call. Mirrors the web storefront's bare axios
/// instance (`client/src/api/public.ts`) and unwraps the `{ success, data }`
/// envelope centrally so call sites get plain decoded JSON.
class PublicApiClient {
  PublicApiClient({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                baseUrl: AppConfig.apiBaseUrl,
                connectTimeout: AppConfig.requestTimeout,
                receiveTimeout: AppConfig.requestTimeout,
                contentType: 'application/json',
                // We own all non-2xx handling below.
                validateStatus: (s) => s != null && s < 500,
              ),
            );

  final Dio _dio;

  /// GET returning the unwrapped `data`, decoded by [parse].
  Future<T> get<T>(
    String path, {
    Map<String, dynamic>? query,
    required T Function(dynamic data) parse,
  }) async {
    return parse(_data(await _send('GET', path, query: query)));
  }

  /// POST returning the unwrapped `data`, decoded by [parse].
  Future<T> post<T>(
    String path, {
    Object? body,
    required T Function(dynamic data) parse,
  }) async {
    return parse(_data(await _send('POST', path, body: body)));
  }

  /// Fire-and-forget POST that never throws — used for the analytics `/track`
  /// beacon, which must never interrupt the customer's flow.
  Future<void> postSilent(String path, {Object? body}) async {
    try {
      await _send('POST', path, body: body);
    } catch (_) {
      // Intentionally ignored.
    }
  }

  Future<Response<dynamic>> _send(
    String method,
    String path, {
    Object? body,
    Map<String, dynamic>? query,
  }) async {
    try {
      final res = await _dio.request<dynamic>(
        path,
        data: body,
        queryParameters: query,
        options: Options(method: method),
      );
      if ((res.statusCode ?? 0) >= 400) throw _fromBody(res);
      return res;
    } on DioException catch (e) {
      if (e.response != null) throw _fromBody(e.response!);
      final isNetwork = switch (e.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout ||
        DioExceptionType.connectionError =>
          true,
        _ => false,
      };
      throw ApiException(
        isNetwork
            ? 'Could not reach the store. Check your connection and try again.'
            : (e.message ?? 'Something went wrong. Please try again.'),
        isNetworkError: isNetwork,
      );
    }
  }

  dynamic _data(Response<dynamic> res) {
    final body = res.data;
    if (body is Map<String, dynamic> && body.containsKey('data')) {
      return body['data'];
    }
    return body;
  }

  ApiException _fromBody(Response<dynamic> res) {
    final body = res.data;
    var message = 'Request failed (${res.statusCode}).';
    if (body is Map<String, dynamic> && body['message'] is String) {
      message = body['message'] as String;
    }
    return ApiException(message, statusCode: res.statusCode);
  }
}

final publicApiClientProvider =
    Provider<PublicApiClient>((ref) => PublicApiClient());
