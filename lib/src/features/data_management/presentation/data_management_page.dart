import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/data_management.dart';
import '../../auth/application/auth_controller.dart';
import '../data/data_management_repository.dart';
import '../../settings/presentation/settings_shell.dart';

class DataManagementPage extends ConsumerWidget {
  const DataManagementPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isAdmin =
        ref.watch(authControllerProvider).valueOrNull?.user?.isAdmin ?? false;
    if (!isAdmin) {
      return Scaffold(
        appBar: settingsAppBar('Data management'),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text('Admins only.',
                style: TextStyle(color: AppColors.charcoal500)),
          ),
        ),
      );
    }

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          leading: const SettingsBackButton(),
          leadingWidth: SettingsBackButton.width,
          titleSpacing: 4,
          title: const Text('Data management'),
          bottom: const TabBar(
            labelColor: AppColors.brand700,
            indicatorColor: AppColors.brand500,
            unselectedLabelColor: AppColors.charcoal500,
            tabs: [Tab(text: 'Clear data'), Tab(text: 'Archived')],
          ),
        ),
        body: const TabBarView(children: [_ClearDataTab(), _ArchivedTab()]),
      ),
    );
  }
}

class _ClearDataTab extends ConsumerStatefulWidget {
  const _ClearDataTab();

  @override
  ConsumerState<_ClearDataTab> createState() => _ClearDataTabState();
}

class _ClearDataTabState extends ConsumerState<_ClearDataTab> {
  final Set<DataCategory> _selected = {};
  bool _busy = false;

  Future<void> _archive() async {
    if (_selected.isEmpty) return;
    final selected = _selected.toList();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Archive selected data?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
                'This hides the selected data from everyone in the app. It is '
                'NOT permanent — you can restore it from the Archived tab.'),
            const SizedBox(height: 12),
            for (final c in selected)
              Text('• ${c.label}',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Archive')),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _busy = true);
    try {
      await ref.read(dataManagementRepositoryProvider).archive(selected);
      ref.invalidate(dataCountsProvider);
      ref.invalidate(archiveBatchesProvider);
      _selected.clear();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Archived. Restore any time from the Archived tab.')));
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final counts = ref.watch(dataCountsProvider);
    return Scaffold(
      floatingActionButton: _selected.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: _busy ? null : _archive,
              backgroundColor: AppColors.danger,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.2, color: Colors.white))
                  : const Icon(Icons.archive_rounded),
              label: Text('Archive ${_selected.length} selected'),
            ),
      body: AsyncValueView<DataCounts>(
        value: counts,
        onRetry: () => ref.invalidate(dataCountsProvider),
        data: (data) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFFBF1DD),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Row(
                children: [
                  Icon(Icons.shield_outlined, color: Color(0xFF9A6B14)),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Soft delete: archived data is hidden from everyone but '
                      'recoverable from the Archived tab.',
                      style: TextStyle(fontSize: 13, color: Color(0xFF9A6B14)),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => setState(() {
                  if (_selected.length == DataCategory.values.length) {
                    _selected.clear();
                  } else {
                    _selected
                      ..clear()
                      ..addAll(DataCategory.values);
                  }
                }),
                child: Text(_selected.length == DataCategory.values.length
                    ? 'Deselect all'
                    : 'Select all'),
              ),
            ),
            for (final c in DataCategory.values)
              _CategoryTile(
                category: c,
                count: data[c] ?? 0,
                selected: _selected.contains(c),
                onChanged: (v) => setState(() {
                  if (v) {
                    _selected.add(c);
                  } else {
                    _selected.remove(c);
                  }
                }),
              ),
          ],
        ),
      ),
    );
  }
}

class _CategoryTile extends StatelessWidget {
  const _CategoryTile({
    required this.category,
    required this.count,
    required this.selected,
    required this.onChanged,
  });

  final DataCategory category;
  final int count;
  final bool selected;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AppCard(
        onTap: () => onChanged(!selected),
        child: Row(
          children: [
            Icon(category.icon, color: AppColors.brand600),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Text(category.label,
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(width: 8),
                    StatusChip('${Formatters.number(count)} records',
                        tone: count > 0
                            ? StatusTone.neutral
                            : StatusTone.success),
                  ]),
                  const SizedBox(height: 2),
                  Text(category.description,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.charcoal500)),
                ],
              ),
            ),
            Checkbox(
              value: selected,
              activeColor: AppColors.danger,
              onChanged: (v) => onChanged(v ?? false),
            ),
          ],
        ),
      ),
    );
  }
}

class _ArchivedTab extends ConsumerWidget {
  const _ArchivedTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archives = ref.watch(archiveBatchesProvider);
    return AsyncValueView<List<ArchiveBatch>>(
      value: archives,
      onRetry: () => ref.invalidate(archiveBatchesProvider),
      isEmpty: (d) => d.isEmpty,
      empty: const EmptyState(
        title: 'Nothing archived',
        message: 'Data you archive from the Clear data tab appears here, ready '
            'to restore.',
        icon: Icons.inventory_2_outlined,
      ),
      data: (items) => RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(archiveBatchesProvider);
          await ref.read(archiveBatchesProvider.future);
        },
        child: ListView.separated(
          padding: const EdgeInsets.all(16),
          itemCount: items.length,
          separatorBuilder: (_, __) => const SizedBox(height: 10),
          itemBuilder: (_, i) => _ArchiveTile(batch: items[i]),
        ),
      ),
    );
  }
}

class _ArchiveTile extends ConsumerStatefulWidget {
  const _ArchiveTile({required this.batch});
  final ArchiveBatch batch;

  @override
  ConsumerState<_ArchiveTile> createState() => _ArchiveTileState();
}

class _ArchiveTileState extends ConsumerState<_ArchiveTile> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action, String okMsg) async {
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(archiveBatchesProvider);
      ref.invalidate(dataCountsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(okMsg)));
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() {
    final repo = ref.read(dataManagementRepositoryProvider);
    return _run(() => repo.restore(widget.batch.id), 'Data restored.');
  }

  Future<void> _deleteForever() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete permanently?'),
        content: const Text(
            'This empties the archive batch for good. It cannot be undone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete forever'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final repo = ref.read(dataManagementRepositoryProvider);
    return _run(
        () => repo.deleteArchive(widget.batch.id), 'Archive deleted.');
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.batch;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  b.createdAt != null
                      ? Formatters.dateTime(b.createdAt!)
                      : 'Archive',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              StatusChip(b.isRestored ? 'Restored' : 'Archived',
                  tone: b.isRestored ? StatusTone.success : StatusTone.warning),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final c in b.categories)
                StatusChip('${c.label} (${Formatters.number(b.counts[c] ?? 0)})',
                    tone: StatusTone.neutral),
            ],
          ),
          const SizedBox(height: 12),
          if (_busy)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: LinearProgressIndicator(),
            )
          else
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  onPressed: _deleteForever,
                  icon: const Icon(Icons.delete_forever_rounded,
                      size: 18, color: AppColors.danger),
                  label: const Text('Delete',
                      style: TextStyle(color: AppColors.danger)),
                ),
                const SizedBox(width: 8),
                if (!b.isRestored)
                  FilledButton.icon(
                    onPressed: _restore,
                    icon: const Icon(Icons.restore_rounded, size: 18),
                    label: const Text('Restore'),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
