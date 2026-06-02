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

/// Port of `../client/src/api/public-links.ts`.
class PublicLinksRepository {
  PublicLinksRepository(this._api);
  final ApiClient _api;

  Future<PublicLinkDashboard> dashboard() => _api.get<PublicLinkDashboard>(
        '/public-links/dashboard',
        parse: (d) => PublicLinkDashboard.fromJson(d as Map<String, dynamic>),
      );
}

final publicLinksRepositoryProvider = Provider<PublicLinksRepository>(
  (ref) => PublicLinksRepository(ref.watch(apiClientProvider)),
);

final publicLinkDashboardProvider =
    FutureProvider.autoDispose<PublicLinkDashboard>(
  (ref) => ref.watch(publicLinksRepositoryProvider).dashboard(),
);
