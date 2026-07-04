import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/sms_parts.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/enums.dart';
import '../../../models/sms.dart';
import '../../auth/application/auth_controller.dart';
import '../data/sms_repository.dart';
import 'paystack_checkout_page.dart';

class SmsPage extends ConsumerWidget {
  const SmsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DefaultTabController(
      length: 5,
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
                  Tab(text: 'Settings'),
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
              _SettingsTab(),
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
                    if (c.status == SmsCampaignStatus.draft) ...[
                      TextButton(
                        onPressed: () => _schedule(context, ref, c.id),
                        child: const Text('Schedule'),
                      ),
                      TextButton(
                        onPressed: () => _send(context, ref, c.id),
                        child: const Text('Send'),
                      ),
                    ],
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
    // Fetch the authoritative cost preview first (brief blocking spinner), then
    // show a confirmation that lists recipients, parts, total cost and wallet
    // balance — blocking the send when the balance is short.
    final preview = await showDialog<SmsCostPreview>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _CostPreviewLoader(campaignId: id),
    );
    if (preview == null) return; // dismissed or failed (loader showed the error)
    if (!context.mounted) return;

    final action = await showDialog<_SendDecision>(
      context: context,
      builder: (ctx) => _SendConfirmDialog(preview: preview),
    );
    if (action == null || !context.mounted) return;

    if (action == _SendDecision.topUp) {
      // Jump to the Wallet tab (index 3) so the user can top up, then bail.
      DefaultTabController.of(context).animateTo(3);
      return;
    }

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

  Future<void> _schedule(BuildContext context, WidgetRef ref, String id) async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: now.add(const Duration(hours: 1)),
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
    );
    if (date == null || !context.mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(now.add(const Duration(hours: 1))),
    );
    if (time == null) return;
    final when =
        DateTime(date.year, date.month, date.day, time.hour, time.minute);
    if (!when.isAfter(DateTime.now())) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Pick a time in the future.')),
        );
      }
      return;
    }
    try {
      await ref.read(smsRepositoryProvider).scheduleCampaign(id, when);
      ref.invalidate(smsCampaignsProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Scheduled for ${Formatters.dateTime(when)}.')),
        );
      }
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

/// What the user chose in the send-confirmation dialog.
enum _SendDecision { send, topUp }

/// Fetches the cost preview for a campaign, showing a small loading dialog while
/// it resolves. Pops itself with the [SmsCostPreview] on success, or with
/// `null` on cancel / error (surfacing the API error in a SnackBar first).
class _CostPreviewLoader extends ConsumerStatefulWidget {
  const _CostPreviewLoader({required this.campaignId});

  final String campaignId;

  @override
  ConsumerState<_CostPreviewLoader> createState() => _CostPreviewLoaderState();
}

class _CostPreviewLoaderState extends ConsumerState<_CostPreviewLoader> {
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final preview =
          await ref.read(smsRepositoryProvider).costPreview(widget.campaignId);
      if (mounted) Navigator.of(context).pop(preview);
    } on ApiException catch (e) {
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return const AlertDialog(
      content: Row(
        children: [
          SizedBox(
            height: 22,
            width: 22,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          ),
          SizedBox(width: 16),
          Expanded(child: Text('Calculating cost…')),
        ],
      ),
    );
  }
}

/// Confirmation dialog showing the authoritative send cost vs the wallet
/// balance. When the balance is short, the primary action becomes "Top up".
class _SendConfirmDialog extends StatelessWidget {
  const _SendConfirmDialog({required this.preview});

  final SmsCostPreview preview;

  @override
  Widget build(BuildContext context) {
    final p = preview;
    final sufficient = p.hasSufficientBalance;
    return AlertDialog(
      title: const Text('Send campaign?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _row('Recipients', Formatters.number(p.recipientCount)),
          _row('Parts / recipient',
              '${p.estimatedPartsPerRecipient} (${p.encoding})'),
          _row('Cost / recipient', Formatters.money(p.costPerRecipient)),
          const Divider(height: 20),
          _row('Total cost', Formatters.money(p.totalCost), bold: true),
          _row('Wallet balance', Formatters.money(p.walletBalance)),
          if (!sufficient) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFF8E3E3),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  const Icon(Icons.error_outline_rounded,
                      size: 18, color: AppColors.danger),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Insufficient balance — top up '
                      '${Formatters.money(p.deficit)} to send.',
                      style: const TextStyle(
                          fontSize: 12.5, color: AppColors.charcoal700),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        if (sufficient)
          FilledButton(
            onPressed: () => Navigator.pop(context, _SendDecision.send),
            child: const Text('Send now'),
          )
        else
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, _SendDecision.topUp),
            icon: const Icon(Icons.add_card_rounded, size: 18),
            label: const Text('Top up'),
          ),
      ],
    );
  }

  Widget _row(String label, String value, {bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label,
                style: const TextStyle(
                    fontSize: 13, color: AppColors.charcoal500)),
            Text(
              value,
              style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: bold ? FontWeight.w700 : FontWeight.w500),
            ),
          ],
        ),
      );
}

