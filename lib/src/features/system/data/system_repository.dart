import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';
import '../../../models/provider_test_result.dart';

/// One platform feature as seen by the System console: the catalog entry plus
/// this tenant's resolved state. `id` is the catalog doc id (what the toggle
/// endpoint takes); `key` is the wire flag name the app's providers consume.
class ManagedFeatureFlag {
  const ManagedFeatureFlag({
    required this.id,
    required this.key,
    required this.name,
    required this.group,
    required this.isDefault,
    required this.enabled,
    required this.hasOverride,
    this.description,
  });

  final String id;
  final String key;
  final String name;
  final String group;
  final bool isDefault;
  final bool enabled;
  final bool hasOverride;
  final String? description;

  factory ManagedFeatureFlag.fromJson(Map<String, dynamic> json) =>
      ManagedFeatureFlag(
        id: (json['id'] ?? '').toString(),
        key: (json['key'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        group: (json['group'] ?? 'OTHER').toString(),
        isDefault: json['isDefault'] == true,
        enabled: json['enabled'] == true,
        hasOverride: json['hasOverride'] == true,
        description: asStringOrNull(json['description']),
      );
}

/// The tenant's stored email-provider credentials (storage-only for now — no
/// feature sends email yet). `apiKey` comes back masked; null means unset.
class EmailConfig {
  const EmailConfig({
    required this.hasCredentials,
    this.provider,
    this.apiKey,
    this.fromEmail,
    this.fromName,
  });

  final bool hasCredentials;
  final String? provider;
  final String? apiKey;
  final String? fromEmail;
  final String? fromName;

  factory EmailConfig.fromJson(Map<String, dynamic> json) => EmailConfig(
        hasCredentials: json['hasCredentials'] == true,
        provider: asStringOrNull(json['provider']),
        apiKey: asStringOrNull(json['apiKey']),
        fromEmail: asStringOrNull(json['fromEmail']),
        fromName: asStringOrNull(json['fromName']),
      );
}

/// Per-tenant messaging wallet costs (System console → Message costs). SMS has a
/// central default that an override replaces; `effective` is what a send charges.
class MessageCosts {
  const MessageCosts({
    required this.smsCentral,
    required this.smsOverride,
    required this.smsEffective,
    required this.emailCost,
  });

  final double smsCentral;
  final double? smsOverride;
  final double smsEffective;
  final double emailCost;

  factory MessageCosts.fromJson(Map<String, dynamic> json) {
    final sms = (json['sms'] as Map<String, dynamic>?) ?? const {};
    final email = (json['email'] as Map<String, dynamic>?) ?? const {};
    return MessageCosts(
      smsCentral: asDouble(sms['centralResellPrice']),
      smsOverride: asDoubleOrNull(sms['resellPriceOverride']),
      smsEffective: asDouble(sms['effectiveResellPrice']),
      emailCost: asDouble(email['cost']),
    );
  }
}

/// System console API — SYSTEM_ADMIN-only endpoints (the server enforces the
/// role; the console page additionally refuses to render for anyone else).
class SystemRepository {
  SystemRepository(this._api);
  final ApiClient _api;

  Future<List<ManagedFeatureFlag>> listFeatureFlags() =>
      _api.get<List<ManagedFeatureFlag>>(
        '/feature-flags/manage',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(ManagedFeatureFlag.fromJson)
            .toList(),
      );

  Future<void> toggleFeatureFlag({
    required String featureId,
    required bool enabled,
  }) =>
      _api.patch<void>(
        '/feature-flags/manage/$featureId',
        body: {'enabled': enabled},
        parse: (_) {},
      );

  Future<EmailConfig> emailConfig() => _api.get<EmailConfig>(
        '/system/email-config',
        parse: (d) => EmailConfig.fromJson(d as Map<String, dynamic>),
      );

  /// Sends only the provided fields (blank-keeps-existing convention: the
  /// server treats an absent field as "keep", an empty string as "clear").
  Future<void> updateEmailConfig({
    String? provider,
    String? apiKey,
    String? fromEmail,
    String? fromName,
  }) =>
      _api.put<void>(
        '/system/email-config',
        body: {
          if (provider != null) 'provider': provider,
          if (apiKey != null) 'apiKey': apiKey,
          if (fromEmail != null) 'fromEmail': fromEmail,
          if (fromName != null) 'fromName': fromName,
        },
        parse: (_) {},
      );

  /// Sends a REAL test email to [to] through the stored provider credentials
  /// (Resend today). Returns the provider's accept/reject result.
  Future<ProviderTestResult> testEmailConfig(String to) =>
      _api.post<ProviderTestResult>(
        '/system/email-config/test',
        body: {'to': to},
        parse: (d) => ProviderTestResult.fromJson(d as Map<String, dynamic>),
      );

  Future<MessageCosts> messageCosts() => _api.get<MessageCosts>(
        '/system/message-costs',
        parse: (d) => MessageCosts.fromJson(d as Map<String, dynamic>),
      );

  /// [smsResellPriceOverride] null clears the SMS override back to the central
  /// price; a number sets it. Both costs are always sent.
  Future<MessageCosts> updateMessageCosts({
    required double? smsResellPriceOverride,
    required double emailCost,
  }) =>
      _api.put<MessageCosts>(
        '/system/message-costs',
        body: {
          'smsResellPriceOverride': smsResellPriceOverride,
          'emailCost': emailCost,
        },
        parse: (d) => MessageCosts.fromJson(d as Map<String, dynamic>),
      );
}

final systemRepositoryProvider = Provider<SystemRepository>(
    (ref) => SystemRepository(ref.watch(apiClientProvider)));

final managedFeatureFlagsProvider =
    FutureProvider.autoDispose<List<ManagedFeatureFlag>>(
  (ref) => ref.watch(systemRepositoryProvider).listFeatureFlags(),
);

final emailConfigProvider = FutureProvider.autoDispose<EmailConfig>(
  (ref) => ref.watch(systemRepositoryProvider).emailConfig(),
);

final messageCostsProvider = FutureProvider.autoDispose<MessageCosts>(
  (ref) => ref.watch(systemRepositoryProvider).messageCosts(),
);
