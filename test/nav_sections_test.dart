// Where two opt-in modules sit in the menu:
// - Meal programmes is its own section, not part of Marketing, and the whole
//   section goes away for a store without the feature.
// - The WhatsApp inbox is called "Chat" and sits under Overview, not Marketing,
//   because the accounts team uses it (payment slips) as much as the counter.
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/shell/presentation/nav_destinations.dart';
import 'package:foodbase_mobile/src/models/enums.dart';

const _mealPaths = ['/meal-programmes', '/meal-parents', '/meal-serving', '/meal-reports', '/meal-payments', '/meal-dashboard'];

NavGroup? _group(List<NavGroup> groups, String label) {
  for (final g in groups) {
    if (g.label == label) return g;
  }
  return null;
}

List<String> _paths(NavGroup? g) =>
    g == null ? const [] : g.destinations.map((d) => d.path).toList();

void main() {
  const owner = UserRole.owner;
  const keys = {
    'dashboard.view',
    'meal_programmes.view',
    'meal_programmes.serve',
    'meal_programmes.finance',
    'whatsapp_inbox.view',
    'customers.view',
  };

  group('Meal programmes section', () {
    test('holds the six meal items, in order', () {
      expect(_paths(_group(navGroups, 'Meal Programmes')), _mealPaths);
    });

    test('Marketing holds no meal item', () {
      final marketing = _paths(_group(navGroups, 'Marketing'));
      for (final p in _mealPaths) {
        expect(marketing, isNot(contains(p)));
      }
    });

    test('sits right after Pre-Orders', () {
      final labels = navGroups.map((g) => g.label).toList();
      expect(labels.indexOf('Meal Programmes'), labels.indexOf('Pre-Orders') + 1);
    });

    test('a store with the feature sees it', () {
      expect(_group(visibleGroupsFor(owner, keys), 'Meal Programmes')?.destinations.length, 6);
    });

    test('a store without the feature does not see it at all', () {
      final groups = visibleGroupsFor(owner, keys, hiddenPaths: kMealProgrammesPaths);
      expect(_group(groups, 'Meal Programmes'), isNull);
    });

    test('the person serving meals sees only Serve meals', () {
      final groups = visibleGroupsFor(UserRole.cashier, {'meal_programmes.serve'});
      expect(_paths(_group(groups, 'Meal Programmes')), ['/meal-serving']);
    });
  });

  group('Chat', () {
    test('is called Chat and sits under Overview, right after Dashboard', () {
      final overview = _group(navGroups, 'Overview')!;
      expect(_paths(overview), ['/dashboard', '/whatsapp']);
      expect(overview.destinations[1].label, 'Chat');
    });

    test('is no longer under Marketing', () {
      expect(_paths(_group(navGroups, 'Marketing')), isNot(contains('/whatsapp')));
    });

    test('an accounts role given only the inbox key sees Chat and nothing of Marketing',
        () {
      final groups = visibleGroupsFor(
          UserRole.manager, {'whatsapp_inbox.view', 'meal_programmes.finance'});
      expect(_paths(_group(groups, 'Overview')), contains('/whatsapp'));
      expect(_group(groups, 'Marketing'), isNull);
      // The dashboard shares the finance permission with Meal payments.
      expect(_paths(_group(groups, 'Meal Programmes')), ['/meal-payments', '/meal-dashboard']);
    });

    test('a role without the inbox key does not see Chat', () {
      final groups = visibleGroupsFor(UserRole.manager, {'dashboard.view'});
      expect(_paths(_group(groups, 'Overview')), isNot(contains('/whatsapp')));
    });

    test('a store without the feature does not see Chat', () {
      final groups = visibleGroupsFor(owner, keys, hiddenPaths: kWhatsappInboxPaths);
      expect(_paths(_group(groups, 'Overview')), isNot(contains('/whatsapp')));
    });
  });
}
