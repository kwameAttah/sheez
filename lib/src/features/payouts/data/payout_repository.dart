import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../models/provider_test_result.dart';
import '../../../core/providers.dart';

/// Admin API for Automatic Payouts: collect a tenant's online orders into the
/// central gateway, then transfer the balance to the owner's mobile-money
/// account on a schedule. Backed by the server's `/payout/*` routes.

class PayoutMomo {
  const PayoutMomo({
    required this.network,
    required this.phone,
    required this.accountName,
    required this.recipientCode,
  });

  final String network;
  final String phone;
  final String accountName;
  final String recipientCode;

  factory PayoutMomo.fromJson(Map<String, dynamic> j) => PayoutMomo(
        network: j['network'] as String? ?? '',
        phone: j['phone'] as String? ?? '',
        accountName: j['accountName'] as String? ?? '',
        recipientCode: j['recipientCode'] as String? ?? '',
      );
}

class PayoutSchedule {
  const PayoutSchedule({
    required this.cadence,
    required this.everyHours,
    required this.hourOfDay,
  });

  /// 'DAILY' | 'EVERY_N_HOURS'
  final String cadence;
  final int everyHours;
  final int hourOfDay;

  factory PayoutSchedule.fromJson(Map<String, dynamic> j) => PayoutSchedule(
        cadence: j['cadence'] as String? ?? 'DAILY',
        everyHours: (j['everyHours'] as num?)?.toInt() ?? 6,
        hourOfDay: (j['hourOfDay'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'cadence': cadence,
        'everyHours': everyHours,
        'hourOfDay': hourOfDay,
      };

  PayoutSchedule copyWith({String? cadence, int? everyHours, int? hourOfDay}) =>
      PayoutSchedule(
        cadence: cadence ?? this.cadence,
        everyHours: everyHours ?? this.everyHours,
        hourOfDay: hourOfDay ?? this.hourOfDay,
      );
}

class PayoutConfig {
  const PayoutConfig({
    required this.enabled,
    required this.momo,
    required this.schedule,
    required this.platformFeePercent,
    required this.minPayoutCents,
    required this.lastSweepAt,
    required this.nextSweepAt,
  });

  final bool enabled;
  final PayoutMomo? momo;
  final PayoutSchedule schedule;
  final num platformFeePercent;
  final int minPayoutCents;
  final DateTime? lastSweepAt;
  final DateTime? nextSweepAt;

  factory PayoutConfig.fromJson(Map<String, dynamic> j) => PayoutConfig(
        enabled: j['enabled'] == true,
        momo: j['momo'] is Map<String, dynamic>
            ? PayoutMomo.fromJson(j['momo'] as Map<String, dynamic>)
            : null,
        schedule: PayoutSchedule.fromJson(
            (j['schedule'] as Map<String, dynamic>?) ?? const {}),
        platformFeePercent: (j['platformFeePercent'] as num?) ?? 0,
        minPayoutCents: (j['minPayoutCents'] as num?)?.toInt() ?? 0,
        lastSweepAt: DateTime.tryParse(j['lastSweepAt']?.toString() ?? ''),
        nextSweepAt: DateTime.tryParse(j['nextSweepAt']?.toString() ?? ''),
      );
}

class PayoutBalance {
  const PayoutBalance({required this.pendingCents, required this.lifetimePaidCents});

  final int pendingCents;
  final int lifetimePaidCents;

  factory PayoutBalance.fromJson(Map<String, dynamic> j) => PayoutBalance(
        pendingCents: (j['pendingCents'] as num?)?.toInt() ?? 0,
        lifetimePaidCents: (j['lifetimePaidCents'] as num?)?.toInt() ?? 0,
      );
}

/// Can the platform's central Paystack account actually fund this shop's next
/// payout? Transfers spend the central Paystack BALANCE (`source: 'balance'`)
/// and Paystack debits its GH₵1 momo fee on top, so `available` must cover
/// `pending + fee` or the transfer is rejected outright.
///
/// Platform staff only — the server sends `null` to shop owners, because this is
/// the platform's own money across every tenant.
class PayoutGatewayStatus {
  const PayoutGatewayStatus({
    required this.availableCents,
    required this.currency,
    required this.requiredCents,
    required this.funded,
    required this.blocked,
    required this.readable,
  });

  final int availableCents;
  final String currency;
  final int requiredCents;
  final bool funded;

  /// Money is owed, a sweep is due, and the gateway cannot cover it.
  final bool blocked;

  /// False when Paystack could not be reached — show nothing rather than a lie.
  final bool readable;

  factory PayoutGatewayStatus.fromJson(Map<String, dynamic> j) => PayoutGatewayStatus(
        availableCents: (j['availableCents'] as num?)?.toInt() ?? 0,
        currency: (j['currency'] ?? 'GHS').toString(),
        requiredCents: (j['requiredCents'] as num?)?.toInt() ?? 0,
        funded: j['funded'] == true,
        blocked: j['blocked'] == true,
        readable: j['readable'] == true,
      );
}

class PayoutStatus {
  const PayoutStatus({
    required this.config,
    required this.balance,
    required this.collectsCentrally,
    this.gateway,
  });

  final PayoutConfig config;
  final PayoutBalance balance;
  final bool collectsCentrally;

  /// Null for shop owners (the server withholds it) and on older responses.
  final PayoutGatewayStatus? gateway;

  factory PayoutStatus.fromJson(Map<String, dynamic> j) => PayoutStatus(
        config: PayoutConfig.fromJson(j['config'] as Map<String, dynamic>),
        balance: PayoutBalance.fromJson(j['balance'] as Map<String, dynamic>),
        collectsCentrally: j['collectsCentrally'] == true,
        gateway: j['gateway'] is Map<String, dynamic>
            ? PayoutGatewayStatus.fromJson(j['gateway'] as Map<String, dynamic>)
            : null,
      );
}

class PayoutEntry {
  const PayoutEntry({
    required this.id,
    required this.amountCents,
    required this.netCents,
    required this.status,
    required this.reference,
    required this.network,
    required this.phone,
    required this.failureReason,
    required this.createdAt,
    required this.settledAt,
    this.orderCount,
  });

  final String id;
  final int amountCents;
  final int netCents;

  /// 'PENDING' | 'SUCCESS' | 'FAILED' | 'REVERSED'
  final String status;
  final String reference;
  final String network;
  final String phone;
  final String? failureReason;
  final DateTime? createdAt;
  final DateTime? settledAt;

  /// How many orders composed this payout, when known (from the stored breakdown
  /// summary). Null for payouts that predate itemisation.
  final int? orderCount;

  factory PayoutEntry.fromJson(Map<String, dynamic> j) => PayoutEntry(
        id: j['id'] as String? ?? '',
        amountCents: (j['amountCents'] as num?)?.toInt() ?? 0,
        netCents: (j['netCents'] as num?)?.toInt() ?? 0,
        status: j['status'] as String? ?? 'PENDING',
        reference: j['reference'] as String? ?? '',
        network: j['network'] as String? ?? '',
        phone: j['phone'] as String? ?? '',
        failureReason: j['failureReason'] as String?,
        createdAt: DateTime.tryParse(j['createdAt']?.toString() ?? ''),
        settledAt: DateTime.tryParse(j['settledAt']?.toString() ?? ''),
        orderCount: j['breakdown'] is Map<String, dynamic>
            ? ((j['breakdown'] as Map<String, dynamic>)['orderCount'] as num?)?.toInt()
            : null,
      );
}

/// One order's contribution to a payout, for the transparency breakdown.
class PayoutBreakdownOrder {
  const PayoutBreakdownOrder({
    required this.orderNumber,
    required this.goodsCents,
    required this.reference,
    required this.paidAt,
  });

  final String? orderNumber;
  final int? goodsCents;
  final String reference;
  final DateTime? paidAt;

  factory PayoutBreakdownOrder.fromJson(Map<String, dynamic> j) => PayoutBreakdownOrder(
        orderNumber: j['orderNumber'] as String?,
        goodsCents: (j['goodsCents'] as num?)?.toInt(),
        reference: j['reference'] as String? ?? '',
        paidAt: DateTime.tryParse(j['paidAt']?.toString() ?? ''),
      );
}

/// The full "what was this payout, exactly?" answer: the orders that composed it
/// and the deduction that produced the net amount the shop received.
class PayoutBreakdown {
  const PayoutBreakdown({
    required this.payout,
    required this.grossCents,
    required this.platformFeeCents,
    required this.processingFeeCents,
    required this.chargedCents,
    required this.netCents,
    required this.itemized,
    required this.orders,
  });

  final PayoutEntry payout;

  /// Orders subtotal (before the platform's cut) — the order cost the shop is owed.
  final int grossCents;

  /// The platform's cut deducted from the shop (0 when the shop keeps the full order cost).
  final int platformFeeCents;

  /// The customer-side online processing fee, charged ON TOP and kept by GoFoodBase
  /// (NOT part of the payout).
  final int processingFeeCents;

  /// What the customer actually paid: goods + processing fee.
  final int chargedCents;

  /// What the shop actually received (== the payout amount).
  final int netCents;

  /// Whether an itemised order list is available (false for a released/failed
  /// payout or one that predates itemisation).
  final bool itemized;
  final List<PayoutBreakdownOrder> orders;

  factory PayoutBreakdown.fromJson(Map<String, dynamic> j) => PayoutBreakdown(
        payout: PayoutEntry.fromJson(j['payout'] as Map<String, dynamic>? ?? const {}),
        grossCents: (j['grossCents'] as num?)?.toInt() ?? 0,
        platformFeeCents: (j['platformFeeCents'] as num?)?.toInt() ?? 0,
        processingFeeCents: (j['processingFeeCents'] as num?)?.toInt() ?? 0,
        chargedCents: (j['chargedCents'] as num?)?.toInt() ?? 0,
        netCents: (j['netCents'] as num?)?.toInt() ?? 0,
        itemized: j['itemized'] == true,
        orders: (j['orders'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(PayoutBreakdownOrder.fromJson)
            .toList(),
      );
}

/// The orders that make up the CURRENT pending balance — what's in the wallet
/// right now, before any of it has been paid out. Same receipt shape as a settled
/// payout's breakdown, but there is no payout yet.
class PayoutPending {
  const PayoutPending({
    required this.grossCents,
    required this.platformFeeCents,
    required this.processingFeeCents,
    required this.chargedCents,
    required this.netCents,
    required this.orders,
  });

  final int grossCents;
  final int platformFeeCents;
  final int processingFeeCents;
  final int chargedCents;
  final int netCents;
  final List<PayoutBreakdownOrder> orders;

  factory PayoutPending.fromJson(Map<String, dynamic> j) => PayoutPending(
        grossCents: (j['grossCents'] as num?)?.toInt() ?? 0,
        platformFeeCents: (j['platformFeeCents'] as num?)?.toInt() ?? 0,
        processingFeeCents: (j['processingFeeCents'] as num?)?.toInt() ?? 0,
        chargedCents: (j['chargedCents'] as num?)?.toInt() ?? 0,
        netCents: (j['netCents'] as num?)?.toInt() ?? 0,
        orders: (j['orders'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(PayoutBreakdownOrder.fromJson)
            .toList(),
      );
}

class PayoutRepository {
  PayoutRepository(this._api);
  final ApiClient _api;

  Future<PayoutStatus> getStatus() => _api.get(
        '/payout/status',
        parse: (d) => PayoutStatus.fromJson(d as Map<String, dynamic>),
      );

  /// "Retry payout now" — run this tenant's sweep immediately, ignoring the
  /// schedule. A failed transfer already returns the money to the pending balance
  /// and retries on the next sweep, but lastSweepAt is advanced before Paystack is
  /// called, so that retry waits a full cadence. This skips the wait.
  Future<ProviderTestResult> runNow() => _api.post<ProviderTestResult>(
        '/payout/run-now',
        body: const {},
        parse: (d) => ProviderTestResult.fromJson(d as Map<String, dynamic>),
      );

  Future<PayoutConfig> updateConfig(Map<String, dynamic> patch) => _api.put(
        '/payout/config',
        body: patch,
        parse: (d) => PayoutConfig.fromJson(d as Map<String, dynamic>),
      );

  Future<PayoutConfig> registerMomo({
    required String network,
    required String phone,
    required String accountName,
  }) =>
      _api.post(
        '/payout/momo',
        body: {'network': network, 'phone': phone, 'accountName': accountName},
        parse: (d) => PayoutConfig.fromJson(d as Map<String, dynamic>),
      );

  Future<List<PayoutEntry>> listPayouts() => _api.get(
        '/payout/payouts',
        parse: (d) => ((d as Map<String, dynamic>)['items'] as List? ?? const [])
            .map((e) => PayoutEntry.fromJson(e as Map<String, dynamic>))
            .toList(),
      );

  /// The transparency detail for one payout: its orders and deductions.
  Future<PayoutBreakdown> getPayoutBreakdown(String id) => _api.get(
        '/payout/payouts/$id/breakdown',
        parse: (d) => PayoutBreakdown.fromJson(d as Map<String, dynamic>),
      );

  /// The orders currently making up the pending balance (not yet paid out).
  Future<PayoutPending> getPending() => _api.get(
        '/payout/pending',
        parse: (d) => PayoutPending.fromJson(d as Map<String, dynamic>),
      );
}

final payoutRepositoryProvider = Provider<PayoutRepository>(
  (ref) => PayoutRepository(ref.watch(apiClientProvider)),
);

final payoutStatusProvider = FutureProvider.autoDispose<PayoutStatus>(
  (ref) => ref.watch(payoutRepositoryProvider).getStatus(),
);

final payoutHistoryProvider = FutureProvider.autoDispose<List<PayoutEntry>>(
  (ref) => ref.watch(payoutRepositoryProvider).listPayouts(),
);

/// The order + deduction breakdown for one payout, keyed by id (details view).
final payoutBreakdownProvider =
    FutureProvider.autoDispose.family<PayoutBreakdown, String>(
  (ref, id) => ref.watch(payoutRepositoryProvider).getPayoutBreakdown(id),
);

/// The orders currently making up the pending balance (the wallet "view orders").
final payoutPendingProvider = FutureProvider.autoDispose<PayoutPending>(
  (ref) => ref.watch(payoutRepositoryProvider).getPending(),
);
