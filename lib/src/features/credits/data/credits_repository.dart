import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../models/credit.dart';

/// Port of `../client/src/api/credits.ts` (read views).
class CreditsRepository {
  CreditsRepository(this._api);
  final ApiClient _api;

  Future<CreditWallet> wallet() => _api.get<CreditWallet>(
        '/credits/wallet',
        parse: (d) => CreditWallet.fromJson(d as Map<String, dynamic>),
      );

  Future<Paginated<CreditTransaction>> transactions({int page = 1}) =>
      _api.getPaginated('/credits/transactions',
          query: {'page': page, 'limit': 30},
          parseItem: CreditTransaction.fromJson);

  Future<List<CreditPackage>> packages() => _api.get<List<CreditPackage>>(
        '/credits/packages',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(CreditPackage.fromJson)
            .toList(),
      );
}

final creditsRepositoryProvider = Provider<CreditsRepository>(
  (ref) => CreditsRepository(ref.watch(apiClientProvider)),
);

final creditWalletProvider = FutureProvider.autoDispose<CreditWallet>(
  (ref) => ref.watch(creditsRepositoryProvider).wallet(),
);
final creditTransactionsProvider =
    FutureProvider.autoDispose<Paginated<CreditTransaction>>(
  (ref) => ref.watch(creditsRepositoryProvider).transactions(),
);
final creditPackagesProvider =
    FutureProvider.autoDispose<List<CreditPackage>>(
  (ref) => ref.watch(creditsRepositoryProvider).packages(),
);
