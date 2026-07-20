import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../custom_domain/presentation/custom_domain_settings_view.dart';
import '../application/acting_tenant_controller.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';
import 'store_picker_list.dart';

/// Custom domain — a master-detail: list every store, tap to set up its
/// white-label host. Same shape as Branches; the editor
/// (`CustomDomainSettingsView`) is store-scoped, so opening a store starts a
/// CONSOLE session for it and "All stores" returns to the list.
class CustomDomainPage extends ConsumerStatefulWidget {
  const CustomDomainPage({super.key});

  @override
  ConsumerState<CustomDomainPage> createState() => _CustomDomainPageState();
}

class _CustomDomainPageState extends ConsumerState<CustomDomainPage> {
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
        title: 'Custom domain',
        subtitle: 'A branded host for the selected store.',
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
            const Expanded(child: CustomDomainSettingsView()),
          ],
        ),
      );
    }

    return ConsolePage(
      title: 'Custom domain',
      subtitle: 'Pick a store to set up its white-label host.',
      child: ConsoleStoreList(onSelect: _busy ? (_) {} : _open),
    );
  }
}
