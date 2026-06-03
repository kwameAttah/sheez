import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/enums.dart';
import '../../../models/sms.dart';
import '../data/sms_repository.dart';

class SmsPage extends ConsumerWidget {
  const SmsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        body: NestedScrollView(
          headerSliverBuilder: (_, __) => [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Text('SMS marketing',
                    style: AppTypography.display(size: 26)),
              ),
            ),
            const SliverToBoxAdapter(
              child: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelColor: AppColors.brand700,
                indicatorColor: AppColors.brand500,
                unselectedLabelColor: AppColors.charcoal500,
                tabs: [
                  Tab(text: 'Dashboard'),
                  Tab(text: 'Campaigns'),
                  Tab(text: 'Templates'),
                  Tab(text: 'Wallet'),
                ],
              ),
            ),
          ],
          body: const TabBarView(
            children: [
              _DashboardTab(),
              _CampaignsTab(),
              _TemplatesTab(),
              _WalletTab(),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------- Dashboard ----------------

class _DashboardTab extends ConsumerWidget {
  const _DashboardTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(smsDashboardProvider);
    return AsyncValueView<SmsDashboardStats>(
      value: stats,
      onRetry: () => ref.invalidate(smsDashboardProvider),
      data: (s) => ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Row(children: [
            _stat('Wallet', Formatters.money(s.walletBalance), AppColors.brand600),
            const SizedBox(width: 10),
            _stat('Sent today', s.messagesToday.toString(), AppColors.sage600),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            _stat('This month', s.messagesThisMonth.toString(), AppColors.info),
            const SizedBox(width: 10),
            _stat('Delivery rate',
                '${s.monthlyDeliveryRate.toStringAsFixed(0)}%', AppColors.brand500),
          ]),
          const SizedBox(height: 10),
          AppCard(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Spend this month'),
                MoneyText(s.monthlySpend, size: 18),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _stat(String label, String value, Color color) => Expanded(
        child: AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(value, style: AppTypography.display(size: 22, color: color)),
              Text(label,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500)),
            ],
          ),
        ),
      );
}

// ---------------- Campaigns ----------------

class _CampaignsTab extends ConsumerWidget {
  const _CampaignsTab();

