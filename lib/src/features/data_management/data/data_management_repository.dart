import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';
import '../../../models/data_management.dart';

/// Per-category live document counts.
typedef DataCounts = Map<DataCategory, int>;

/// Port of the admin `data-management` API (counts + soft archive/restore).
class DataManagementRepository {
  DataManagementRepository(this._api);
  final ApiClient _api;

  Future<DataCounts> counts() => _api.get<DataCounts>(
        '/data-management/counts',
        parse: (d) {
          final map = d as Map? ?? const {};
          final out = <DataCategory, int>{};
          map.forEach((k, v) {
            final c = DataCategory.fromWire(k.toString());
            if (c != null) out[c] = asInt(v);
          });
          return out;
        },
      );

  /// Soft delete: move the selected categories into a recoverable archive.
  Future<List<Map<String, dynamic>>> archive(List<DataCategory> categories) =>
      _api.post<List<Map<String, dynamic>>>(
        '/data-management/archive',
        body: {'categories': [for (final c in categories) c.wire]},
        parse: (d) {
          final results = (d as Map?)?['results'] as List? ?? const [];
          return results.whereType<Map<String, dynamic>>().toList();
        },
      );

  Future<List<ArchiveBatch>> archives() => _api.get<List<ArchiveBatch>>(
        '/data-management/archives',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(ArchiveBatch.fromJson)
            .toList(),
      );

  Future<void> restore(String batchId) => _api.post<void>(
        '/data-management/archives/$batchId/restore',
        parse: (_) {},
      );

  Future<void> deleteArchive(String batchId) =>
      _api.delete('/data-management/archives/$batchId');
}

final dataManagementRepositoryProvider = Provider<DataManagementRepository>(
  (ref) => DataManagementRepository(ref.watch(apiClientProvider)),
);

final dataCountsProvider = FutureProvider.autoDispose<DataCounts>(
  (ref) => ref.watch(dataManagementRepositoryProvider).counts(),
);

final archiveBatchesProvider =
    FutureProvider.autoDispose<List<ArchiveBatch>>(
  (ref) => ref.watch(dataManagementRepositoryProvider).archives(),
);
