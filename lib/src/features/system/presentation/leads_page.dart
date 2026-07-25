import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../data/system_repository.dart';
import 'add_store_sheet.dart';
import 'console_scaffold.dart';

/// Landing-page "Get started" leads — the funnel's top, previously visible
/// only in the retired portal. The whole point of a lead is to become a
/// store: "Convert to store…" opens the Add-store wizard pre-filled, and a
/// successful create marks the lead CONVERTED automatically.
class LeadsPage extends StatelessWidget {
  const LeadsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const ConsolePage(
      title: 'Leads',
      subtitle: 'People who tapped "Get started" on the landing page.',
      child: _LeadsTab(),
    );
  }
}

class _LeadsTab extends ConsumerStatefulWidget {
  const _LeadsTab();

  @override
  ConsumerState<_LeadsTab> createState() => _LeadsTabState();
}

class _LeadsTabState extends ConsumerState<_LeadsTab> {
  String _search = '';
  String _status = '';
  Timer? _debounce;
  bool _busy = false;

  static const _statuses = ['NEW', 'CONTACTED', 'CONVERTED', 'CLOSED'];

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  LeadsFilter get _filter => (search: _search, status: _status);

  void _onSearch(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) setState(() => _search = value.trim());
    });
  }

  StatusTone _toneFor(String status) => switch (status) {
        'NEW' => StatusTone.info,
        'CONTACTED' => StatusTone.warning,
        'CONVERTED' => StatusTone.success,
        _ => StatusTone.neutral,
      };

  Future<void> _setStatus(SignupLead lead, String status) async {
    setState(() => _busy = true);
    try {
      await ref
          .read(systemRepositoryProvider)
          .updateLead(lead.id, status: status);
      ref.invalidate(signupLeadsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(
              content: Text('${lead.company.isEmpty ? lead.name : lead.company} '
                  'marked ${status.toLowerCase()}')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('$e'), backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _convert(SignupLead lead) async {
    await showAddStoreSheet(
      context,
      initialName: lead.company.isEmpty ? lead.name : lead.company,
      initialOwnerName: lead.name,
      initialPhone: lead.phone,
      leadId: lead.id,
    );
    // The sheet invalidates on success; a cancelled sheet costs one refetch.
    ref.invalidate(signupLeadsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final leads = ref.watch(signupLeadsProvider(_filter));

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  onChanged: _onSearch,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search_rounded, size: 20),
                    hintText: 'Search by name, company or phone',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh_rounded, size: 20),
                onPressed: () => ref.invalidate(signupLeadsProvider),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 6,
              children: [
                ChoiceChip(
                  label: const Text('All'),
                  selected: _status.isEmpty,
                  onSelected: (_) => setState(() => _status = ''),
                ),
                for (final s in _statuses)
                  ChoiceChip(
                    label: Text(s),
                    selected: _status == s,
                    onSelected: (_) => setState(() => _status = s),
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: AsyncValueView(
            value: leads,
            onRetry: () => ref.invalidate(signupLeadsProvider(_filter)),
            data: (list) => list.isEmpty
                ? const EmptyState(
                    title: 'No leads',
                    message:
                        'New "Get started" submissions from the landing page '
                        'land here.',
                    icon: Icons.person_add_alt_outlined,
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                    itemCount: list.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final lead = list[i];
                      final title =
                          lead.company.isEmpty ? lead.name : lead.company;
                      final bits = [
                        if (lead.company.isNotEmpty) lead.name,
                        if (lead.phone.isNotEmpty) lead.phone,
                        if (lead.businessType.isNotEmpty) lead.businessType,
                        if (lead.createdAt != null)
                          Formatters.smartDate(lead.createdAt!),
                      ];
                      return ListTile(
                        dense: false,
                        contentPadding:
                            const EdgeInsets.symmetric(vertical: 2),
                        enabled: !_busy,
                        leading: CircleAvatar(
                          radius: 18,
                          backgroundColor: AppColors.cream100,
                          child: Text(
                            title.isEmpty
                                ? '?'
                                : title.characters.first.toUpperCase(),
                            style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: AppColors.charcoal700),
                          ),
                        ),
                        title: Row(
                          children: [
                            Flexible(
                              child: Text(title,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                            ),
                            const SizedBox(width: 8),
                            StatusChip(lead.status,
                                tone: _toneFor(lead.status)),
                          ],
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            bits.join(' · '),
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.mono(
                                size: 11.5, color: AppColors.charcoal500),
                          ),
                        ),
                        trailing: PopupMenuButton<String>(
                          tooltip: 'Lead actions',
                          enabled: !_busy,
                          icon: const Icon(Icons.more_vert_rounded,
                              size: 20, color: AppColors.charcoal500),
                          onSelected: (a) => switch (a) {
                            'convert' => _convert(lead),
                            'contacted' => _setStatus(lead, 'CONTACTED'),
                            'close' => _setStatus(lead, 'CLOSED'),
                            'reopen' => _setStatus(lead, 'NEW'),
                            _ => null,
                          },
                          itemBuilder: (_) => [
                            if (lead.status != 'CONVERTED')
                              const PopupMenuItem(
                                value: 'convert',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.add_business_rounded,
                                      size: 19),
                                  title: Text('Convert to store…'),
                                ),
                              ),
                            if (lead.status == 'NEW')
                              const PopupMenuItem(
                                value: 'contacted',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.call_outlined, size: 19),
                                  title: Text('Mark contacted'),
                                ),
                              ),
                            if (lead.status == 'CLOSED')
                              const PopupMenuItem(
                                value: 'reopen',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading:
                                      Icon(Icons.undo_rounded, size: 19),
                                  title: Text('Reopen'),
                                ),
                              )
                            else if (lead.status != 'CONVERTED')
                              const PopupMenuItem(
                                value: 'close',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.close_rounded,
                                      size: 19, color: AppColors.danger),
                                  title: Text('Close lead',
                                      style:
                                          TextStyle(color: AppColors.danger)),
                                ),
                              ),
                          ],
                        ),
                        onTap: _busy || lead.status == 'CONVERTED'
                            ? null
                            : () => _convert(lead),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}
