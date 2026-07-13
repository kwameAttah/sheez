/// Result of a "test connection" call for a provider credential (Paystack /
/// Hubtel / Resend) from the System Console. `ok` is whether the provider
/// accepted the check; `message` is the human-readable detail to show.
///
/// `severity` exists because `ok` alone is not enough for the payout transfer
/// check: an account with an EMPTY balance rejects the probe on balance rather
/// than on permission, which proves transfers are enabled (`ok: true`) while
/// also being the exact state in which no payout can ever succeed. The server
/// sends `severity: 'warning'` for that, so it renders amber instead of a green
/// tick. Endpoints that don't report one leave it null, and callers fall back
/// to `ok`.
class ProviderTestResult {
  const ProviderTestResult({
    required this.ok,
    required this.message,
    this.severity,
  });

  final bool ok;
  final String message;

  /// 'ok' | 'warning' | 'error', or null when the endpoint doesn't report one.
  final String? severity;

  factory ProviderTestResult.fromJson(Map<String, dynamic> json) =>
      ProviderTestResult(
        ok: json['ok'] == true,
        message: (json['message'] ?? '').toString(),
        severity: json['severity'] as String?,
      );
}
