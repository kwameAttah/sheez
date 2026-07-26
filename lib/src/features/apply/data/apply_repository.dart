import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import 'lead_form_models.dart';

/// The public store-application API (`/api/apply/{token}`). No auth — the
/// unguessable token in the URL is the whole gate, and it addresses exactly one
/// application.
class ApplyRepository {
  ApplyRepository(this._api);

  final ApiClient _api;

  /// Form + saved answers + where the application stands.
  Future<ApplicationView> view(String token) => _api.get<ApplicationView>(
        '/apply/$token',
        parse: (d) => ApplicationView.fromJson(d as Map<String, dynamic>),
      );

  /// Send (or re-send) the application. Returns the new public status and the
  /// thank-you message staff configured on the form.
  Future<({LeadPublicStatus status, String successMessage})> submit(
    String token,
    Map<String, dynamic> answers,
  ) =>
      _api.post(
        '/apply/$token',
        body: {'answers': answers},
        parse: (d) {
          final m = d as Map<String, dynamic>;
          return (
            status: LeadPublicStatus.fromJson(
                m['status'] as Map<String, dynamic>? ?? {}),
            successMessage: (m['successMessage'] ?? '').toString(),
          );
        },
      );
}

final applyRepositoryProvider = Provider<ApplyRepository>(
  (ref) => ApplyRepository(ref.watch(apiClientProvider)),
);

/// One application, keyed by its link token.
final applicationProvider =
    FutureProvider.autoDispose.family<ApplicationView, String>(
  (ref, token) => ref.watch(applyRepositoryProvider).view(token),
);
