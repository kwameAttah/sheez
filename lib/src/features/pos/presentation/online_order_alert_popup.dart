import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/delivery.dart';
import '../../../models/enums.dart';

/// The "New online order" pop-up: covers the screen until a cashier answers.
///
/// Chosen per shop (Settings → POS → New-order alerts → Pop-up) for counters
/// where a bar across the top is too easy to miss. It blocks the screen on
/// purpose, but never traps the cashier: "Remind me in 2 min" always puts the
/// sale they were in the middle of back in front of them, and the pop-up
/// comes back if the order is still waiting.
///
/// Pure: everything comes in as arguments, so it can be previewed in Settings
/// and tested without the alarm behind it. See `OnlineOrderAlertLayer`.
class OnlineOrderAlertPopup extends StatefulWidget {
  const OnlineOrderAlertPopup({
    super.key,
    required this.orders,
    required this.currencySymbol,
    required this.onView,
    required this.onLater,
    this.onUnmute,
    this.reminders = true,
    this.muted = false,
    this.soundBlocked = false,
    this.clock,
  });

  /// Waiting orders, newest first. Never empty.
  final List<DeliveryOrder> orders;
  final String currencySymbol;
  final VoidCallback onView;
  final VoidCallback onLater;

  /// Shown as "Turn on" when the till's sound is muted.
  final VoidCallback? onUnmute;

  /// Whether "Later" means "remind me in 2 min" or simply "dismiss".
  final bool reminders;
  final bool muted;
  final bool soundBlocked;
  final DateTime Function()? clock;

  /// How many orders get a card of their own; the rest are counted.
  static const maxCards = 3;

  @override
  State<OnlineOrderAlertPopup> createState() => _OnlineOrderAlertPopupState();
}

class _OnlineOrderAlertPopupState extends State<OnlineOrderAlertPopup> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // "Waiting 3 min" has to keep counting while the pop-up sits there.
    _tick = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final now = (widget.clock ?? DateTime.now)();
    final orders = widget.orders;
    final count = orders.length;
    final title =
        count == 1 ? 'New online order' : '$count online orders waiting';
    final subtitle = count == 1
        ? 'Placed ${Formatters.time(orders.first.createdAt)} · '
            'waiting ${waitedFor(orders.first.createdAt, now)}'
        : 'The oldest has waited ${waitedFor(orders.last.createdAt, now)}';
    final shown = orders.take(OnlineOrderAlertPopup.maxCards).toList();
    final more = count - shown.length;

    return Stack(
      fit: StackFit.expand,
      children: [
        const ModalBarrier(dismissible: false, color: Color(0x99161210)),
        SafeArea(
          child: LayoutBuilder(
            builder: (context, c) {
              final narrow = c.maxWidth < 440;
              final pad = narrow ? 12.0 : 24.0;
              return Center(
                child: Padding(
                  padding: EdgeInsets.all(pad),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: 460,
                      maxHeight: c.maxHeight - pad * 2,
                    ),
                    child: Material(
                      color: Colors.white,
                      elevation: 24,
                      shadowColor: Colors.black54,
                      borderRadius: BorderRadius.circular(24),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _Header(title: title, subtitle: subtitle),
                          Flexible(
                            child: ListView(
                              shrinkWrap: true,
                              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                              children: [
                                for (final o in shown) ...[
                                  OnlineOrderAlertCard(
                                    order: o,
                                    currencySymbol: widget.currencySymbol,
                                    now: now,
                                  ),
                                  const SizedBox(height: 10),
                                ],
                                if (more > 0)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: Text(
                                      '+ $more more waiting',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: AppColors.charcoal600,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (widget.muted || widget.soundBlocked)
                            _SoundNotice(
                              muted: widget.muted,
                              onUnmute: widget.onUnmute,
                            ),
                          _Actions(
                            narrow: narrow,
                            count: count,
                            reminders: widget.reminders,
                            onView: widget.onView,
                            onLater: widget.onLater,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.title, required this.subtitle});
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.brand500, AppColors.danger],
        ),
      ),
      child: Row(
        children: [
          const AlertBellPulse(size: 52),
          const SizedBox(width: 14),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 21,
                      fontWeight: FontWeight.w800,
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.88),
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One waiting order: number, how it is fulfilled and paid, who, what, and
/// how long it has waited. Shared by the pop-up and the Settings preview.
class OnlineOrderAlertCard extends StatelessWidget {
  const OnlineOrderAlertCard({
    super.key,
    required this.order,
    required this.currencySymbol,
    required this.now,
  });

  final DeliveryOrder order;
  final String currencySymbol;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final waited = now.difference(order.createdAt);
    // Past five minutes the wait itself is the news.
    final late = waited >= const Duration(minutes: 5);
    final summary = orderItemsSummary(order);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: AppColors.cream50,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.cream200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  order.orderNumber,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: AppColors.charcoal900,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                Formatters.money(order.total, symbol: currencySymbol),
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppColors.charcoal900,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              StatusChip(fulfilmentLabel(order.orderType), tone: StatusTone.info),
              order.isPaid
                  ? const StatusChip('Paid', tone: StatusTone.success)
                  : const StatusChip('To collect', tone: StatusTone.warning),
              if (order.isMarketplaceOrder)
                const StatusChip(
                  'WhatsApp',
                  tone: StatusTone.success,
                  icon: Icons.chat_bubble_outline_rounded,
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            order.customer?.name.isNotEmpty == true
                ? order.customer!.name
                : 'Online customer',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: AppColors.charcoal800,
            ),
          ),
          if (summary.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              summary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                color: AppColors.charcoal600,
                height: 1.3,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(
                Icons.schedule_rounded,
                size: 15,
                color: late ? AppColors.danger : AppColors.charcoal500,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  'Waiting ${waitedFor(order.createdAt, now)}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: late ? AppColors.danger : AppColors.charcoal500,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SoundNotice extends StatelessWidget {
  const _SoundNotice({required this.muted, this.onUnmute});
  final bool muted;
  final VoidCallback? onUnmute;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFBF1DD),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            muted ? Icons.volume_off_rounded : Icons.touch_app_rounded,
            size: 18,
            color: const Color(0xFF9A6B14),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              muted
                  ? 'Sound is off on this till.'
                  : 'The browser held the sound back. Tap anywhere to hear it.',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFF7A5410),
              ),
            ),
          ),
          if (muted && onUnmute != null)
            TextButton(onPressed: onUnmute, child: const Text('Turn on')),
        ],
      ),
    );
  }
}

