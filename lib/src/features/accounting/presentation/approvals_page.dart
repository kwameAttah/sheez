import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/accounting.dart';
import '../../auth/application/auth_controller.dart';
import '../../roles/data/roles_repository.dart';
import '../data/accounting_repository.dart';
import 'accounting_widgets.dart';
import 'journals_page.dart';

/// Accounting → Approvals: the four-eyes queue. Manual journals over the
/// threshold and till differences over the tolerance wait here and move no
/// balance until approved. A rejection needs a comment.
class ApprovalsPage extends ConsumerStatefulWidget {
  const ApprovalsPage({super.key});

  @override
  ConsumerState<ApprovalsPage> createState() => _ApprovalsPageState();
}

class _ApprovalsPageState extends ConsumerState<ApprovalsPage> {
  final _busy = <String>{};

  Future<void> _run(String id, Future<void> Function() fn, String done) async {
    setState(() => _busy.add(id));
    try {
      await fn();
      invalidateLedger(ref);
      if (mounted) showAccountingMessage(context, done);
    } catch (e) {
      if (mounted) showAccountingError(context, e);
    } finally {
      if (mounted) setState(() => _busy.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionsProvider);
    final me = ref.watch(authControllerProvider).valueOrNull?.user?.id;
    final repo = ref.read(accountingRepositoryProvider);
    final canApprove = perms.can('accounting.approve');
    return AccountingPage(
      title: 'Approvals',
      subtitle: canApprove
          ? 'Entries waiting for a second person. Nothing here is in the books yet.'
          : 'Entries waiting for someone with approval rights.',
      child: AsyncValueView<List<Journal>>(
        value: ref.watch(ledgerApprovalsProvider),
        onRetry: () => ref.invalidate(ledgerApprovalsProvider),
        isEmpty: (l) => l.isEmpty,
        empty: const EmptyState(
          title: 'Nothing waiting',
          message: 'Large manual journals and till differences over the tolerance appear here.',
          icon: Icons.how_to_reg_outlined,
        ),
        data: (list) => ListView.separated(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          itemCount: list.length,
          separatorBuilder: (_, __) => const SizedBox(height: 10),
          itemBuilder: (_, i) {
            final j = list[i];
            final mine = j.createdById == me;
            final busy = _busy.contains(j.id);
            return Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          j.memo,
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                        ),
                      ),
                      CentsText(j.totalCents, size: 18, weight: FontWeight.w700),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${j.number} · ${journalSourceLabel(j.source)} · ${niceDate(j.date)} · raised by ${j.createdByName}'
                    '${j.createdAt != null ? ', ${Formatters.smartDate(j.createdAt!)}' : ''}',
                    style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                  ),
                  if (j.reason != null && j.reason!.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text('Reason: ${j.reason}'),
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      TextButton(
                        onPressed: () => showJournalSheet(context, j.id),
                        child: const Text('See lines'),
                      ),
                      if (canApprove) ...[
                        OutlinedButton(
                          onPressed: busy
                              ? null
                              : () async {
                                  final c = await askForText(
                                    context,
                                    title: 'Reject ${j.number}',
                                    label: 'Why is it being rejected?',
                                    confirm: 'Reject',
                                  );
                                  if (c != null) {
                                    await _run(j.id, () => repo.reject(j.id, c), 'Rejected.');
                                  }
                                },
                          child: const Text('Reject'),
                        ),
                        FilledButton(
                          onPressed: busy
                              ? null
                              : () => _run(j.id, () => repo.approve(j.id), 'Approved and posted.'),
                          child: Text(mine ? 'Approve (you raised this)' : 'Approve'),
                        ),
                      ],
                    ],
                  ),
                  if (canApprove && mine)
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: Text(
                        'Someone else must approve your own entries, unless nobody else in the business can approve.',
                        style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
