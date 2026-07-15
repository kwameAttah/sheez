import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';

/// Lifecycle of a tenant's custom domain, mirroring the server
/// `CustomDomainStatus` (`domain.service.ts`).
enum CustomDomainStatus { none, pending, active, disabled, unknown }

/// The tenant's stored custom domain (from `GET /api/custom-domain`, which reads
/// `tenants/{id}.customDomain`). Distinct from `StoreSettings.customDomainHost`,
/// which only carries the ACTIVE host for link branding — this carries the full
/// record incl. pending status, so the settings status card can be truthful.
class CustomDomain {
  const CustomDomain({
    required this.host,
    required this.status,
    this.kind,
    this.provider,
    this.note,
    this.requestedAt,
    this.verifiedAt,
  });

  final String host;
  final CustomDomainStatus status;
  final String? kind;
  final String? provider;
  final String? note;
  final DateTime? requestedAt;
  final DateTime? verifiedAt;

  bool get isActive => status == CustomDomainStatus.active;
  bool get isPending => status == CustomDomainStatus.pending;

  static CustomDomainStatus _status(String? s) {
    switch (s) {
      case 'pending':
        return CustomDomainStatus.pending;
      case 'active':
        return CustomDomainStatus.active;
      case 'disabled':
        return CustomDomainStatus.disabled;
      case 'none':
        return CustomDomainStatus.none;
      default:
        return CustomDomainStatus.unknown;
    }
  }

  static DateTime? _date(dynamic v) =>
      v == null ? null : DateTime.tryParse(v.toString());

  factory CustomDomain.fromJson(Map<String, dynamic> json) => CustomDomain(
        host: (json['host'] ?? '').toString(),
        status: _status(json['status'] as String?),
        kind: json['kind'] as String?,
        provider: json['provider'] as String?,
        note: json['note'] as String?,
        requestedAt: _date(json['requestedAt']),
        verifiedAt: _date(json['verifiedAt']),
      );
}

/// Tenant-facing custom-domain API. Reads are open to admins (`settings.view`);
/// attach/verify/remove are SYSTEM_ADMIN-only server-side, so those methods 403
/// for a non-platform-staff caller (the UI only offers them to SYSTEM_ADMIN).
class CustomDomainRepository {
  CustomDomainRepository(this._api);
  final ApiClient _api;

  /// Current domain, or null when the tenant has none configured.
  Future<CustomDomain?> get() => _api.get<CustomDomain?>(
        '/custom-domain',
        parse: (d) =>
            d == null ? null : CustomDomain.fromJson(d as Map<String, dynamic>),
      );

  Future<void> attach(String host, {String? note}) => _api.post<void>(
        '/custom-domain',
        body: {
          'host': host,
          if (note != null && note.isNotEmpty) 'note': note,
        },
        parse: (_) {},
      );

  Future<void> verify() => _api.post<void>(
        '/custom-domain/verify',
        body: const {},
        parse: (_) {},
      );

  Future<void> remove() => _api.post<void>(
        '/custom-domain/remove',
        body: const {},
        parse: (_) {},
      );
}

final customDomainRepositoryProvider = Provider<CustomDomainRepository>(
  (ref) => CustomDomainRepository(ref.watch(apiClientProvider)),
);

/// The tenant's current custom domain (null when none). Page-scoped: it's only
/// read on the settings card + System console tab, and should refetch on open.
final customDomainProvider = FutureProvider.autoDispose<CustomDomain?>(
  (ref) => ref.watch(customDomainRepositoryProvider).get(),
);
