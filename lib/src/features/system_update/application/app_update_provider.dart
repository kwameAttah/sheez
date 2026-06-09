import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../auth/application/auth_controller.dart';
import '../../offline/application/sync_controller.dart';

/// What `GET /api/app/update-status` tells the app for the current tenant.
class UpdateStatus {
  const UpdateStatus({
    required this.updateAvailable,
    required this.latestVersion,
    required this.mandatory,
    required this.releaseNotes,
  });

  final bool updateAvailable;
  final String latestVersion;
  final bool mandatory;
  final String releaseNotes;

  /// Neutral "nothing to do" status (native builds, loading, errors).
  static const none = UpdateStatus(
    updateAvailable: false,
    latestVersion: '',
    mandatory: false,
    releaseNotes: '',
  );

  factory UpdateStatus.fromJson(Map<String, dynamic> json) => UpdateStatus(
        updateAvailable: json['updateAvailable'] == true,
        latestVersion: (json['latestVersion'] as String?) ?? '',
        mandatory: json['mandatory'] == true,
        releaseNotes: (json['releaseNotes'] as String?) ?? '',
      );
}

class AppUpdateRepository {
  AppUpdateRepository(this._api);
  final ApiClient _api;

  Future<UpdateStatus> fetch() => _api.get<UpdateStatus>(
        '/app/update-status',
        query: {'platform': 'web', 'version': AppConfig.appVersion},
        parse: (d) =>
            UpdateStatus.fromJson((d as Map<String, dynamic>?) ?? const {}),
      );
}

final appUpdateRepositoryProvider = Provider<AppUpdateRepository>(
  (ref) => AppUpdateRepository(ref.watch(apiClientProvider)),
);

/// The tenant's update status. Web-only; tenant-keyed (watches
/// [currentTenantIdProvider] so a logout→login tenant switch refetches instead
/// of serving the previous tenant's answer — see the tenant-isolation rule the
/// feature-flags provider follows). Polls every 15 min (a POS runs all day) and
/// re-checks the moment connectivity returns.
final appUpdateStatusProvider = FutureProvider<UpdateStatus>((ref) async {
  if (!kIsWeb) return UpdateStatus.none;
  ref.watch(currentTenantIdProvider); // refetch on tenant switch

  // Re-check on the offline → online edge (catches a release published while
  // the tablet was offline).
  ref.listen(syncControllerProvider.select((s) => s.isOnline), (prev, next) {
    if (prev == false && next == true) ref.invalidateSelf();
  });

  // Periodic re-check.
  final timer = Timer(const Duration(minutes: 15), ref.invalidateSelf);
  ref.onDispose(timer.cancel);

  return ref.watch(appUpdateRepositoryProvider).fetch();
});

/// True when an optional-or-mandatory update is offered. Loading/errors resolve
/// to false so the prompt never blocks or flickers on a transient failure.
final updateAvailableProvider = Provider<bool>((ref) {
  return ref.watch(appUpdateStatusProvider).maybeWhen(
        data: (s) => s.updateAvailable,
        orElse: () => false,
      );
});

/// True only when the offered update is mandatory (drives the blocking gate).
final updateMandatoryProvider = Provider<bool>((ref) {
  return ref.watch(appUpdateStatusProvider).maybeWhen(
        data: (s) => s.updateAvailable && s.mandatory,
        orElse: () => false,
      );
});

/// The version string the optional banner was dismissed for, if any. Session-
/// scoped (resets on reload). Keyed by version so a NEW release re-shows the
/// banner even within the same session. Mandatory updates ignore this entirely.
final dismissedUpdateVersionProvider = StateProvider<String?>((_) => null);
