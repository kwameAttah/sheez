/// A normalized API error surfaced to the UI layer.
///
/// Mirrors the web client's handling of the `{ success, message, errors }`
/// error envelope.
class ApiException implements Exception {
  ApiException(this.message, {this.statusCode, this.fieldErrors});

  final String message;
  final int? statusCode;

  /// Optional per-field validation errors (`errors: [{ field, message }]`).
  final Map<String, String>? fieldErrors;

  /// 402 Payment Required — the backend signals an empty credit wallet.
  bool get isPaymentRequired => statusCode == 402;

  /// 401 Unauthorized — token missing/expired/revoked.
  bool get isUnauthorized => statusCode == 401;

  @override
  String toString() => message;
}
