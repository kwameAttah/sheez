// A branch can skip the kitchen display (Settings → Branches → edit). The rule
// of where an order goes is the server's (server/scripts/test-branch-kitchen.ts).
// Here: the switch is offered only where it means something, and saving sends
// it only when it changed.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/feature_flags/feature_flags_provider.dart';
import 'package:foodbase_mobile/src/features/auth/application/auth_controller.dart';
import 'package:foodbase_mobile/src/features/branches/data/branches_repository.dart';
import 'package:foodbase_mobile/src/features/branches/presentation/branches_settings_page.dart';
import 'package:foodbase_mobile/src/models/branch.dart';
import 'package:foodbase_mobile/src/models/enums.dart';
import 'package:foodbase_mobile/src/models/user.dart';

class _Repo implements BranchesRepository {
  final updates = <Map<String, Object?>>[];

  @override
  Future<Branch> update(
    String id, {
    String? name,
    String? address,
    String? phone,
    String? email,
    bool? isActive,
    bool? kitchenDisplay,
  }) async {
    updates.add({'id': id, 'kitchenDisplay': kitchenDisplay});
    return Branch(id: id, name: name ?? '', code: 'X', isActive: true);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Branches are set up by platform staff (User.canSetupBranches).
class _Owner extends AuthController {
  @override
  Future<AuthState> build() async => const AuthState(
    user: User(
      id: 'u1',
      email: 'owner@example.com',
      name: 'Owner',
      role: UserRole.systemAdmin,
      isActive: true,
    ),
    tenant: TenantInfo(id: 't1', name: 'Sheez Cafeteria', slug: 'sheez'),
  );
}

const _branches = [
  Branch(id: 'main', name: 'Restaurant', code: 'MAIN', isActive: true),
  Branch(
    id: 'pas',
    name: 'Pastries',
    code: 'PAS',
    isActive: true,
    kitchenDisplay: false,
  ),
];

Future<_Repo> _pump(WidgetTester t, {required bool kitchen}) async {
  final repo = _Repo();
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        branchesRepositoryProvider.overrideWithValue(repo),
        authControllerProvider.overrideWith(_Owner.new),
        featureFlagsProvider.overrideWith(
          (ref) async => {'kitchen_orders': kitchen},
        ),
        branchingConfigProvider.overrideWith(
          (ref) async => BranchingConfig.fromJson(const {
            'multiBranchEnabled': true,
            'defaultBranchId': 'main',
          }),
        ),
        manageBranchesProvider.overrideWith((ref) async => _branches),
        branchesListProvider.overrideWith((ref) async => _branches),
      ],
      child: const MaterialApp(home: Scaffold(body: BranchesSettingsView())),
    ),
  );
  await t.pumpAndSettle();
  return repo;
}

void main() {
  test('absent reads as on', () {
    final b = Branch.fromJson(const {'id': 'b', 'name': 'B', 'code': 'B'});
    expect(b.kitchenDisplay, isTrue);
    expect(
      Branch.fromJson(const {
        'id': 'b',
        'name': 'B',
        'code': 'B',
        'kitchenDisplay': false,
      }).kitchenDisplay,
      isFalse,
    );
  });

  testWidgets('the list marks a branch that skips the kitchen', (t) async {
    await _pump(t, kitchen: true);
    expect(find.text('No kitchen'), findsOneWidget);
  });

  testWidgets('a store without a kitchen display is not asked', (t) async {
    await _pump(t, kitchen: false);
    expect(find.text('No kitchen'), findsNothing);
    await t.tap(find.byTooltip('Edit').first);
    await t.pumpAndSettle();
    expect(find.text('Send orders to the kitchen display'), findsNothing);
  });

  testWidgets('switching it off is sent', (
    t,
  ) async {
    final repo = await _pump(t, kitchen: true);

    // Restaurant: on. Turn it off.
    await t.tap(find.byTooltip('Edit').first);
    await t.pumpAndSettle();
    expect(
      find.text('Sales at this branch appear on the kitchen display.'),
      findsOneWidget,
    );
    await t.tap(find.text('Send orders to the kitchen display'));
    await t.pumpAndSettle();
    expect(find.textContaining('never reach the kitchen display'), findsOneWidget);
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(repo.updates.last, {'id': 'main', 'kitchenDisplay': false});
  });

  testWidgets('saving a branch untouched sends no kitchen value', (t) async {
    final repo = await _pump(t, kitchen: true);
    // Pastries: already off. Save without touching it.
    await t.tap(find.byTooltip('Edit').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(repo.updates.last, {'id': 'pas', 'kitchenDisplay': null});
  });
}
