import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../branches/presentation/branches_settings_page.dart';
import '../application/acting_tenant_controller.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';
import 'store_picker_list.dart';

/// Branches — a master-detail: list every store (with its branch count), tap to
/// set up its locations / multi-branch. Same shape as Payouts; the editor
/// (`BranchesSettingsView`) is store-scoped, so opening a store starts a
/// CONSOLE session for it and "All stores" returns to the list.
class BranchesPage extends ConsumerStatefulWidget {
  const BranchesPage({super.key});

  @override
  ConsumerState<BranchesPage> createState() => _BranchesPageState();
}

class _BranchesPageState extends ConsumerState<BranchesPage> {
  bool _busy = false;

  Future<void> _open(SystemTenant t) async {
    setState(() => _busy = true);
    try {
      await ref
          .read(actingTenantControllerProvider.notifier)
          .start(t, mode: 'CONSOLE');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Could not open $e'),
            backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final acting = ref.watch(actingTenantControllerProvider).valueOrNull;

    if (acting != null) {
      return ConsolePage(
        title: 'Branches',
        subtitle: 'Locations and multi-branch setup for the selected store.',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () =>
                      ref.read(actingTenantControllerProvider.notifier).stop(),
                  icon: const Icon(Icons.arrow_back_rounded, size: 18),
                  label: const Text('All stores'),
                  style: TextButton.styleFrom(
                      foregroundColor: AppColors.charcoal600,
                      padding: const EdgeInsets.symmetric(horizontal: 8)),
                ),
              ),
            ),
            const Expanded(child: BranchesSettingsView()),
          ],
        ),
      );
    }

    return ConsolePage(
      title: 'Branches',
      subtitle: 'Pick a store to set up its locations and multi-branch.',
      child: ConsoleStoreList(
        onSelect: _busy ? (_) {} : _open,
        subtitle: (t) => '${t.slug} · '
            '${t.branchCount} ${t.branchCount == 1 ? 'branch' : 'branches'}',
      ),
    );
  }
}
