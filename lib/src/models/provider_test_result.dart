/// Result of a "test connection" call for a provider credential (Paystack /
/// Hubtel / Resend) from the System Console. `ok` is whether the provider
/// accepted the check; `message` is the human-readable detail to show.
class ProviderTestResult {
  const ProviderTestResult({required this.ok, required this.message});

  final bool ok;
  final String message;

  factory ProviderTestResult.fromJson(Map<String, dynamic> json) =>
      ProviderTestResult(
        ok: json['ok'] == true,
        message: (json['message'] ?? '').toString(),
      );
}
