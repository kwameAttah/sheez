import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../models/customer.dart';

/// Calendar period used to filter the customer list by date added (`createdAt`)
/// and to scope the stat-card counts. Mirrors `ReportPeriod` in reports.
enum CustomerPeriod { all, today, week, month }

extension CustomerPeriodX on CustomerPeriod {
  String get apiValue => switch (this) {
        CustomerPeriod.all => 'all',
        CustomerPeriod.today => 'today',
        CustomerPeriod.week => 'week',
        CustomerPeriod.month => 'month',
      };

  String get label => switch (this) {
        CustomerPeriod.all => 'All',
        CustomerPeriod.today => 'Today',
        CustomerPeriod.week => 'This week',
        CustomerPeriod.month => 'This month',
      };
}

/// Port of `../client/src/api/customers.ts` + `customerTiers.ts`.
class CustomersRepository {
  CustomersRepository(this._api);
  final ApiClient _api;

  Future<Paginated<Customer>> list({
    String? search,
    int page = 1,
    CustomerPeriod period = CustomerPeriod.all,
  }) =>
      _api.getPaginated(
        '/customers',
        query: {
          if (search != null && search.isNotEmpty) 'search': search,
          if (period != CustomerPeriod.all) 'period': period.apiValue,
          'page': page,
          'limit': 25,
        },
        parseItem: Customer.fromJson,
      );

  Future<CustomerStats> stats({CustomerPeriod period = CustomerPeriod.all}) =>
      _api.get<CustomerStats>(
        '/customers/stats',
        query: {if (period != CustomerPeriod.all) 'period': period.apiValue},
        parse: (d) => CustomerStats.fromJson(d as Map<String, dynamic>),
      );

  Future<Customer> create({
    required String name,
    required String phone,
    String? email,
    String? defaultAddress,
    String? notes,
    String? gender,
    List<String>? groupIds,
  }) =>
      _api.post<Customer>('/customers',
          body: {
            'name': name,
            'phone': phone,
            if (email != null && email.isNotEmpty) 'email': email,
            if (defaultAddress != null && defaultAddress.isNotEmpty)
              'defaultAddress': defaultAddress,
            if (notes != null && notes.isNotEmpty) 'notes': notes,
            if (gender != null) 'gender': gender,
            if (groupIds != null && groupIds.isNotEmpty) 'groupIds': groupIds,
          },
          parse: (d) => Customer.fromJson(d as Map<String, dynamic>));

  Future<Customer> update(String id, Map<String, dynamic> patch) =>
      _api.put<Customer>('/customers/$id',
          body: patch, parse: (d) => Customer.fromJson(d as Map<String, dynamic>));

  /// Soft delete — moves the customer to the trash. Reversible via [restore].
  Future<void> delete(String id) => _api.delete('/customers/$id');

  /// Soft-deletes many at once. Returns how many actually moved to the trash.
  Future<int> bulkDelete(List<String> ids) => _api.post<int>(
        '/customers/bulk-delete',
        body: {'ids': ids},
        parse: (d) =>
            ((d as Map<String, dynamic>?)?['deleted'] as num?)?.toInt() ?? 0,
      );

  Future<Paginated<DeletedCustomer>> listDeleted({
    String? search,
    int page = 1,
  }) =>
      _api.getPaginated(
        '/customers/deleted',
        query: {
          if (search != null && search.isNotEmpty) 'search': search,
          'page': page,
          'limit': 25,
        },
        parseItem: DeletedCustomer.fromJson,
      );

  /// Puts a soft-deleted customer back under its original id. Throws (409) when
  /// the phone number has since been claimed by another live customer.
  Future<Customer> restore(String id) => _api.post<Customer>(
        '/customers/deleted/$id/restore',
        parse: (d) => Customer.fromJson(d as Map<String, dynamic>),
      );

  /// Permanently drops one trashed customer (ADMIN only, unrecoverable).
  Future<void> purgeDeleted(String id) =>
      _api.delete('/customers/deleted/$id');

  /// Permanently drops the whole trash (ADMIN only, unrecoverable).
  Future<void> emptyTrash() => _api.delete('/customers/deleted');

  Future<Customer> setTier(String id, String tierId) => _api.post<Customer>(
        '/customers/$id/tier',
        body: {'tierId': tierId},
        parse: (d) => Customer.fromJson(d as Map<String, dynamic>),
      );

