import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../models/store_settings.dart';
import '../../settings/data/settings_repository.dart';
import '../application/online_order_alert_controller.dart';
import 'online_order_alert_layer.dart';
import 'online_order_alert_popup.dart';
import 'online_orders_view.dart';

/// The new-online-order alert's place at the top of every signed-in screen
/// (mounted in `AppShell` above the page):
///
///  - **Banner** (red): an order needs answering. The original look, and what
///    the Kitchen Display always gets. Pop-up shops get the pop-up instead
///    (see `OnlineOrderAlertLayer`).
///  - **Still waiting** (amber): after "Later", until the reminder rings
///    again — so an order nobody has accepted is never out of sight.
///
/// Renders nothing when no order is waiting, while the Online Orders list is
/// itself on screen, or when this user doesn't get alerts.
class OnlineOrderAlarmBar extends ConsumerWidget {
  const OnlineOrderAlarmBar({super.key, this.location = ''});

  /// The current route, to keep the pop-up off the Kitchen Display.
  final String location;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(onlineOrderAlertsActiveProvider)) {
      return const SizedBox.shrink();
    }
    final alert = ref.watch(onlineOrderAlertControllerProvider);
    final settings = ref.watch(storeSettingsProvider).valueOrNull;
    final surface = onlineOrderAlertSurface(
      alert: alert,
      style: settings?.posOnlineOrderAlertStyle ?? OnlineOrderAlertStyle.banner,
      location: location,
      listOnScreen: ref.watch(onlineOrdersViewActiveProvider),
    );
    final controller = ref.read(onlineOrderAlertControllerProvider.notifier);

    void view() {
      controller.openedList();
      ref.read(posViewProvider.notifier).state = PosView.onlineOrders;
      context.go('/pos');
    }

    return switch (surface) {
      OnlineOrderAlertSurface.banner => OnlineOrderAlertBanner(
          alert: alert,
          currencySymbol: settings?.currencySymbol ?? '₵',
          onView: view,
          onLater: controller.later,
          onUnmute: controller.toggle,
        ),
      OnlineOrderAlertSurface.waitingStrip => OnlineOrderWaitingStrip(
          alert: alert,
          onView: view,
        ),
      _ => const SizedBox.shrink(),
    };
  }
}

/// The red "answer this" banner. Pure, for the Settings preview and tests.
class OnlineOrderAlertBanner extends StatelessWidget {
  const OnlineOrderAlertBanner({
    super.key,
    required this.alert,
    required this.currencySymbol,
    required this.onView,
    required this.onLater,
    this.onUnmute,
    this.clock,
  });

  final OnlineOrderAlertState alert;
  final String currencySymbol;
  final VoidCallback onView;
  final VoidCallback onLater;
  final VoidCallback? onUnmute;
  final DateTime Function()? clock;

  @override
  Widget build(BuildContext context) {
    return _Ticking(
      builder: (context) {
        final now = (clock ?? DateTime.now)();
        final waiting = alert.waiting;
        final count = waiting.length;
        final first = waiting.isEmpty ? null : waiting.first;
        final title = count <= 1
            ? 'New online order${first == null ? '' : ' ${first.orderNumber}'}'
            : '$count online orders waiting';
        final String detail;
        if (!alert.enabled) {
          detail = 'Sound is off on this till';
        } else if (alert.soundBlocked) {
          detail = 'Tap anywhere to hear the alert';
        } else if (count == 1 && first != null) {
          detail = [
            fulfilmentLabel(first.orderType),
            if (first.customer?.name.isNotEmpty == true) first.customer!.name,
            Formatters.money(first.total, symbol: currencySymbol),
            'waiting ${waitedFor(first.createdAt, now)}',
          ].join(' · ');
        } else if (count > 1) {
          detail = 'The oldest has waited '
              '${waitedFor(waiting.last.createdAt, now)}';
        } else {
          detail = '';
        }

        final later = TextButton(
          style: TextButton.styleFrom(foregroundColor: Colors.white),
          onPressed: onLater,
          child: Text(alert.reminders ? 'Later' : 'Stop'),
        );
        final view = FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Colors.white,
            foregroundColor: AppColors.danger,
            textStyle: const TextStyle(fontWeight: FontWeight.w800),
          ),
          onPressed: onView,
          child: Text(count > 1 ? 'View orders' : 'View order'),
        );
        final texts = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                fontSize: 15,
              ),
            ),
            if (detail.isNotEmpty)
              Text(
                detail,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.9),
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
          ],
        );

        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Material(
            color: AppColors.danger,
            elevation: 3,
            shadowColor: AppColors.danger.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onView,
              child: Ink(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    colors: [AppColors.danger, AppColors.brand600],
                  ),
                ),
                child: LayoutBuilder(
                  builder: (context, c) {
                    // A phone has no room for the words AND both buttons on
                    // one line: put the buttons underneath.
                    final narrow = c.maxWidth < 520;
                    final head = Row(
                      children: [
                        const AlertBellPulse(size: 38),
                        const SizedBox(width: 10),
                        Expanded(child: texts),
                        if (!narrow) ...[
                          if (!alert.enabled && onUnmute != null)
                            TextButton(
                              style: TextButton.styleFrom(
                                  foregroundColor: Colors.white),
                              onPressed: onUnmute,
                              child: const Text('Sound on'),
                            ),
                          later,
                          const SizedBox(width: 6),
                          view,
                        ],
                      ],
                    );
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                      child: narrow
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                head,
                                const SizedBox(height: 6),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    if (!alert.enabled && onUnmute != null)
                                      TextButton(
                                        style: TextButton.styleFrom(
                                            foregroundColor: Colors.white),
                                        onPressed: onUnmute,
                                        child: const Text('Sound on'),
                                      ),
                                    later,
                                    const SizedBox(width: 6),
                                    view,
                                  ],
                                ),
                              ],
                            )
                          : head,
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The calm bar shown after "Later": the order is still waiting and the till
/// will ring about it again.
class OnlineOrderWaitingStrip extends StatelessWidget {
  const OnlineOrderWaitingStrip({
    super.key,
    required this.alert,
    required this.onView,
    this.clock,
  });

  final OnlineOrderAlertState alert;
  final VoidCallback onView;
  final DateTime Function()? clock;

  @override
  Widget build(BuildContext context) {
    return _Ticking(
      builder: (context) {
        final now = (clock ?? DateTime.now)();
        final count = alert.waiting.length;
        final until = alert.quietUntil;
        final secs = until == null ? 0 : until.difference(now).inSeconds;
        final mins = (secs / 60).ceil();
        final when = secs <= 0
            ? 'Reminding you now'
            : 'Reminder in ${mins <= 1 ? '1 min' : '$mins min'}';
        final what = count == 1
            ? '1 online order not accepted yet'
            : '$count online orders not accepted yet';
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Material(
            color: const Color(0xFFFBF1DD),
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onView,
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppColors.warning.withValues(alpha: 0.55),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.schedule_rounded,
                        size: 20, color: Color(0xFF9A6B14)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            what,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFF7A5410),
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            when,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFF7A5410),
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: const Color(0xFF7A5410),
                        textStyle:
                            const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      onPressed: onView,
                      child: const Text('View'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Rebuilds every 15 s so "waiting 3 min" and "reminder in 2 min" keep up.
class _Ticking extends StatefulWidget {
  const _Ticking({required this.builder});
  final WidgetBuilder builder;

  @override
  State<_Ticking> createState() => _TickingState();
}

class _TickingState extends State<_Ticking> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}
