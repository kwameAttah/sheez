import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/branch.dart';
import '../../auth/application/auth_controller.dart';
import '../data/branches_repository.dart';

/// Branch setup: enable multi-branch, pick the stock / receipt-identity mode,
/// and create / edit / deactivate locations.
///
/// Platform-staff surface. It has exactly ONE home — the System console's
/// "Branches" tab — and deliberately no route under /settings: multi-branch
/// rewires the POS money path (a flip to PER_BRANCH stock re-seeds stock and
/// changes every sale's decrement), so it is provisioned FOR a shop, never left
/// as a switch the shop can trip on itself. There is no page wrapper and no
/// /settings/branches route, so there is nothing for a stale bookmark to reach.
///
/// A body widget (no Scaffold) because the console hosts it as a tab. Everyone
/// still USES branches — the switcher, branch reports and stock transfers all
/// run on `branches.view`, which every shop role keeps. The server role-gates
/// every write (see `branches.routes.ts`); this is UX, not the boundary.
class BranchesSettingsView extends ConsumerWidget {
  const BranchesSettingsView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canManage =
        ref.watch(authControllerProvider).valueOrNull?.user?.canSetupBranches ??
            false;
    final config = ref.watch(branchingConfigProvider).valueOrNull;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _ConfigCard(config: config, canManage: canManage),
        const SizedBox(height: 16),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text('Locations',
                        style: TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 15)),
                  ),
                  if (canManage)
                    TextButton.icon(
                      onPressed: () => _openEditor(context, ref, null),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Add branch'),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              AsyncValueView<List<Branch>>(
                value: ref.watch(manageBranchesProvider),
                data: (branches) {
                  if (branches.isEmpty) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text('No branches yet.',
                          style: TextStyle(color: AppColors.charcoal500)),
                    );
                  }
                  return Column(
                    children: [
                      for (final b in branches)
                        _BranchTile(branch: b, canManage: canManage),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ConfigCard extends ConsumerWidget {
  const _ConfigCard({required this.config, required this.canManage});
  final BranchingConfig? config;
  final bool canManage;

  Future<void> _update(BuildContext context, WidgetRef ref,
      {bool? multiBranchEnabled,
      String? stockMode,
      String? identityMode,
      String? billingMode}) async {
    try {
      await ref.read(branchesRepositoryProvider).updateConfig(
            multiBranchEnabled: multiBranchEnabled,
            stockMode: stockMode,
            identityMode: identityMode,
            billingMode: billingMode,
          );
      ref.invalidate(branchingConfigProvider);
      ref.invalidate(branchesListProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Branch settings updated')));
      }
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = config?.multiBranchEnabled ?? false;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Enable multi-branch',
                        style: TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 15)),
                    SizedBox(height: 2),
                    Text(
                        'Track sales, sessions and staff per location. When off, everything runs as a single shop.',
                        style: TextStyle(
                            fontSize: 12, color: AppColors.charcoal500)),
                  ],
                ),
              ),
              Switch(
                value: enabled,
                onChanged: canManage
                    ? (v) => _update(context, ref, multiBranchEnabled: v)
                    : null,
              ),
            ],
          ),
          if (enabled) ...[
            const Divider(height: 24),
            _modeDropdown(
              label: 'Stock tracking',
              value: config?.stockMode ?? 'SHARED',
              enabled: canManage,
              options: const {
                'SHARED': 'Shared — one pool for all branches',
                'PER_BRANCH': 'Per branch — each tracks its own stock',
              },
              onChanged: (v) async {
                if (v == 'PER_BRANCH') {
                  final ok = await _confirm(context,
                      'Switch to per-branch stock? Current product quantities seed the main branch; other branches start empty and must be stocked.');
                  if (!ok) return;
                }
                if (context.mounted) _update(context, ref, stockMode: v);
              },
            ),
            const SizedBox(height: 12),
            _modeDropdown(
              label: 'Receipt identity',
              value: config?.identityMode ?? 'CENTRAL',
              enabled: canManage,
              options: const {
                'CENTRAL': 'Central — one name/address on receipts',
                'PER_BRANCH': 'Per branch — each prints its own',
              },
              onChanged: (v) => _update(context, ref, identityMode: v),
            ),
            const SizedBox(height: 12),
            _modeDropdown(
              label: 'Subscription billing',
              value: config?.billingMode ?? 'CENTRAL',
              enabled: canManage,
              options: const {
                'CENTRAL': 'Central — one subscription for the whole store',
                'PER_BRANCH': 'Per branch — each branch billed separately',
              },
              onChanged: (v) async {
                if (v == 'PER_BRANCH') {
                  final ok = await _confirm(context,
                      'Switch to per-branch billing? Each branch will need its own subscription set in the Subscription tab, and a lapsed branch is paused on its own. The store\'s current subscription no longer covers every branch.');
                  if (!ok) return;
                }
                if (context.mounted) _update(context, ref, billingMode: v);
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _modeDropdown({
    required String label,
    required String value,
    required bool enabled,
    required Map<String, String> options,
    required ValueChanged<String> onChanged,
  }) {
    return InputDecorator(
      decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          isExpanded: true,
          value: options.containsKey(value) ? value : options.keys.first,
          items: [
            for (final e in options.entries)
              DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: enabled ? (v) { if (v != null) onChanged(v); } : null,
        ),
      ),
    );
  }
}

class _BranchTile extends ConsumerWidget {
  const _BranchTile({required this.branch, required this.canManage});
  final Branch branch;
  final bool canManage;

  Future<void> _toggleActive(BuildContext context, WidgetRef ref) async {
    try {
      final repo = ref.read(branchesRepositoryProvider);
      if (branch.isActive) {
        await repo.deactivate(branch.id);
      } else {
        await repo.update(branch.id, isActive: true);
      }
      ref.invalidate(manageBranchesProvider);
      ref.invalidate(branchesListProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Branch updated')));
      }
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final subtitle = [branch.address, branch.phone]
        .where((s) => s != null && s.isNotEmpty)
        .join(' · ');
    final isMain = branch.code == 'MAIN';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(branch.name,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(width: 8),
                    _chip(branch.code, AppColors.cream200, AppColors.charcoal600),
                    if (!branch.kitchenDisplay &&
                        ref.watch(kitchenOrdersEnabledProvider)) ...[
                      const SizedBox(width: 6),
                      _chip('No kitchen', AppColors.cream200,
                          AppColors.charcoal600),
                    ],
                    if (!branch.isActive) ...[
                      const SizedBox(width: 6),
                      _chip('Inactive', const Color(0xFFF6D9D9), AppColors.danger),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(subtitle.isEmpty ? 'No contact details' : subtitle,
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal500)),
              ],
            ),
          ),
          if (canManage) ...[
            IconButton(
              tooltip: 'Edit',
              icon: const Icon(Icons.edit_outlined, size: 18),
              onPressed: () => _openEditor(context, ref, branch),
            ),
            IconButton(
              tooltip: branch.isActive ? 'Deactivate' : 'Reactivate',
              icon: Icon(
                  branch.isActive
                      ? Icons.toggle_on_rounded
                      : Icons.toggle_off_rounded,
                  size: 22,
                  color: branch.isActive ? AppColors.sage600 : AppColors.charcoal400),
              // The default branch must stay active (it anchors single-branch data).
              onPressed:
                  (isMain && branch.isActive) ? null : () => _toggleActive(context, ref),
            ),
          ],
        ],
      ),
    );
  }

  Widget _chip(String text, Color bg, Color fg) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
        child: Text(text,
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg)),
      );
}

