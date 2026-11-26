import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../models/store_settings.dart';
import '../../branches/data/branches_repository.dart';
import '../data/settings_repository.dart';
import 'settings_shell.dart';

/// Who a change on Settings → POS is for, in a store with branches.
enum PosSettingsScope {
  /// Every branch (the store's own settings). What the page always did.
  store,

  /// The active branch only. It keeps what differs from the store.
  branch,
}

/// What the user picked on the page; null until they pick. Forgotten when the
/// active branch changes, so each branch starts from its own default.
final posSettingsScopeChoiceProvider = StateProvider<PosSettingsScope?>((ref) {
  ref.watch(currentBranchProvider.select((b) => b?.id));
  return null;
});

/// Bumped after "Use the store's settings", so the form is rebuilt from what is
/// now stored.
final _posScopeGenerationProvider = StateProvider<int>((ref) => 0);

/// The scope in force: null for a single-branch store (no choice to make).
/// Until the user picks, a branch that already has its own settings opens on
/// itself and any other opens on "All branches", which is what the page did
/// before branches could differ.
PosSettingsScope? resolvePosSettingsScope(
  PosSettingsScope? choice,
  StoreSettings settings,
) {
  final branch = settings.posBranch;
  if (branch == null) return null;
  return choice ??
      (branch.keys.isNotEmpty ? PosSettingsScope.branch : PosSettingsScope.store);
}

/// Hands a POS settings form the settings it should edit: the store's own
/// under "All branches", the active branch's otherwise. The form is rebuilt
/// whenever that changes, so its fields always start from the right values.
class PosScopedSettings extends ConsumerWidget {
  const PosScopedSettings({
    super.key,
    required this.settings,
    required this.builder,
  });

  final StoreSettings settings;
  final Widget Function(StoreSettings editing, PosSettingsScope? scope) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A single-branch store has no choice to make (and nothing to look up).
    final scope = settings.posBranch == null
        ? null
        : resolvePosSettingsScope(
            ref.watch(posSettingsScopeChoiceProvider),
            settings,
          );
    final generation = ref.watch(_posScopeGenerationProvider);
    final editing =
        scope == PosSettingsScope.store ? settings.storeWide : settings;
    return KeyedSubtree(
      key: ValueKey('$scope|${settings.posBranch?.branchId}|$generation'),
      child: builder(editing, scope),
    );
  }
}

/// Saves a POS settings patch for [scope]: one branch, or the whole store.
Future<void> persistPosSettings(
  WidgetRef ref,
  PosSettingsScope? scope,
  Map<String, Object?> patch,
) {
  final repo = ref.read(settingsRepositoryProvider);
  return scope == PosSettingsScope.branch
      ? repo.updateBranchPos(patch)
      : repo.update(patch);
}

/// The "who is this for" card at the top of Settings → POS and POS design.
/// Renders nothing for a single-branch store.
class PosBranchScopeCard extends ConsumerWidget {
  const PosBranchScopeCard({super.key, required this.scope});

  final PosSettingsScope? scope;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = this.scope;
    final live = ref.watch(storeSettingsProvider).valueOrNull?.posBranch;
    if (scope == null || live == null) return const SizedBox.shrink();

    final branches = ref.watch(activeBranchesProvider);
    final name = branches
            .where((b) => b.id == live.branchId)
            .map((b) => b.name)
            .firstOrNull ??
        'This branch';
    final own = live.keys.length;
    final ownText = own == 1 ? '1 setting' : '$own settings';

    void pick(PosSettingsScope next) {
      if (next == scope) return;
      if (settingsUnsavedChanges.value) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(const SnackBar(
            content: Text('Save or discard your changes first.'),
          ));
        return;
      }
      ref.read(posSettingsScopeChoiceProvider.notifier).state = next;
    }

    Future<void> reset() async {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Use the store’s settings at $name?'),
          content: Text(
            '$name will drop its own $ownText and follow "All branches" '
            'again. Other branches are not affected.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Use the store’s settings'),
            ),
          ],
        ),
      );
      if (ok != true) return;
      try {
        await ref.read(settingsRepositoryProvider).resetBranchPos();
        settingsUnsavedChanges.value = false;
        ref.invalidate(storeSettingsProvider);
        await ref.read(storeSettingsProvider.future);
        ref.read(_posScopeGenerationProvider.notifier).state++;
      } on ApiException catch (e) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message), backgroundColor: AppColors.danger),
        );
      }
    }

    return SettingsSection(
      title: 'These settings are for',
      children: [
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<PosSettingsScope>(
            showSelectedIcon: false,
            segments: [
              const ButtonSegment(
                value: PosSettingsScope.store,
                label: Text('All branches'),
              ),
              ButtonSegment(
                value: PosSettingsScope.branch,
                label: Text('$name only', overflow: TextOverflow.ellipsis),
              ),
            ],
            selected: {scope},
            onSelectionChanged: (s) => pick(s.first),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          scope == PosSettingsScope.branch
              ? (own == 0
                  ? 'Changes you save here apply at $name only. Right now it '
                      'is the same as the other branches.'
                  : 'Changes you save here apply at $name only. It has its '
                      'own $ownText; everything else follows "All branches".')
              : (own == 0
                  ? 'Changes you save here apply at every branch.'
                  : 'Changes you save here apply at every branch, except '
                      'that $name keeps its own $ownText.'),
          style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
        ),
        if (own > 0)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: reset,
              child: Text('Use the store’s settings at $name'),
            ),
          ),
      ],
    );
  }
}