/// Leading icon for an audience chip, keyed off the segment's `type`.
IconData _segmentTypeIcon(String type) => switch (type) {
      'GROUP_BASED' => Icons.folder_outlined,
      'TIER_BASED' => Icons.workspace_premium_outlined,
      'ALL' => Icons.groups_outlined,
      'RULE_BASED' => Icons.filter_alt_outlined,
      'MANUAL' => Icons.touch_app_outlined,
      _ => Icons.people_outline,
    };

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

  /// Opens a picker of saved templates and inserts the chosen one's content
  /// into the message field (replacing the current text).
  Future<void> _pickTemplate() async {
    final async = ref.read(smsTemplatesProvider);
    final templates = async.valueOrNull;
    if (templates == null || templates.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No saved templates yet.')),
      );
      return;
    }
    final chosen = await showModalBottomSheet<SmsTemplate>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
              child: Text('Use a template',
                  style: AppTypography.display(size: 18)),
            ),
            for (final t in templates)
              ListTile(
                title: Text(t.name,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(t.content,
                    maxLines: 2, overflow: TextOverflow.ellipsis),
                onTap: () => Navigator.pop(ctx, t),
              ),
          ],
        ),
      ),
    );
    if (chosen == null) return;
    setState(() {
      _message.text = chosen.content;
      _message.selection = TextSelection.collapsed(
          offset: _message.text.length);
    });
  }

  @override
  Widget build(BuildContext context) {
    final segments = ref.watch(smsSegmentsProvider);
    final parts = calculateSmsParts(_message.text);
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
            Row(
              children: [
                Text('Message', style: AppTypography.display(size: 15)),
                const Spacer(),
                TextButton.icon(
                  onPressed: _pickTemplate,
                  icon: const Icon(Icons.sticky_note_2_outlined, size: 18),
                  label: const Text('Use template'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            TextField(
              controller: _message,
              maxLines: 4,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'Type your message…',
                helperText: parts.parts == 0
                    ? '0 chars'
                    : '${parts.charCount} chars · ${parts.parts} SMS '
                        'part(s) · ${parts.encoding}',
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
                      avatar: Icon(_segmentTypeIcon(seg.type), size: 16),
                      tooltip: seg.typeLabel,
                      label: Text(
                          '${seg.name} · ${seg.typeLabel} (${seg.customerCount})'),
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
        const SizedBox(height: 12),
        ref.watch(smsConfigProvider).maybeWhen(
          data: (cfg) => _TopUpSection(config: cfg),
          orElse: () => const SizedBox.shrink(),
        ),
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

/// The wallet's top-up entry point: a Paystack "Top up" button, or an inline
/// notice when the platform has the payment gateway switched off.
class _TopUpSection extends StatelessWidget {
  const _TopUpSection({required this.config});

  final SmsConfig config;

  @override
  Widget build(BuildContext context) {
    if (!config.canTopUp) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFFBF1DD),
          borderRadius: BorderRadius.circular(12),
        ),
        child: const Row(
          children: [
            Icon(Icons.info_outline_rounded,
                size: 18, color: AppColors.warning),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Online top-up is unavailable — the payment gateway is '
                'currently disabled by the platform.',
                style: TextStyle(fontSize: 12, color: AppColors.charcoal600),
              ),
            ),
          ],
        ),
      );
    }
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: () => showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.white,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          builder: (_) => _TopUpSheet(config: config),
        ),
        icon: const Icon(Icons.add_card_rounded),
        label: const Text('Top up wallet'),
      ),
    );
  }
}

/// Amount + email entry that initialises a Paystack top-up, runs the hosted
/// checkout (in-app WebView on mobile, browser tab on web), then verifies the
/// payment and refreshes the wallet. The server webhook is the backstop, so a
/// missed verify still reconciles on the next wallet refresh.
class _TopUpSheet extends ConsumerStatefulWidget {
  const _TopUpSheet({required this.config});

  final SmsConfig config;

  @override
  ConsumerState<_TopUpSheet> createState() => _TopUpSheetState();
}

class _TopUpSheetState extends ConsumerState<_TopUpSheet> {
  final _amount = TextEditingController();
  final _email = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _pendingReference; // web: checkout opened in a tab, awaiting verify