Future<bool> _confirm(BuildContext context, String message) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Continue')),
      ],
    ),
  );
  return ok ?? false;
}

/// Create / edit branch dialog.
void _openEditor(BuildContext context, WidgetRef ref, Branch? existing) {
  final nameCtrl = TextEditingController(text: existing?.name ?? '');
  final codeCtrl = TextEditingController(text: existing?.code ?? '');
  final addressCtrl = TextEditingController(text: existing?.address ?? '');
  final phoneCtrl = TextEditingController(text: existing?.phone ?? '');
  // Only offered for a branch that exists, in a store that has a kitchen
  // display at all.
  final kitchenOffered =
      existing != null && ref.read(kitchenOrdersEnabledProvider);
  bool kitchenDisplay = existing?.kitchenDisplay ?? true;
  bool saving = false;

  showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        Future<void> save() async {
          final name = nameCtrl.text.trim();
          final code = codeCtrl.text.trim().toUpperCase();
          if (name.isEmpty || code.isEmpty) return;
          setState(() => saving = true);
          try {
            final repo = ref.read(branchesRepositoryProvider);
            if (existing != null) {
              await repo.update(existing.id,
                  name: name,
                  address: addressCtrl.text.trim(),
                  phone: phoneCtrl.text.trim(),
                  // Sent only when it changed, so an untouched branch keeps
                  // no value (absent = on).
                  kitchenDisplay:
                      kitchenOffered && kitchenDisplay != existing.kitchenDisplay
                          ? kitchenDisplay
                          : null);
            } else {
              await repo.create(
                  name: name,
                  code: code,
                  address: addressCtrl.text.trim(),
                  phone: phoneCtrl.text.trim());
            }
            ref.invalidate(manageBranchesProvider);
            ref.invalidate(branchesListProvider);
            if (ctx.mounted) {
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text(existing != null ? 'Branch updated' : 'Branch created')));
            }
          } on ApiException catch (e) {
            setState(() => saving = false);
            if (ctx.mounted) {
              ScaffoldMessenger.of(ctx)
                  .showSnackBar(SnackBar(content: Text(e.message)));
            }
          }
        }

        return AlertDialog(
          title: Text(existing != null ? 'Edit branch' : 'New branch'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'Name', hintText: 'West Branch'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: codeCtrl,
                  enabled: existing == null,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Code',
                    hintText: 'WEST',
                    helperText: 'Short code on receipts (A–Z, 0–9). Cannot change later.',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: addressCtrl,
                  decoration: const InputDecoration(labelText: 'Address'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: phoneCtrl,
                  decoration: const InputDecoration(labelText: 'Phone'),
                ),
                if (kitchenOffered) ...[
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Send orders to the kitchen display'),
                    subtitle: Text(kitchenDisplay
                        ? 'Sales at this branch appear on the kitchen display.'
                        : 'Sales at this branch are handed over at the '
                            'counter and never reach the kitchen display.'),
                    value: kitchenDisplay,
                    onChanged: (v) => setState(() => kitchenDisplay = v),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: saving ? null : save,
              child: Text(existing != null ? 'Save' : 'Create'),
            ),
          ],
        );
      },
    ),
  );
}
