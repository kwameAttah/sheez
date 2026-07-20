/// The tenant's storefront Terms of Service + Refund Policy (admin editor model).
/// Mirrors the server `StorefrontTerms` DTO (`/api/storefront-terms`).
class StorefrontTerms {
  const StorefrontTerms({
    required this.enabled,
    required this.termsText,
    required this.version,
  });

  /// When on, every storefront requires the customer to accept before paying.
  final bool enabled;

  /// The full Terms of Service + Refund Policy text. Pre-seeded by the server
  /// with a sensible default, so this is never empty in the editor.
  final String termsText;

  /// Monotonic; bumped whenever the text changes. Stamped onto accepting orders.
  final int version;

  factory StorefrontTerms.fromJson(Map<String, dynamic> json) => StorefrontTerms(
        enabled: json['enabled'] == true,
        termsText: (json['termsText'] as String?) ?? '',
        version: (json['version'] as num?)?.toInt() ?? 0,
      );

  StorefrontTerms copyWith({bool? enabled, String? termsText, int? version}) =>
      StorefrontTerms(
        enabled: enabled ?? this.enabled,
        termsText: termsText ?? this.termsText,
        version: version ?? this.version,
      );
}
