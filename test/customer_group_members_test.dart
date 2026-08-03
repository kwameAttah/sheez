import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/network/api_response.dart';
import 'package:foodbase_mobile/src/features/customers/data/customers_repository.dart';
import 'package:foodbase_mobile/src/features/customers/presentation/customer_group_detail_page.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/models/customer.dart';

/// A customer group's member list offers two very different exits, and the
/// whole screen is only safe while they stay told apart:
///
///   * **Remove from group** takes the label off. The customer stays.
///   * **Delete customer** removes them from the entire customer database —
///     the same soft delete as the Customers page.
///
/// Pinned here because collapsing them into one "delete" (or letting the
/// confirm read like a group-only action) is exactly the kind of tidy-up that
/// would quietly wipe customer records a shop only meant to unlabel.
///
/// The permission split is pinned too: membership is `customers.manage_groups`,
/// deleting the customer is `customers.delete`, and holding one must never
/// hand you the other.
const _groupId = 'g1';

final _group = CustomerGroup.fromJson({
  'id': _groupId,
  'name': 'VIP',
  'color': '#e67e3a',
  'description': 'Regulars worth calling',
  '_count': {'customers': 2},
});

Paginated<Customer> _members() => Paginated(
      items: [
        Customer.fromJson({
          'id': 'c1',
          'name': 'Ama Owusu',
          'phone': '0244000111',
          'totalOrders': 4,
          'totalSpent': 120.0,
          'groupIds': [_groupId],
        }),
        Customer.fromJson({
          'id': 'c2',
          'name': 'Kwame Mensah',
          'phone': '0553617445',
          'totalOrders': 0,
          'totalSpent': 0.0,
          'groupIds': [_groupId],
        }),
      ],
      pagination:
          const Pagination(page: 1, limit: 25, total: 2, totalPages: 1),
    );

Widget _harness({required Set<String> keys}) => ProviderScope(
      overrides: [
        // isAdmin: false so the key set under test is the one that decides —
        // an ADMIN bypass would make every gating assertion below vacuous.
        permissionsProvider
            .overrideWithValue(Permissions(isAdmin: false, keys: keys)),
        customerGroupsProvider.overrideWith((ref) async => [_group]),
        groupMembersProvider(_groupId).overrideWith((ref) async => _members()),
      ],
      child: const MaterialApp(
        home: CustomerGroupDetailPage(groupId: _groupId),
      ),
    );

Future<void> _openRowMenu(WidgetTester t) async {
  await t.tap(find.byIcon(Icons.more_vert_rounded).first);
  await t.pumpAndSettle();
}

void main() {
  group('customer group members', () {
    testWidgets('lists the members and offers both ways out', (t) async {
      await t.pumpWidget(_harness(
          keys: {'customers.view', 'customers.manage_groups', 'customers.delete'}));
      await t.pumpAndSettle();

      // The group is named and counted, so it is obvious whose list this is.
      expect(find.text('VIP'), findsWidgets);
      expect(find.text('Regulars worth calling'), findsOneWidget);
      expect(find.text('2 customers'), findsOneWidget);
      expect(find.text('Ama Owusu'), findsOneWidget);
      expect(find.text('0553617445'), findsOneWidget);

      await _openRowMenu(t);
      expect(find.text('Remove from group'), findsOneWidget);
      expect(find.text('Keeps the customer'), findsOneWidget);
      expect(find.text('Delete customer'), findsOneWidget);
      expect(find.text('Removes them everywhere'), findsOneWidget);
    });

    testWidgets('the delete confirm says it reaches beyond the group',
        (t) async {
      await t.pumpWidget(_harness(
          keys: {'customers.view', 'customers.manage_groups', 'customers.delete'}));
      await t.pumpAndSettle();

      await _openRowMenu(t);
      await t.tap(find.text('Delete customer'));
      await t.pumpAndSettle();

      expect(find.text('Delete Ama Owusu?'), findsOneWidget);
      // Names the group it is NOT limited to, states the blast radius, and
      // points at both the way back and the softer action.
      expect(find.textContaining('not just from "VIP"'), findsOneWidget);
      expect(find.textContaining('POS lookup and SMS audiences'), findsOneWidget);
      expect(find.textContaining('Recently deleted'), findsOneWidget);
      expect(find.textContaining('Remove from group'), findsOneWidget);

      // Nothing happens until it is confirmed.
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(find.text('Ama Owusu'), findsOneWidget);
    });

    testWidgets('managing the group never confers deleting the customer',
        (t) async {
      await t.pumpWidget(
          _harness(keys: {'customers.view', 'customers.manage_groups'}));
      await t.pumpAndSettle();

      expect(find.text('Add customers'), findsOneWidget);
      await _openRowMenu(t);
      expect(find.text('Remove from group'), findsOneWidget);
      expect(find.text('Delete customer'), findsNothing);
    });

    testWidgets('deleting customers never confers editing the group',
        (t) async {
      await t.pumpWidget(
          _harness(keys: {'customers.view', 'customers.delete'}));
      await t.pumpAndSettle();

      // No way to add or remove members…
      expect(find.text('Add customers'), findsNothing);
      expect(find.byIcon(Icons.edit_outlined), findsNothing);
      await _openRowMenu(t);
      expect(find.text('Remove from group'), findsNothing);
      // …but the customer-wide delete they do hold is still offered.
      expect(find.text('Delete customer'), findsOneWidget);
    });

    testWidgets('a viewer with neither permission gets no row menu at all',
        (t) async {
      await t.pumpWidget(_harness(keys: {'customers.view'}));
      await t.pumpAndSettle();

      expect(find.text('Ama Owusu'), findsOneWidget); // the list still reads
      expect(find.byIcon(Icons.more_vert_rounded), findsNothing);
      expect(find.text('Add customers'), findsNothing);
    });

    testWidgets('the row survives a phone-width screen', (t) async {
      // A member row carries more than the customer list's does (name, phone,
      // spend, orders AND the actions menu), and the shop reads this on a
      // phone — an overflow here throws the test.
      await t.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => t.binding.setSurfaceSize(null));

      await t.pumpWidget(_harness(
          keys: {'customers.view', 'customers.manage_groups', 'customers.delete'}));
      await t.pumpAndSettle();

      expect(find.text('Ama Owusu'), findsOneWidget);
      expect(find.byIcon(Icons.more_vert_rounded), findsNWidgets(2));
    });
  });
}