  @override
  void initState() {
    super.initState();
    _email.text =
        ref.read(authControllerProvider).valueOrNull?.user?.email ?? '';
  }

  @override
  void dispose() {
    _amount.dispose();
    _email.dispose();
    super.dispose();
  }

  double? get _parsedAmount => double.tryParse(_amount.text.trim());

  Future<void> _pay() async {
    final amount = _parsedAmount;
    final email = _email.text.trim();
    final min = widget.config.minTopUpAmount;
    if (amount == null || amount < min) {
      setState(() =>
          _error = 'Enter an amount of at least ${Formatters.money(min)}.');
      return;
    }
    if (!email.contains('@')) {
      setState(() => _error = 'Enter a valid email for the Paystack receipt.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final callbackUrl = '${AppConfig.publicSiteBaseUrl}/sms/wallet';
    try {
      final init = await ref.read(smsRepositoryProvider).topUp(
            amount: amount,
            email: email,
            callbackUrl: callbackUrl,
          );
      if (!mounted) return;
      if (kIsWeb) {
        final ok = await launchUrl(Uri.parse(init.authorizationUrl),
            webOnlyWindowName: '_blank');
        if (!mounted) return;
        setState(() {
          _busy = false;
          if (ok) {
            _pendingReference = init.reference;
          } else {
            _error = 'Could not open the Paystack checkout.';
          }
        });
      } else {
        final paid = await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => PaystackCheckoutPage(
              authorizationUrl: init.authorizationUrl,
              callbackUrl: callbackUrl,
            ),
          ),
        );
        if (!mounted) return;
        if (paid == true) {
          await _verify(init.reference);
        } else {
          setState(() => _busy = false);
        }
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _busy = false;
        });
      }
    }
  }

  Future<void> _verify(String reference) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final message =
          await ref.read(smsRepositoryProvider).verifyTopUp(reference);
      ref.invalidate(smsWalletProvider);
      ref.invalidate(smsWalletTxnsProvider);
      ref.invalidate(smsDashboardProvider);
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final min = widget.config.minTopUpAmount;
    final amount = _parsedAmount;
    final awaitingVerify = _pendingReference != null;
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Top up SMS wallet', style: AppTypography.display(size: 22)),
            const SizedBox(height: 4),
            Text(
              'Pay with Paystack (mobile money or card). '
              'Minimum ${Formatters.money(min)}.',
              style:
                  const TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 16),
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _amount,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              enabled: !_busy && !awaitingVerify,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Amount (GHS)',
                prefixIcon: Icon(Icons.payments_outlined),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              enabled: !_busy && !awaitingVerify,
              decoration: const InputDecoration(
                labelText: 'Email (for Paystack receipt)',
                prefixIcon: Icon(Icons.email_outlined),
              ),
            ),
            const SizedBox(height: 20),
            if (awaitingVerify) ...[
              const Text(
                'Complete the payment in the Paystack tab, then tap Verify.',
                style:
                    TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
              ),
              const SizedBox(height: 10),
              SizedBox(
                height: 50,
                child: FilledButton.icon(
                  onPressed: _busy ? null : () => _verify(_pendingReference!),
                  icon: _busy
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(
                              strokeWidth: 2.4, color: Colors.white))
                      : const Icon(Icons.check_rounded),
                  label: const Text('Verify payment'),
                ),
              ),
            ] else
              SizedBox(
                height: 50,
                child: FilledButton(
                  onPressed: _busy ? null : _pay,
                  child: _busy
                      ? const SizedBox(
                          height: 22,
                          width: 22,
                          child: CircularProgressIndicator(
                              strokeWidth: 2.4, color: Colors.white))
                      : Text(amount != null
                          ? 'Pay ${Formatters.money(amount)}'
                          : 'Pay'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ---------------- Settings ----------------

class _SettingsTab extends ConsumerWidget {
  const _SettingsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final config = ref.watch(smsConfigProvider);
    return config.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, __) => ErrorState(
        message: 'Could not load SMS settings',
        onRetry: () => ref.invalidate(smsConfigProvider),
      ),
      data: (c) => _SettingsEditor(config: c),
    );
  }
}

class _SettingsEditor extends ConsumerStatefulWidget {
  const _SettingsEditor({required this.config});
  final SmsConfig config;

  @override
  ConsumerState<_SettingsEditor> createState() => _SettingsEditorState();
}

class _SettingsEditorState extends ConsumerState<_SettingsEditor> {
  late bool _enabled = widget.config.tenantSmsEnabled;
  late final TextEditingController _senderId =
      TextEditingController(text: widget.config.tenantSenderId ?? '');
  final TextEditingController _clientId = TextEditingController();
  final TextEditingController _clientSecret = TextEditingController();
  bool _obscure = true;
  bool _saving = false;

