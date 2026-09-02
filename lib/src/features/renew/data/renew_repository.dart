import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';

/// What the public renewal page is allowed to know: a store name, what it owes,
/// and where its dates stand. Deliberately thin — the link is unauthenticated,
/// so it must never be able to answer anything else about the shop.
class RenewStatus {
  const RenewStatus({
    required this.storeName,
    required this.mode,
    required this.currency,
    required this.amountCents,
    required this.termMonths,
    required this.expiresAt,
    required this.graceEndsAt,
    required this.daysLeft,
    required this.inGrace,
    required this.blocked,
    required this.current,
    required this.ownerEmail,
  });

  final String storeName;

  /// TRIAL or SUBSCRIPTION — decides whether we say "trial" or "subscription".
  final String mode;
  final String currency;

  /// Null when no renewal price is configured; the page then can't take money
  /// and says so rather than opening a checkout that would 400.
  final int? amountCents;
  final int termMonths;
  final DateTime? expiresAt;
  final DateTime? graceEndsAt;

  /// Whole days until expiry; negative once lapsed.
  final int? daysLeft;
  final bool inGrace;
  final bool blocked;

  /// Paid up — the page flips to "you're all set" (this is what the payer sees
  /// on the way back from Paystack).
  final bool current;
  final String? ownerEmail;

  bool get isTrial => mode == 'TRIAL';
  bool get canPay => amountCents != null && amountCents! > 0;

  static DateTime? _date(dynamic v) =>
      v == null ? null : DateTime.tryParse(v.toString())?.toLocal();

  factory RenewStatus.fromJson(Map<String, dynamic> j) => RenewStatus(
        storeName: (j['storeName'] ?? 'Your store').toString(),
        mode: (j['mode'] ?? 'SUBSCRIPTION').toString(),
        currency: (j['currency'] ?? 'GHS').toString(),
        amountCents: (j['amountCents'] as num?)?.toInt(),
        termMonths: (j['termMonths'] as num?)?.toInt() ?? 1,
        expiresAt: _date(j['expiresAt']),
        graceEndsAt: _date(j['graceEndsAt']),
        daysLeft: (j['daysLeft'] as num?)?.toInt(),
        inGrace: j['inGrace'] == true,
        blocked: j['blocked'] == true,
        current: j['current'] == true,
        ownerEmail: j['ownerEmail']?.toString(),
      );
}

class RenewInit {
  const RenewInit({required this.authorizationUrl, required this.reference, required this.testMode});
  final String authorizationUrl;
  final String reference;
  final bool testMode;

  factory RenewInit.fromJson(Map<String, dynamic> j) => RenewInit(
        authorizationUrl: (j['authorizationUrl'] ?? '').toString(),
        reference: (j['reference'] ?? '').toString(),
        testMode: j['testMode'] == true,
      );
}

/// The public renewal API (`/api/renew/{token}`). No auth — the unguessable
/// token in the URL is the whole gate and it addresses exactly one store.
class RenewRepository {
  RenewRepository(this._api);
  final ApiClient _api;

  Future<RenewStatus> status(String token) => _api.get(
        '/renew/$token',
        parse: (d) => RenewStatus.fromJson(d as Map<String, dynamic>),
      );

  Future<RenewInit> checkout(String token, {String? email}) => _api.post(
        '/renew/$token/checkout',
        body: {if (email != null && email.isNotEmpty) 'email': email},
        parse: (d) => RenewInit.fromJson(d as Map<String, dynamic>),
      );

  /// Confirm and apply. Idempotent, and safe to race the Paystack webhook —
  /// both land in the same `applyRenewal`, which no-ops on an applied payment.
  Future<RenewStatus> verify(String token, String reference) => _api.get(
        '/renew/$token/verify/$reference',
        parse: (d) => RenewStatus.fromJson(
          (d as Map<String, dynamic>)['status'] as Map<String, dynamic>,
        ),
      );
}

final renewRepositoryProvider =
    Provider<RenewRepository>((ref) => RenewRepository(ref.watch(apiClientProvider)));

/// One store's renewal state, keyed by its link token.
final renewStatusProvider =
    FutureProvider.autoDispose.family<RenewStatus, String>(
  (ref, token) => ref.watch(renewRepositoryProvider).status(token),
);