  StatusTone _tone(SmsCampaignStatus s) => switch (s) {
        SmsCampaignStatus.completed => StatusTone.success,
        SmsCampaignStatus.sending => StatusTone.info,
        SmsCampaignStatus.scheduled => StatusTone.brand,
        SmsCampaignStatus.failed => StatusTone.danger,
        SmsCampaignStatus.cancelled => StatusTone.danger,
        SmsCampaignStatus.draft => StatusTone.neutral,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final campaigns = ref.watch(smsCampaignsProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _create(context, ref),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Campaign'),
      ),
      body: AsyncValueView<Paginated<SmsCampaign>>(
        value: campaigns,
        onRetry: () => ref.invalidate(smsCampaignsProvider),
        isEmpty: (d) => d.items.isEmpty,
        empty: const EmptyState(
          title: 'No campaigns',
          message: 'Create an SMS campaign to reach your customers.',
          icon: Icons.campaign_outlined,
        ),
        data: (page) => ListView.separated(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
          itemCount: page.items.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (_, i) {
            final c = page.items[i];
            return AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Expanded(
                      child: Text(c.name,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                    StatusChip(c.status.label, tone: _tone(c.status)),
                  ]),
                  const SizedBox(height: 6),
                  Text(c.message,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 13, color: AppColors.charcoal500)),
                  const SizedBox(height: 8),
                  Row(children: [
                    Text(
                      '${c.totalSent}/${c.totalRecipients} sent · '
                      '${c.totalDelivered} delivered',
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.charcoal400),
                    ),
                    const Spacer(),
                    if (c.status == SmsCampaignStatus.draft)
                      TextButton(
                        onPressed: () => _send(context, ref, c.id),
                        child: const Text('Send'),
                      ),
                    if (c.status == SmsCampaignStatus.scheduled ||
                        c.status == SmsCampaignStatus.sending)
                      TextButton(
                        style: TextButton.styleFrom(
                            foregroundColor: AppColors.danger),
                        onPressed: () => _cancel(context, ref, c.id),
                        child: const Text('Cancel'),
                      ),
                  ]),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _send(BuildContext context, WidgetRef ref, String id) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Send campaign?'),
        content: const Text('This will send SMS to all recipients and debit '
            'your wallet. Continue?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Send now')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(smsRepositoryProvider).sendCampaign(id);
      ref.invalidate(smsCampaignsProvider);
      ref.invalidate(smsWalletProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _cancel(BuildContext context, WidgetRef ref, String id) async {
    try {
      await ref.read(smsRepositoryProvider).cancelCampaign(id);
      ref.invalidate(smsCampaignsProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const _CampaignEditor(),
    );
  }
}

class _CampaignEditor extends ConsumerStatefulWidget {
  const _CampaignEditor();

  @override
  ConsumerState<_CampaignEditor> createState() => _CampaignEditorState();
}

class _CampaignEditorState extends ConsumerState<_CampaignEditor> {
  final _name = TextEditingController();
  final _message = TextEditingController();
  final Set<String> _segmentIds = {};
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _message.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty || _message.text.trim().isEmpty) {
      setState(() => _error = 'Name and message are required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(smsRepositoryProvider).createCampaign(
            name: _name.text.trim(),
            message: _message.text.trim(),
            segmentIds: _segmentIds.toList(),
          );
      ref.invalidate(smsCampaignsProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final segments = ref.watch(smsSegmentsProvider);
    final chars = _message.text.length;
    return Padding(
      padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('New campaign', style: AppTypography.display(size: 22)),
            const SizedBox(height: 16),
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
              const SizedBox(height: 12),
            ],
            TextField(
                controller: _name,
                decoration:
                    const InputDecoration(labelText: 'Campaign name')),
            const SizedBox(height: 14),
            TextField(
              controller: _message,
              maxLines: 4,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Message',
                helperText:
                    '$chars chars · ~${(chars / 160).ceil().clamp(1, 99)} SMS part(s)',
              ),
            ),
            const SizedBox(height: 14),
            Text('Audience segments',
                style: AppTypography.display(size: 15)),
            const SizedBox(height: 8),
            segments.maybeWhen(
              data: (list) => Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final seg in list)
                    FilterChip(
                      label: Text('${seg.name} (${seg.customerCount})'),
                      selected: _segmentIds.contains(seg.id),
                      onSelected: (sel) => setState(() {
                        if (sel) {
                          _segmentIds.add(seg.id);
                        } else {
                          _segmentIds.remove(seg.id);
                        }
                      }),
                    ),
                ],
              ),
              orElse: () => const SkeletonField(),
            ),
            const SizedBox(height: 20),
            SizedBox(
              height: 50,
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: _saving
                    ? const SizedBox(
                        height: 22,
                        width: 22,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.4, color: Colors.white))
                    : const Text('Create draft'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------- Templates ----------------

class _TemplatesTab extends ConsumerWidget {
  const _TemplatesTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final templates = ref.watch(smsTemplatesProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _create(context, ref),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Template'),
      ),
      body: AsyncValueView<List<SmsTemplate>>(
        value: templates,
        onRetry: () => ref.invalidate(smsTemplatesProvider),
        isEmpty: (d) => d.isEmpty,
        empty: const EmptyState(
          title: 'No templates',
          message: 'Save reusable message templates.',
          icon: Icons.sticky_note_2_outlined,
        ),
        data: (items) => ListView.separated(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
          itemCount: items.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (_, i) {
            final t = items[i];
            return AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Expanded(
                      child: Text(t.name,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                    StatusChip(t.type.label, tone: StatusTone.neutral),
                    if (!t.isSystem)
                      IconButton(
                        icon: const Icon(Icons.delete_outline_rounded,
                            size: 20, color: AppColors.danger),
                        onPressed: () async {
                          await ref
                              .read(smsRepositoryProvider)
                              .deleteTemplate(t.id);
                          ref.invalidate(smsTemplatesProvider);
                        },
                      ),
                  ]),
                  const SizedBox(height: 4),
                  Text(t.content,
                      style: const TextStyle(
                          fontSize: 13, color: AppColors.charcoal500)),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final name = TextEditingController();
    final content = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New template'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'Name')),
              const SizedBox(height: 10),
              TextField(
                  controller: content,
                  maxLines: 4,
                  decoration: const InputDecoration(labelText: 'Message')),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save')),
        ],
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    try {
      await ref.read(smsRepositoryProvider).createTemplate(
          name: name.text.trim(), content: content.text.trim());
      ref.invalidate(smsTemplatesProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

// ---------------- Wallet ----------------

class _WalletTab extends ConsumerWidget {
  const _WalletTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wallet = ref.watch(smsWalletProvider);
    final txns = ref.watch(smsWalletTxnsProvider);
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        AsyncValueView<SmsWallet>(
          value: wallet,
          onRetry: () => ref.invalidate(smsWalletProvider),
          loading: const SizedBox(height: 120, child: SkeletonLines(lines: 2)),
          data: (w) => Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                  colors: [AppColors.sage500, AppColors.sage700]),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('SMS wallet balance',
                    style: TextStyle(color: Colors.white70)),
                const SizedBox(height: 4),
                Text(Formatters.money(w.balance),
                    style:
                        AppTypography.display(size: 32, color: Colors.white)),
                const SizedBox(height: 4),
                Text('~${w.estimatedMessagesRemaining} messages remaining',
                    style: const TextStyle(color: Colors.white70)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        const Text('Top up via Paystack in the web app.',
            style: TextStyle(fontSize: 12, color: AppColors.charcoal400)),
        const SizedBox(height: 20),
        Text('Recent transactions', style: AppTypography.display(size: 18)),
        const SizedBox(height: 10),
        AsyncValueView<Paginated<SmsWalletTransaction>>(
          value: txns,
          onRetry: () => ref.invalidate(smsWalletTxnsProvider),
          isEmpty: (d) => d.items.isEmpty,
          empty: const EmptyState(title: 'No transactions yet'),
          data: (page) => Column(
            children: [
              for (final t in page.items)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(t.description ?? t.type,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w500)),
                            Text(Formatters.smartDate(t.createdAt),
                                style: const TextStyle(
                                    fontSize: 12,
                                    color: AppColors.charcoal500)),
                          ],
                        ),
                      ),
                      MoneyText(t.amount,
                          size: 14,
                          color: t.amount >= 0
                              ? AppColors.sage600
                              : AppColors.danger),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
