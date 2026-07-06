/// A normalized API error surfaced to the UI layer.
///
/// Mirrors the web client's handling of the `{ success, message, errors }`
/// error envelope.
class ApiException implements Exception {
  ApiException(
    this.message, {
    this.statusCode,
    this.code,
    this.fieldErrors,
    this.isNetworkError = false,
  });

  final String message;
  final int? statusCode;

  /// Optional machine-readable error code from the envelope (e.g.
  /// 'PASSWORD_EXPIRED'), used to branch on the reason rather than the message.
  final String? code;

  /// Optional per-field validation errors (`errors: [{ field, message }]`).
  final Map<String, String>? fieldErrors;

  /// True when the request never reached the server (connection/timeout) — the
  /// signal the offline layer uses to fall back to the local cache / outbox.
  final bool isNetworkError;

  /// 402 Payment Required — the backend signals an empty credit wallet.
  bool get isPaymentRequired => statusCode == 402;

  /// 401 Unauthorized — token missing/expired/revoked.
  bool get isUnauthorized => statusCode == 401;

  @override
  String toString() => message;
}
