import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_config.dart';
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
import '../../auth/application/auth_controller.dart';
import '../data/sms_repository.dart';
import 'campaign_composer.dart';
import 'paystack_checkout_page.dart';

/// Index of the Wallet tab, which the composer sends people to when the wallet
/// cannot cover a send.
const int _kWalletTabIndex = 3;

class SmsPage extends ConsumerWidget {
  const SmsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // No Settings tab: the SMS switch and sender ID are gateway settings, not shop
    // settings (an unapproved sender id burns wallet credit on messages that are
    // accepted and never delivered), so they live in the System Console under
    // "SMS sending" and the server only accepts them from a SYSTEM_ADMIN.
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
          const SizedBox(height: 10),
          const _WhatsappCard(),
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

// ---------------- WhatsApp connection ----------------

/// Owner-facing WhatsApp channel card: connect the shop's own number (QR),
/// see connection status, and toggle whether order/transactional messages go over
/// WhatsApp instead of SMS. Hidden entirely when the platform hasn't enabled the
/// WhatsApp gateway. Provisioning the instance is a platform (System Console)
/// action, so an un-provisioned tenant is told to ask support.
class _WhatsappCard extends ConsumerStatefulWidget {
  const _WhatsappCard();

  @override
  ConsumerState<_WhatsappCard> createState() => _WhatsappCardState();
}

class _WhatsappCardState extends ConsumerState<_WhatsappCard> {
  bool _busy = false;

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _toggleTransactional(bool value) async {
    setState(() => _busy = true);
    try {
      await ref
          .read(smsRepositoryProvider)
          .updateWhatsappToggles(whatsappTransactionalEnabled: value);
      ref.invalidate(smsConfigProvider);
      _snack(value
          ? 'Order messages will now be sent over WhatsApp'
          : 'Order messages will be sent over SMS');
    } on ApiException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    setState(() => _busy = true);
    try {
      await ref.read(smsRepositoryProvider).whatsappLogout();
      ref.invalidate(smsConfigProvider);
    } on ApiException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _provision() async {
    setState(() => _busy = true);
    try {
      await ref.read(smsRepositoryProvider).provisionWhatsapp();
      ref.invalidate(smsConfigProvider);
      _snack('WhatsApp provisioned — connect a number to start sending');
    } on ApiException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connect() async {
    await showDialog<void>(
      context: context,
      builder: (_) => const _WhatsappQrDialog(),
    );
    ref.invalidate(smsConfigProvider);
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(smsConfigProvider);
    final isSysAdmin =
        ref.watch(authControllerProvider).valueOrNull?.user?.role ==
            UserRole.systemAdmin;
    return config.maybeWhen(
      orElse: () => const SizedBox.shrink(),
      data: (c) {
        // Only shops whose platform has the WhatsApp gateway configured see this.
        if (!c.whatsappPlatformEnabled) return const SizedBox.shrink();

        final connected = c.whatsappConnected;
        return AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.chat_rounded,
                      color: Color(0xFF25D366), size: 20),
                  const SizedBox(width: 8),
                  Text('WhatsApp', style: AppTypography.display(size: 16)),
                  const Spacer(),
                  StatusChip(
                    connected ? 'Connected' : 'Not connected',
                    tone: connected ? StatusTone.success : StatusTone.neutral,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (!c.whatsappProvisioned)
                if (isSysAdmin) ...[
                  const Text(
                    'Provision a WhatsApp instance for this store, then connect a '
                    'number below. (Uses one waapi instance — platform-billed.)',
                    style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed: _busy ? null : _provision,
                    icon: const Icon(Icons.add_link_rounded, size: 18),
                    label: const Text('Provision WhatsApp'),
                  ),
                ] else
                  const Text(
                    'WhatsApp isn\'t set up for your store yet. Ask support to '
                    'enable it, then connect your number here.',
                    style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
                  )
              else if (!connected) ...[
                const Text(
                  'Connect your WhatsApp number to send order confirmations and '
                  'campaigns over WhatsApp.',
                  style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: _busy ? null : _connect,
                  icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                  label: const Text('Connect number'),
                ),
              ] else ...[
                Text(
                  'Connected as ${c.whatsappConnectedNumber ?? 'your number'}.',
                  style: const TextStyle(
                      fontSize: 13, color: AppColors.charcoal500),
                ),
                const SizedBox(height: 6),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Send order messages via WhatsApp'),
                  subtitle: Text(
                    'Order confirmations, receipts and delivery updates go over '
                    'WhatsApp instead of SMS (GHS ${c.whatsappResellPrice.toStringAsFixed(2)}/message).',
                    style: const TextStyle(fontSize: 12),
                  ),
                  value: c.whatsappTransactionalEnabled,
                  onChanged: _busy ? null : _toggleTransactional,
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _busy ? null : _disconnect,
                    icon: const Icon(Icons.logout_rounded, size: 16),
                    label: const Text('Disconnect'),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Shows the pairing QR and polls the connection status every few seconds,
/// closing itself the moment the number connects.
class _WhatsappQrDialog extends ConsumerStatefulWidget {
  const _WhatsappQrDialog();

  @override
  ConsumerState<_WhatsappQrDialog> createState() => _WhatsappQrDialogState();
}

class _WhatsappQrDialogState extends ConsumerState<_WhatsappQrDialog> {
  WhatsappQr? _qr;
  String? _error;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _checkStatus());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final qr = await ref.read(smsRepositoryProvider).whatsappQr();
      if (!mounted) return;
      if (qr.connected) {
        Navigator.of(context).pop();
        return;
      }
      setState(() => _qr = qr);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _checkStatus() async {
    try {
      final s = await ref.read(smsRepositoryProvider).whatsappStatus();
      if (!mounted) return;
      if (s.connected) {
        Navigator.of(context).pop();
      }
    } catch (_) {
      // transient — keep polling
    }
  }

  /// Decode a data-URI / base64 QR image to bytes; null if it isn't an image.
  Uint8List? _decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    var data = raw;
    final marker = data.indexOf('base64,');
    if (marker != -1) data = data.substring(marker + 'base64,'.length);
    try {
      return base64Decode(data);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _decode(_qr?.qr);
    return AlertDialog(
      title: const Text('Connect WhatsApp'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Open WhatsApp on the shop\'s phone → Settings → Linked devices → '
            'Link a device, then scan this code.',
            style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 16),
          if (_error != null)
            Text(_error!, style: const TextStyle(color: AppColors.danger))
          else if (bytes != null)
            Image.memory(bytes, width: 240, height: 240)
          else
            const SizedBox(
              width: 240,
              height: 240,
              child: Center(child: CircularProgressIndicator()),
            ),
          const SizedBox(height: 12),
          const Text('Waiting for you to scan…',
              style: TextStyle(fontSize: 12, color: AppColors.charcoal500)),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
        TextButton(onPressed: _load, child: const Text('Refresh code')),
      ],
    );
  }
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
          itemBuilder: (context, i) {
            final c = page.items[i];
            return AppCard(
              onTap: () => context.push('/sms/campaigns/${c.id}/report'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Expanded(
                      child: Text(c.name,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                    StatusChip(c.status.label, tone: _tone(c.status)),
                    _actionsMenu(context, ref, c),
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
                      '${c.totalDelivered} delivered'
                      '${c.totalClicks > 0 ? ' · ${c.totalClicks} clicks' : ''}',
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
      DefaultTabController.of(context).animateTo(_kWalletTabIndex);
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

  /// Overflow menu on each campaign card: Duplicate (any campaign, into a fresh
  /// draft), Edit (drafts only) and Delete (any campaign that never went out).
  /// Duplicate is always available, so the menu shows on every card.
  Widget _actionsMenu(BuildContext context, WidgetRef ref, SmsCampaign c) {
    final canEdit = c.status == SmsCampaignStatus.draft;
    // Mirrors the server guard: only draft/scheduled/cancelled campaigns (which
    // own no sms_messages) can be deleted. Sent/sending ones keep their history.
    final canDelete = c.status == SmsCampaignStatus.draft ||
        c.status == SmsCampaignStatus.scheduled ||
        c.status == SmsCampaignStatus.cancelled;

    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_vert_rounded,
          size: 20, color: AppColors.charcoal500),
      tooltip: 'Campaign actions',
      onSelected: (v) {
        if (v == 'duplicate') _duplicate(context, ref, c);
        if (v == 'edit') _edit(context, ref, c);
        if (v == 'delete') _delete(context, ref, c);
      },
      itemBuilder: (_) => [
        if (canEdit)
          const PopupMenuItem(
            value: 'edit',
            child: Row(children: [
              Icon(Icons.edit_outlined, size: 18, color: AppColors.charcoal600),
              SizedBox(width: 10),
              Text('Edit'),
            ]),
          ),
        const PopupMenuItem(
          value: 'duplicate',
          child: Row(children: [
            Icon(Icons.content_copy_rounded,
                size: 18, color: AppColors.charcoal600),
            SizedBox(width: 10),
            Text('Duplicate'),
          ]),
        ),
        if (canDelete)
          const PopupMenuItem(
            value: 'delete',
            child: Row(children: [
              Icon(Icons.delete_outline_rounded,
                  size: 18, color: AppColors.danger),
              SizedBox(width: 10),
              Text('Delete', style: TextStyle(color: AppColors.danger)),
            ]),
          ),
      ],
    );
  }

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final outcome = await showCampaignComposer(context);
    if (!context.mounted) return;
    _applyOutcome(context, ref, outcome);
  }

  Future<void> _edit(BuildContext context, WidgetRef ref, SmsCampaign c) async {
    final outcome = await showCampaignComposer(context, campaign: c);
    if (!context.mounted) return;
    _applyOutcome(context, ref, outcome);
  }

  /// Refreshes the list after the composer closes — and, for a send, the wallet
  /// and dashboard too (a send debits the wallet, so those are now stale) — then
  /// bounces to the Wallet tab when the user chose to top up.
  void _applyOutcome(
      BuildContext context, WidgetRef ref, CampaignOutcome? outcome) {
    if (outcome == null) return;
    ref.invalidate(smsCampaignsProvider);
    if (outcome == CampaignOutcome.sent) {
      ref.invalidate(smsWalletProvider);
      ref.invalidate(smsWalletTxnsProvider);
      ref.invalidate(smsDashboardProvider);
    }
    if (outcome == CampaignOutcome.topUp) {
      DefaultTabController.of(context).animateTo(_kWalletTabIndex);
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, SmsCampaign c) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete campaign?'),
        content: Text(
          '“${c.name}” will be permanently deleted. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await ref.read(smsRepositoryProvider).deleteCampaign(c.id);
      ref.invalidate(smsCampaignsProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('“${c.name}” deleted.')),
        );
      }
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _duplicate(BuildContext context, WidgetRef ref, SmsCampaign c) async {
    try {
      final copy = await ref.read(smsRepositoryProvider).duplicateCampaign(c.id);
      ref.invalidate(smsCampaignsProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Duplicated as “${copy.name}” (draft).')),
        );
      }
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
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
          // Merge tags resolve per recipient, so the part count genuinely varies
          // across the audience — show the spread rather than one number that is
          // wrong for most of them.
          _row(
            'SMS parts',
            p.partsVary
                ? '${p.minPartsPerRecipient}–${p.maxPartsPerRecipient} each · '
                    '${Formatters.number(p.totalParts)} total'
                : '${p.maxPartsPerRecipient} each · '
                    '${Formatters.number(p.totalParts)} total',
          ),
          _row('Cost per part', Formatters.money(p.costPerSms)),
          const Divider(height: 20),
          _row('Total cost', Formatters.money(p.totalCost), bold: true),
          _row('Wallet balance', Formatters.money(p.walletBalance)),
          if (sufficient)
            _row('Left after sending', Formatters.money(p.balanceAfter)),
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

// ---------------- Templates ----------------

class _TemplatesTab extends ConsumerWidget {
  const _TemplatesTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final templates = ref.watch(smsTemplatesProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openEditor(context, ref),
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
                    if (!t.isSystem) ...[
                      IconButton(
                        icon: const Icon(Icons.edit_outlined,
                            size: 20, color: AppColors.charcoal500),
                        tooltip: 'Edit',
                        onPressed: () => _openEditor(context, ref, template: t),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline_rounded,
                            size: 20, color: AppColors.danger),
                        tooltip: 'Delete',
                        onPressed: () async {
                          await ref
                              .read(smsRepositoryProvider)
                              .deleteTemplate(t.id);
                          ref.invalidate(smsTemplatesProvider);
                        },
                      ),
                    ],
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

  /// Create a new template, or edit an existing one when [template] is given.
  /// Same dialog either way — it just starts pre-filled and saves via update.
  Future<void> _openEditor(BuildContext context, WidgetRef ref,
      {SmsTemplate? template}) async {
    final isEdit = template != null;
    final name = TextEditingController(text: template?.name ?? '');
    final content = TextEditingController(text: template?.content ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isEdit ? 'Edit template' : 'New template'),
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
    if (ok != true) return;
    final trimmedName = name.text.trim();
    final trimmedContent = content.text.trim();
    if (trimmedName.isEmpty || trimmedContent.isEmpty) return;
    try {
      final repo = ref.read(smsRepositoryProvider);
      if (template != null) {
        await repo.updateTemplate(template.id,
            name: trimmedName, content: trimmedContent);
      } else {
        await repo.createTemplate(name: trimmedName, content: trimmedContent);
      }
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
                            Row(
                              children: [
                                Flexible(
                                  child: Text(t.description ?? t.type,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w500)),
                                ),
                                // Paid for with Paystack test keys — real credit,
                                // no real money. Never let it read as revenue.
                                if (t.isTest) ...[
                                  const SizedBox(width: 6),
                                  const StatusChip('TEST',
                                      tone: StatusTone.warning),
                                ],
                              ],
                            ),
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
            // Top-ups always collect into the central GoFoodBase Paystack account.
            // When that account is holding TEST keys the checkout is a sandbox —
            // the credit is real and spendable, but no money changes hands. Say so
            // plainly rather than letting a "TEST" badge on Paystack's page be the
            // only clue.
            if (widget.config.paystackGatewayTestMode) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFBF1DD),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: AppColors.warning.withValues(alpha: 0.45)),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.science_outlined,
                        size: 18, color: AppColors.warning),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'TEST MODE — the GoFoodBase gateway is on Paystack test keys. '
                        'No real money is taken, and the credit you get is not paid for. '
                        'Use it to try the flow, not to buy real SMS.',
                        style: TextStyle(
                            fontSize: 12, color: AppColors.charcoal700),
                      ),
                    ),
                  ],
                ),
              ),
            ],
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
