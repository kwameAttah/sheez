import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../models/store_settings.dart';

/// Port of `../client/src/api/settings.ts` (store + POS settings).
class SettingsRepository {
  SettingsRepository(this._api);
  final ApiClient _api;

  Future<StoreSettings> get() => _api.get<StoreSettings>(
        '/settings',
        parse: (d) => StoreSettings.fromJson(d as Map<String, dynamic>),
      );

  Future<StoreSettings> update(Map<String, dynamic> patch) =>
      _api.put<StoreSettings>(
        '/settings',
        body: patch,
        parse: (d) => StoreSettings.fromJson(d as Map<String, dynamic>),
      );
}

final settingsRepositoryProvider = Provider<SettingsRepository>(
  (ref) => SettingsRepository(ref.watch(apiClientProvider)),
);

/// Shared store settings — used by the settings screen and (later) the POS for
/// currency symbol, tax config, and feature toggles.
final storeSettingsProvider = FutureProvider<StoreSettings>(
  (ref) => ref.watch(settingsRepositoryProvider).get(),
);
