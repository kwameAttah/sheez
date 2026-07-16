import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../core/widgets/stat_card.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/enums.dart';
import '../../../models/sms.dart';
import '../data/sms_repository.dart';

/// Per-campaign report: delivery KPIs, a per-recipient message list, and — when
/// the message carried links — a link-click breakdown (total + country + device).
class CampaignReportPage extends ConsumerWidget {
  const CampaignReportPage({super.key, required this.campaignId});

  final String campaignId;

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
    final campaign = ref.watch(smsCampaignProvider(campaignId));
    return Scaffold(
      appBar: AppBar(title: const Text('Campaign report')),
      body: AsyncValueView<SmsCampaign>(
        value: campaign,
        onRetry: () => ref.invalidate(smsCampaignProvider(campaignId)),
        data: (c) => RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(smsCampaignProvider(campaignId));
            ref.invalidate(smsCampaignMessagesProvider(campaignId));
            ref.invalidate(smsCampaignClicksProvider(campaignId));
          },
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(c.name, style: AppTypography.display(size: 22)),
                  ),
                  const SizedBox(width: 8),
                  StatusChip(c.status.label, tone: _tone(c.status)),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                c.message,
                style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
              ),
              const SizedBox(height: 16),
              _KpiGrid(campaign: c),
              const SizedBox(height: 12),
              _RefreshDeliveryButton(campaignId: campaignId),
              const SizedBox(height: 20),
              _ClicksSection(campaignId: campaignId, totalClicks: c.totalClicks),
              const SizedBox(height: 20),
              _RecipientsSection(campaignId: campaignId),
            ],
          ),
        ),
      ),
    );
  }
}

/// Responsive grid of delivery KPIs.
class _KpiGrid extends StatelessWidget {
  const _KpiGrid({required this.campaign});
  final SmsCampaign campaign;

  @override
  Widget build(BuildContext context) {
    final c = campaign;
    final deliveryRate =
        c.totalSent > 0 ? (c.totalDelivered / c.totalSent * 100) : 0.0;
    final cost = c.actualCost > 0 ? c.actualCost : c.estimatedCost;

    final cards = <Widget>[
      StatCard(
        label: 'Recipients',
        value: Formatters.number(c.totalRecipients),
        icon: Icons.group_outlined,
        tone: AppColors.brand600,
      ),
      StatCard(
        label: 'Sent',
        value: Formatters.number(c.totalSent),
        icon: Icons.send_rounded,
        tone: AppColors.info,
      ),
      StatCard(
        label: 'Delivered',
        value: Formatters.number(c.totalDelivered),
        icon: Icons.check_circle_outline_rounded,
        tone: AppColors.sage600,
      ),
      StatCard(
        label: 'Failed',
        value: Formatters.number(c.totalFailed),
        icon: Icons.error_outline_rounded,
        tone: AppColors.danger,
      ),
      StatCard(
        label: 'Delivery rate',
        value: '${deliveryRate.toStringAsFixed(0)}%',
        icon: Icons.insights_rounded,
        tone: AppColors.brand500,
      ),
      StatCard(
        label: 'Total cost',
        value: Formatters.money(cost),
        icon: Icons.account_balance_wallet_outlined,
        tone: AppColors.charcoal700,
      ),
    ];

    return LayoutBuilder(
      builder: (context, cons) {
        final cols = cons.maxWidth > 640 ? 3 : 2;
        const gap = 12.0;
        final cardW = (cons.maxWidth - gap * (cols - 1)) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final card in cards) SizedBox(width: cardW, child: card),
          ],
        );
      },
    );
  }
}

/// On-demand Hubtel delivery poll. Delivery receipts also arrive automatically via
/// webhook; this gives an immediate refresh (and explains a `0 delivered` campaign).
class _RefreshDeliveryButton extends ConsumerStatefulWidget {
  const _RefreshDeliveryButton({required this.campaignId});
  final String campaignId;

  @override
  ConsumerState<_RefreshDeliveryButton> createState() =>
      _RefreshDeliveryButtonState();
}

class _RefreshDeliveryButtonState
    extends ConsumerState<_RefreshDeliveryButton> {
  bool _busy = false;

  Future<void> _run() async {
    setState(() => _busy = true);
    try {
      final res =
          await ref.read(smsRepositoryProvider).checkDelivery(widget.campaignId);
      ref.invalidate(smsCampaignProvider(widget.campaignId));
      ref.invalidate(smsCampaignMessagesProvider(widget.campaignId));
      if (mounted) {
        final delivered = (res['delivered'] as num?)?.toInt() ?? 0;
        final failed = (res['failed'] as num?)?.toInt() ?? 0;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Delivery checked · $delivered newly delivered, $failed failed.',
            ),
          ),
        );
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
    return Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton.icon(
        onPressed: _busy ? null : _run,
        icon: _busy
            ? const SizedBox(
                height: 16,
                width: 16,
                child: CircularProgressIndicator(strokeWidth: 2.2),
              )
            : const Icon(Icons.refresh_rounded, size: 18),
        label: const Text('Refresh delivery'),
      ),
    );
  }
}

