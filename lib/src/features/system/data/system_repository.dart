import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';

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