  /// Opt a customer in/out of SMS marketing. Returns the updated customer.
  Future<Customer> setSmsConsent(String id, bool optIn) => _api.post<Customer>(
        '/customers/$id/${optIn ? 'sms-opt-in' : 'sms-opt-out'}',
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

  // ---- groups ----
  Future<List<CustomerGroup>> listGroups() => _api.get<List<CustomerGroup>>(
        '/customer-groups',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(CustomerGroup.fromJson)
            .toList(),
      );

  Future<CustomerGroup> createGroup({
    required String name,
    String? color,
    String? description,
  }) =>
      _api.post<CustomerGroup>('/customer-groups',
          body: {
            'name': name,
            if (color != null && color.isNotEmpty) 'color': color,
            if (description != null && description.isNotEmpty)
              'description': description,
          },
          parse: (d) => CustomerGroup.fromJson(d as Map<String, dynamic>));

  Future<CustomerGroup> updateGroup(
    String id, {
    String? name,
    String? color,
    String? description,
    bool? isActive,
  }) =>
      _api.put<CustomerGroup>('/customer-groups/$id',
          body: {
            if (name != null) 'name': name,
            if (color != null) 'color': color,
            if (description != null) 'description': description,
            if (isActive != null) 'isActive': isActive,
          },
          parse: (d) => CustomerGroup.fromJson(d as Map<String, dynamic>));

  Future<void> deleteGroup(String id) => _api.delete('/customer-groups/$id');

  /// Bulk-adds existing customers to [groupId] (idempotent per customer).
  /// Returns how many customer records were written.
  Future<int> addCustomersToGroup(String groupId, List<String> customerIds) =>
      _api.post<int>('/customer-groups/$groupId/members',
          body: {'customerIds': customerIds},
          parse: (d) =>
              ((d as Map<String, dynamic>?)?['added'] as num?)?.toInt() ?? 0);
}

final customersRepositoryProvider = Provider<CustomersRepository>(
  (ref) => CustomersRepository(ref.watch(apiClientProvider)),
);

final customerSearchProvider = StateProvider.autoDispose<String>((ref) => '');

/// Selected date-added filter. Drives both the list and the stat cards.
final customerPeriodProvider =
    StateProvider.autoDispose<CustomerPeriod>((ref) => CustomerPeriod.all);

/// Current page of the customer list. Reset to 1 at the call sites whenever the
/// search term or period changes (never written from a provider build body).
final customerPageProvider = StateProvider.autoDispose<int>((ref) => 1);

final customersListProvider = FutureProvider.autoDispose<Paginated<Customer>>(
  (ref) => ref.watch(customersRepositoryProvider).list(
        search: ref.watch(customerSearchProvider),
        period: ref.watch(customerPeriodProvider),
        page: ref.watch(customerPageProvider),
      ),
);

/// Stat-card counts. Scoped to the selected period only (independent of search).
final customerStatsProvider = FutureProvider.autoDispose<CustomerStats>(
  (ref) => ref
      .watch(customersRepositoryProvider)
      .stats(period: ref.watch(customerPeriodProvider)),
);

final customerTiersProvider = FutureProvider.autoDispose<List<CustomerTier>>(
  (ref) => ref.watch(customersRepositoryProvider).listTiers(),
);

final customerGroupsProvider = FutureProvider.autoDispose<List<CustomerGroup>>(
  (ref) => ref.watch(customersRepositoryProvider).listGroups(),
);

/// Search term for the trash view (independent of the live list's search).
final deletedCustomerSearchProvider =
    StateProvider.autoDispose<String>((ref) => '');

/// Current page of the trash view.
final deletedCustomerPageProvider = StateProvider.autoDispose<int>((ref) => 1);

/// Soft-deleted customers, newest deletion first.
final deletedCustomersProvider =
    FutureProvider.autoDispose<Paginated<DeletedCustomer>>(
  (ref) => ref.watch(customersRepositoryProvider).listDeleted(
        search: ref.watch(deletedCustomerSearchProvider),
        page: ref.watch(deletedCustomerPageProvider),
      ),
);

/// Whether the customer list is in multi-select mode (checkboxes shown). Kept
/// separate from [customerSelectionProvider] so the mode can be on with nothing
/// selected yet.
final customerSelectionModeProvider =
    StateProvider.autoDispose<bool>((ref) => false);

/// Ids of customers currently multi-selected for a bulk action (e.g. add to a
/// group). Held apart from the paginated list so a selection can span pages.
final customerSelectionProvider =
    StateProvider.autoDispose<Set<String>>((ref) => const <String>{});