/// Link-click breakdown for the campaign. Hidden entirely when the campaign had
/// no tracked links (older sends, or a link-free message).
class _ClicksSection extends ConsumerWidget {
  const _ClicksSection({required this.campaignId, required this.totalClicks});
  final String campaignId;
  final int totalClicks;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clicks = ref.watch(smsCampaignClicksProvider(campaignId));
    return clicks.when(
      loading: () => const AppCard(child: SkeletonLines(lines: 3)),
      error: (_, __) => const SizedBox.shrink(),
      data: (r) {
        if (!r.hasLinks) {
          return const AppCard(
            child: Row(
              children: [
                Icon(Icons.link_off_rounded,
                    size: 18, color: AppColors.charcoal400),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'No links were tracked in this campaign.',
                    style:
                        TextStyle(fontSize: 13, color: AppColors.charcoal500),
                  ),
                ),
              ],
            ),
          );
        }
        return AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.ads_click_rounded,
                      size: 18, color: AppColors.brand600),
                  const SizedBox(width: 8),
                  Text('Link clicks', style: AppTypography.display(size: 16)),
                  const Spacer(),
                  Text(
                    '${Formatters.number(r.totalClicks)} clicks · '
                    '${Formatters.number(r.uniqueClicks)} unique',
                    style: const TextStyle(
                        fontSize: 12.5, color: AppColors.charcoal500),
                  ),
                ],
              ),
              if (r.totalClicks == 0) ...[
                const SizedBox(height: 10),
                const Text(
                  'No clicks yet.',
                  style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
                ),
              ] else ...[
                if (r.byCountry.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  _subhead('By country'),
                  for (final b in r.byCountry)
                    _countRow(b.label, b.count, r.totalClicks),
                ],
                if (r.byDevice.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  _subhead('By device'),
                  for (final b in r.byDevice)
                    _countRow(_deviceLabel(b.label), b.count, r.totalClicks),
                ],
              ],
              if (r.byLink.length > 1) ...[
                const SizedBox(height: 14),
                _subhead('By link'),
                for (final l in r.byLink) _linkRow(l),
              ],
            ],
          ),
        );
      },
    );
  }

  static String _deviceLabel(String d) => switch (d) {
        'mobile' => 'Mobile',
        'tablet' => 'Tablet',
        'desktop' => 'Desktop',
        _ => 'Unknown',
      };

  Widget _subhead(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(
          text.toUpperCase(),
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: AppColors.charcoal400,
            letterSpacing: 0.5,
          ),
        ),
      );

  Widget _countRow(String label, int count, int total) {
    final frac = total > 0 ? count / total : 0.0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 120,
            child: Text(label,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13)),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: frac,
                minHeight: 6,
                backgroundColor: AppColors.cream100,
                valueColor:
                    const AlwaysStoppedAnimation(AppColors.brand500),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Text('$count',
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _linkRow(SmsLinkClicks l) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            const Icon(Icons.link_rounded, size: 14, color: AppColors.charcoal400),
            const SizedBox(width: 6),
            Expanded(
              child: Text(l.destinationUrl,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5)),
            ),
            const SizedBox(width: 8),
            Text('${l.clicks}',
                style: const TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w600)),
          ],
        ),
      );
}

/// The per-recipient delivery list (first page).
class _RecipientsSection extends ConsumerWidget {
  const _RecipientsSection({required this.campaignId});
  final String campaignId;

  StatusTone _tone(String status) => switch (status.toUpperCase()) {
        'DELIVERED' => StatusTone.success,
        'SENT' => StatusTone.info,
        'FAILED' || 'EXPIRED' || 'REJECTED' => StatusTone.danger,
        _ => StatusTone.neutral,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final messages = ref.watch(smsCampaignMessagesProvider(campaignId));
    return AsyncValueView<Paginated<SmsMessage>>(
      value: messages,
      onRetry: () => ref.invalidate(smsCampaignMessagesProvider(campaignId)),
      loading: const AppCard(child: SkeletonLines(lines: 4)),
      isEmpty: (d) => d.items.isEmpty,
      empty: const EmptyState(
        title: 'No recipients',
        message: 'This campaign has not been sent yet.',
        icon: Icons.people_outline_rounded,
      ),
      data: (page) {
        final total = page.pagination.total;
        final shown = page.items.length;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('Recipients', style: AppTypography.display(size: 16)),
                const Spacer(),
                Text(
                  total > shown ? 'First $shown of $total' : '$total',
                  style: const TextStyle(
                      fontSize: 12.5, color: AppColors.charcoal500),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final m in page.items) ...[
              AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            m.customerName?.isNotEmpty == true
                                ? m.customerName!
                                : m.phone,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          if (m.customerName?.isNotEmpty == true)
                            Text(m.phone,
                                style: const TextStyle(
                                    fontSize: 12, color: AppColors.charcoal500)),
                          if (m.errorMessage != null &&
                              m.errorMessage!.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                m.errorMessage!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 11.5, color: AppColors.danger),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        StatusChip(m.status, tone: _tone(m.status)),
                        const SizedBox(height: 2),
                        Text(
                          '${m.messageParts} part${m.messageParts == 1 ? '' : 's'}',
                          style: const TextStyle(
                              fontSize: 11, color: AppColors.charcoal400),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
            ],
          ],
        );
      },
    );
  }
}
