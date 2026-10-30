import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';

class FunnelStage {
  const FunnelStage({required this.stage, required this.count});
  final String stage;
  final int count;
  factory FunnelStage.fromJson(Map<String, dynamic> j) =>
      FunnelStage(stage: (j['stage'] ?? '').toString(), count: asInt(j['count']));
}

class LabeledCount {
  const LabeledCount({required this.label, required this.count});
  final String label;
  final int count;
}

class PublicLinkDashboard {
  const PublicLinkDashboard({
    required this.totalVisits,
    required this.uniqueVisitors,
    required this.totalOrders,
    required this.conversionRate,
    required this.funnel,
    required this.devices,
    required this.referrers,
  });

  final int totalVisits;
  final int uniqueVisitors;
  final int totalOrders;
  final double conversionRate;
  final List<FunnelStage> funnel;
  final List<LabeledCount> devices;
  final List<LabeledCount> referrers;

  factory PublicLinkDashboard.fromJson(Map<String, dynamic> json) =>
      PublicLinkDashboard(
        totalVisits: asInt(json['totalVisits']),
        uniqueVisitors: asInt(json['uniqueVisitors']),
        totalOrders: asInt(json['totalOrders']),
        conversionRate: asDouble(json['conversionRate']),
        funnel: asMapList(json['funnel']).map(FunnelStage.fromJson).toList(),
        devices: asMapList(json['deviceBreakdown'])
            .map((m) => LabeledCount(
                label: (m['device'] ?? '').toString(), count: asInt(m['count'])))
            .toList(),
        referrers: asMapList(json['topReferrers'])
            .map((m) => LabeledCount(
                label: (m['referrer'] ?? '').toString(),
                count: asInt(m['count'])))
            .toList(),
      );
}

/// One storefront landing action: whether the store currently shows it (`show`)
/// and whether the tenant is entitled to it at the platform level (`entitled`).
/// Ordering is always entitled; feedback/gift/buckets depend on platform features.
class StorefrontOption {
  const StorefrontOption({required this.show, required this.entitled});
  final bool show;
  final bool entitled;
  factory StorefrontOption.fromJson(Map<String, dynamic>? j) => StorefrontOption(
        show: asBool(j?['show'], true),
        entitled: asBool(j?['entitled']),
      );
}

/// Read model for the admin storefront-options control, from
/// `GET /api/public-links/storefront-options`.
class StorefrontOptions {
  const StorefrontOptions({
    required this.ordering,
    required this.feedback,
    required this.gift,
    required this.buckets,
    this.welcome = const StorefrontOption(show: true, entitled: true),
  });
  final StorefrontOption ordering;
  final StorefrontOption feedback;
  final StorefrontOption gift;
  final StorefrontOption buckets;

  /// The welcome screen itself. No platform gate; missing → shown.
  final StorefrontOption welcome;
  factory StorefrontOptions.fromJson(Map<String, dynamic> json) =>
      StorefrontOptions(
        ordering:
            StorefrontOption.fromJson(json['ordering'] as Map<String, dynamic>?),
        feedback:
            StorefrontOption.fromJson(json['feedback'] as Map<String, dynamic>?),
        gift: StorefrontOption.fromJson(json['gift'] as Map<String, dynamic>?),
        buckets:
            StorefrontOption.fromJson(json['buckets'] as Map<String, dynamic>?),
        welcome: StorefrontOption(
          show: asBool((json['welcome'] as Map<String, dynamic>?)?['show'], true),
          entitled: true,
        ),
      );
}

/// Port of `../client/src/api/public-links.ts`.
class PublicLinksRepository {
  PublicLinksRepository(this._api);
  final ApiClient _api;

  Future<PublicLinkDashboard> dashboard() => _api.get<PublicLinkDashboard>(
        '/public-links/dashboard',
        parse: (d) => PublicLinkDashboard.fromJson(d as Map<String, dynamic>),
      );

  Future<StorefrontOptions> storefrontOptions() =>
      _api.get<StorefrontOptions>(
        '/public-links/storefront-options',
        parse: (d) => StorefrontOptions.fromJson(d as Map<String, dynamic>),
      );
}

final publicLinksRepositoryProvider = Provider<PublicLinksRepository>(
  (ref) => PublicLinksRepository(ref.watch(apiClientProvider)),
);

final publicLinkDashboardProvider =
    FutureProvider.autoDispose<PublicLinkDashboard>(
  (ref) => ref.watch(publicLinksRepositoryProvider).dashboard(),
);

final storefrontOptionsProvider =
    FutureProvider.autoDispose<StorefrontOptions>(
  (ref) => ref.watch(publicLinksRepositoryProvider).storefrontOptions(),
);
