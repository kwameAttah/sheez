import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../models/sale.dart';

class SalesFilters {
  const SalesFilters({this.startDate, this.endDate, this.isVoided, this.page = 1, this.limit = 25});
  final DateTime? startDate;
  final DateTime? endDate;
  final bool? isVoided;
  final int page;
  final int limit;

  Map<String, dynamic> toQuery() => {
        if (startDate != null) 'startDate': startDate!.toIso8601String(),
        if (endDate != null) 'endDate': endDate!.toIso8601String(),
        if (isVoided != null) 'isVoided': isVoided.toString(),
        'page': page,
        'limit': limit,
      };
}

/// Port of `../client/src/api/sales.ts`.
class SalesRepository {
  SalesRepository(this._api);
  final ApiClient _api;

  Future<Paginated<Sale>> list(SalesFilters filters) => _api.getPaginated(
        '/sales',
        query: filters.toQuery(),
        parseItem: Sale.fromJson,
      );

  Future<Sale> getById(String id) => _api.get<Sale>(
        '/sales/$id',
        parse: (d) => Sale.fromJson(d as Map<String, dynamic>),
      );

  Future<Sale> voidSale(String id, String reason) => _api.post<Sale>(
        '/sales/$id/void',
        body: {'reason': reason},
        parse: (d) => Sale.fromJson(d as Map<String, dynamic>),
      );
}

final salesRepositoryProvider = Provider<SalesRepository>(
  (ref) => SalesRepository(ref.watch(apiClientProvider)),
);

final salesListProvider = FutureProvider.autoDispose<Paginated<Sale>>(
  (ref) => ref.watch(salesRepositoryProvider).list(const SalesFilters()),
);