class _Actions extends StatelessWidget {
  const _Actions({
    required this.narrow,
    required this.count,
    required this.reminders,
    required this.onView,
    required this.onLater,
  });

  final bool narrow;
  final int count;
  final bool reminders;
  final VoidCallback onView;
  final VoidCallback onLater;

  @override
  Widget build(BuildContext context) {
    final view = SizedBox(
      height: 52,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.brand600,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle:
              const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        onPressed: onView,
        icon: const Icon(Icons.receipt_long_rounded, size: 20),
        label: Text(count == 1 ? 'View order' : 'View orders'),
      ),
    );
    final later = SizedBox(
      height: 52,
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.charcoal800,
          side: const BorderSide(color: AppColors.charcoal200),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle:
              const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        onPressed: onLater,
        child: Text(
          reminders ? 'Remind me in 2 min' : 'Dismiss',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (narrow) ...[
            view,
            const SizedBox(height: 8),
            later,
          ] else
            Row(
              children: [
                Expanded(child: later),
                const SizedBox(width: 12),
                Expanded(child: view),
              ],
            ),
          if (reminders) ...[
            const SizedBox(height: 10),
            const Text(
              'Accepting the order stops the reminders.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
          ],
        ],
      ),
    );
  }
}

/// A bell in a softly pulsing halo — the "this needs you" mark on the pop-up
/// and the banner.
class AlertBellPulse extends StatefulWidget {
  const AlertBellPulse({
    super.key,
    this.size = 40,
    this.color = Colors.white,
  });

  final double size;
  final Color color;

  @override
  State<AlertBellPulse> createState() => _AlertBellPulseState();
}

class _AlertBellPulseState extends State<AlertBellPulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    return SizedBox(
      width: s,
      height: s,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, child) {
          final t = Curves.easeOut.transform(_c.value);
          return Stack(
            alignment: Alignment.center,
            children: [
              // The halo grows and fades, once per beat.
              Container(
                width: s * (0.7 + 0.3 * t),
                height: s * (0.7 + 0.3 * t),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: widget.color.withValues(alpha: 0.35 * (1 - t)),
                ),
              ),
              Container(
                width: s * 0.7,
                height: s * 0.7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: widget.color.withValues(alpha: 0.22),
                ),
                child: Transform.rotate(
                  // A small swing, like a bell actually ringing.
                  angle: 0.18 * (t < 0.5 ? (1 - 4 * (t - 0.25).abs()) : 0),
                  child: Icon(
                    Icons.notifications_active_rounded,
                    color: widget.color,
                    size: s * 0.4,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ── wording shared by the pop-up and the banner ────────────────────────────

/// "under a minute", "1 min", "14 min", "1 h 5 min".
String waitedFor(DateTime since, DateTime now) {
  final d = now.difference(since);
  if (d.inSeconds < 60) return 'under a minute';
  if (d.inMinutes < 60) return '${d.inMinutes} min';
  final m = d.inMinutes % 60;
  return m == 0 ? '${d.inHours} h' : '${d.inHours} h $m min';
}

/// How the order reaches the customer, in the cashier's words.
String fulfilmentLabel(OrderType? t) => switch (t) {
      OrderType.delivery => 'Delivery',
      OrderType.takeAway => 'Pickup',
      OrderType.dineIn => 'Dine-in',
      null => 'Online order',
    };

/// "2× Jollof, 1× Coke".
String orderItemsSummary(DeliveryOrder order) => order.items
    .map((i) => '${i.quantity.toStringAsFixed(0)}× ${i.productName}')
    .join(', ');