  @override
  void dispose() {
    _senderId.dispose();
    _clientId.dispose();
    _clientSecret.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final repo = ref.read(smsRepositoryProvider);
      final sender = _senderId.text.trim();
      final enabledChanged = _enabled != widget.config.tenantSmsEnabled;
      final senderChanged = sender != (widget.config.tenantSenderId ?? '');
      if (enabledChanged || senderChanged) {
        await repo.updateSmsConfig(
          isEnabled: enabledChanged ? _enabled : null,
          hubtelSenderId: senderChanged ? sender : null,
        );
      }
      final cid = _clientId.text.trim();
      final csec = _clientSecret.text.trim();
      if (cid.isNotEmpty || csec.isNotEmpty) {
        await repo.updateHubtelKeys(
          clientId: cid.isNotEmpty ? cid : null,
          clientSecret: csec.isNotEmpty ? csec : null,
        );
      }
      ref.invalidate(smsConfigProvider);
      _clientId.clear();
      _clientSecret.clear();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('SMS settings saved')),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message), backgroundColor: AppColors.danger),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.config;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
      children: [
        Text('SMS sending', style: AppTypography.display(size: 18)),
        const SizedBox(height: 4),
        const Text(
          'Turn SMS on for this store. Campaigns and order alerts only send when '
          'this is on.',
          style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 12),
        AppCard(
          child: SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Enable SMS for this store'),
            subtitle: Text(
              c.platformSmsEnabled
                  ? 'Off by default. Turn on once your sender ID and credits are ready.'
                  : 'The platform SMS gateway is currently off — sending stays '
                      'disabled until the operator enables it.',
              style: const TextStyle(fontSize: 12),
            ),
            value: _enabled,
            activeThumbColor: AppColors.brand500,
            onChanged: (v) => setState(() => _enabled = v),
          ),
        ),
        const SizedBox(height: 24),
        Text('Sender ID', style: AppTypography.display(size: 18)),
        const SizedBox(height: 4),
        const Text(
          'The name recipients see as the SMS sender (max 11 characters). It must '
          'be approved on the SMS gateway. Leave blank to use the platform default.',
          style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 12),
        AppCard(
          child: TextField(
            controller: _senderId,
            maxLength: 11,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              isDense: true,
              hintText: c.hubtelSenderId ?? 'e.g. MyStore',
              counterText: '',
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
        ),
        const SizedBox(height: 24),
        Text('Hubtel account', style: AppTypography.display(size: 18)),
        const SizedBox(height: 4),
        const Text(
          'Send through your own Hubtel account instead of the platform gateway. '
          'Enter both keys to switch; leave blank to keep using the platform '
          'gateway. Stored encrypted and never shown again.',
          style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 12),
        _statusChip(c),
        const SizedBox(height: 12),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _field(
                controller: _clientId,
                label: 'Client ID',
                hint: 'Hubtel Client ID',
              ),
              const SizedBox(height: 14),
              _field(
                controller: _clientSecret,
                label: 'Client Secret',
                hint: 'Hubtel Client Secret',
                obscure: _obscure,
                trailing: IconButton(
                  icon: Icon(_obscure
                      ? Icons.visibility_rounded
                      : Icons.visibility_off_rounded),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Leave both blank to keep your saved credentials.',
                style:
                    TextStyle(fontSize: 11.5, color: AppColors.charcoal400),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        SizedBox(
          height: 50,
          child: FilledButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
                  )
                : const Text('Save changes'),
          ),
        ),
      ],
    );
  }

  Widget _statusChip(SmsConfig c) {
    final own = c.tenantHasHubtelCredentials;
    final ready = c.hasHubtelCredentials;
    final color = ready
        ? (own ? AppColors.success : AppColors.charcoal500)
        : AppColors.danger;
    final label = !ready
        ? 'No Hubtel credentials configured yet'
        : own
            ? 'Using your own Hubtel account'
                '${c.hubtelClientId != null ? ' (${c.hubtelClientId})' : ''}'
            : 'Using the platform gateway account';
    final icon = ready
        ? (own ? Icons.verified_rounded : Icons.cloud_done_rounded)
        : Icons.error_outline_rounded;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(label,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: color)),
          ),
        ],
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required String hint,
    bool obscure = false,
    Widget? trailing,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal700)),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          obscureText: obscure,
          autocorrect: false,
          enableSuggestions: false,
          style: AppTypography.mono(size: 13),
          decoration: InputDecoration(
            isDense: true,
            hintText: hint,
            suffixIcon: trailing,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
      ],
    );
  }
}
