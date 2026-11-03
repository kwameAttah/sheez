import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/accounting.dart';
import '../../roles/data/roles_repository.dart';
import '../data/accounting_repository.dart';
import 'accounting_widgets.dart';

const _types = ['ASSET', 'LIABILITY', 'EQUITY', 'REVENUE', 'EXPENSE'];

/// Accounting → Chart of accounts. Editable; an account that has been posted
/// to can be renamed or deactivated but never deleted (F2), and the accounts
/// the automatic postings rely on cannot be switched off.
class ChartOfAccountsPage extends ConsumerWidget {
  const ChartOfAccountsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perms = ref.watch(permissionsProvider);
    final canManage = perms.can('accounting.manage');
    return AccountingPage(
      title: 'Chart of accounts',
      subtitle: 'The accounts your money is sorted into.',
      floatingActionButton: canManage
          ? FloatingActionButton.extended(
              onPressed: () => _edit(context, ref, null),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Account'),
            )
          : null,
      child: AsyncValueView<List<LedgerAccount>>(
        value: ref.watch(ledgerAccountsProvider),
        onRetry: () => ref.invalidate(ledgerAccountsProvider),
        isEmpty: (l) => l.isEmpty,
        empty: const NotSetUpState(),
        data: (list) => ListView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 96),
          children: [
            for (final t in _types) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
                child: Text(
                  accountTypeLabel(t),
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                ),
              ),
              Panel(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    for (final a in list.where((a) => a.type == t))
                      ListTile(
                        dense: true,
                        enabled: a.isActive,
                        title: Text('${a.code}  ${a.name}'),
                        subtitle: Text(
                          [
                            a.group,
                            if (a.isContra) 'contra',
                            if (a.systemKey != null) 'used by automatic postings',
                          ].join(' · '),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!a.isActive) const StatusChip('Inactive'),
                            IconButton(
                              tooltip: 'Open ledger',
                              onPressed: () => context.go('/accounting/ledger?account=${a.code}'),
                              icon: const Icon(Icons.list_alt_rounded, size: 20),
                            ),
                          ],
                        ),
                        onTap: canManage ? () => _edit(context, ref, a) : null,
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref, LedgerAccount? a) async {
    final code = TextEditingController(text: a?.code ?? '');
    final name = TextEditingController(text: a?.name ?? '');
    final group = TextEditingController(text: a?.group ?? '');
    var type = a?.type ?? 'EXPENSE';
    var active = a?.isActive ?? true;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(a == null ? 'New account' : 'Edit ${a.code}'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (a == null)
                  TextField(
                    controller: code,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Code (3 to 6 digits)'),
                  ),
                TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'Name'),
                ),
                TextField(
                  controller: group,
                  decoration: const InputDecoration(labelText: 'Group (e.g. Utilities and gas)'),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  value: type,
                  decoration: InputDecoration(
                    labelText: 'Type',
                    helperText: a != null && a.hasPostings
                        ? 'Has postings: the type cannot change.'
                        : null,
                  ),
                  items: [
                    for (final t in _types)
                      DropdownMenuItem(value: t, child: Text(accountTypeLabel(t))),
                  ],
                  onChanged: a != null && a.hasPostings ? null : (v) => set(() => type = v ?? type),
                ),
                if (a != null)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Active'),
                    value: active,
                    onChanged: (v) => set(() => active = v),
                  ),
              ],
            ),
          ),
          actions: [
            if (a != null && !a.hasPostings && a.systemKey == null)
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'delete'),
                child: const Text('Delete', style: TextStyle(color: AppColors.danger)),
              ),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (action == null) return;
    final repo = ref.read(accountingRepositoryProvider);
    try {
      if (action == 'delete') {
        await repo.deleteAccount(a!.code);
      } else if (a == null) {
        await repo.createAccount(
          code: code.text.trim(),
          name: name.text.trim(),
          type: type,
          group: group.text.trim(),
        );
      } else {
        await repo.updateAccount(a.code, {
          if (name.text.trim() != a.name) 'name': name.text.trim(),
          if (group.text.trim() != a.group) 'group': group.text.trim(),
          if (type != a.type) 'type': type,
          if (active != a.isActive) 'isActive': active,
        });
      }
      ref.invalidate(ledgerAccountsProvider);
    } catch (e) {
      if (context.mounted) showAccountingError(context, e);
    }
  }
}
