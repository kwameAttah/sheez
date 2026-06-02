import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../models/customer.dart';

/// Port of `../client/src/api/customers.ts` + `customerTiers.ts`.
class CustomersRepository {
  CustomersRepository(this._api);
  final ApiClient _api;

  Future<Paginated<Customer>> list({String? search, int page = 1}) =>
      _api.getPaginated(
        '/customers',
        query: {if (search != null && search.isNotEmpty) 'search': search, 'page': page, 'limit': 25},
        parseItem: Customer.fromJson,
      );

  Future<Customer> create({
    required String name,
    required String phone,
    String? email,
    String? defaultAddress,
    String? notes,
  }) =>
      _api.post<Customer>('/customers',
          body: {
            'name': name,
            'phone': phone,
            if (email != null && email.isNotEmpty) 'email': email,
            if (defaultAddress != null && defaultAddress.isNotEmpty)
              'defaultAddress': defaultAddress,
            if (notes != null && notes.isNotEmpty) 'notes': notes,
          },
          parse: (d) => Customer.fromJson(d as Map<String, dynamic>));

  Future<Customer> update(String id, Map<String, dynamic> patch) =>
      _api.put<Customer>('/customers/$id',
          body: patch, parse: (d) => Customer.fromJson(d as Map<String, dynamic>));

  Future<void> delete(String id) => _api.delete('/customers/$id');

  Future<Customer> setTier(String id, String tierId) => _api.post<Customer>(
        '/customers/$id/tier',
        body: {'tierId': tierId},
        parse: (d) => Customer.fromJson(d as Map<String, dynamic>),
      );

  // ---- tiers ----
  Future<List<CustomerTier>> listTiers() => _api.get<List<CustomerTier>>(
        '/customer-tiers',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(CustomerTier.fromJson)
            .toList(),
      );
}

final customersRepositoryProvider = Provider<CustomersRepository>(
  (ref) => CustomersRepository(ref.watch(apiClientProvider)),
);

final customerSearchProvider = StateProvider.autoDispose<String>((ref) => '');

final customersListProvider = FutureProvider.autoDispose<Paginated<Customer>>(
  (ref) => ref
      .watch(customersRepositoryProvider)
      .list(search: ref.watch(customerSearchProvider)),
);

final customerTiersProvider = FutureProvider.autoDispose<List<CustomerTier>>(
  (ref) => ref.watch(customersRepositoryProvider).listTiers(),
);
