import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/wake_lock/screen_wake_lock.dart';
import '../../../models/store_settings.dart';
import '../../auth/application/auth_controller.dart';
import '../../roles/data/roles_repository.dart';
import '../../settings/data/settings_repository.dart';
import '../application/online_order_alert_controller.dart';
import '../data/online_orders_repository.dart';
import 'online_order_alert_popup.dart';
import 'online_orders_view.dart';

/// Whether this signed-in user gets the new-online-order alert at all: they
/// can take orders (`pos.access`) and the shop has alerts on.
final onlineOrderAlertsActiveProvider = Provider<bool>((ref) {
  final loggedIn =
      ref.watch(authControllerProvider).valueOrNull?.isAuthenticated ?? false;
  final canPos = ref.watch(permissionsProvider).can('pos.access');
  final alertsOn =
      ref.watch(storeSettingsProvider).valueOrNull?.posOnlineOrderSound ?? true;
  return loggedIn && canPos && alertsOn;
});

/// Wraps the whole signed-in app (in `AppShell`) and owns the new-online-order
/// alert's app-wide jobs:
///
///  - **Keeps the order poller alive on every screen**, so an order is noticed
///    while the cashier is on Sales or the dashboard, not just on the POS.
///  - **Shows the pop-up** when the shop chose it, over everything in the
///    shell (an open checkout sheet included — that is the point of a pop-up).
///    The banner and the "still waiting" strip are drawn by
///    `OnlineOrderAlarmBar` at the top of the page instead.
///  - **Keeps the screen on while the POS is open** ([ScreenWakeLock]): an
///    Android tablet that dozes off stops checking for orders altogether.
///  - **Lets a tap turn the sound on** when the browser refused to play it
///    (no tap since the page loaded, e.g. after a reload).
class OnlineOrderAlertLayer extends ConsumerStatefulWidget {
  const OnlineOrderAlertLayer({
    super.key,
    required this.location,
    required this.child,
  });

  final String location;
  final Widget child;

  @override
  ConsumerState<OnlineOrderAlertLayer> createState() =>
      _OnlineOrderAlertLayerState();
}

class _OnlineOrderAlertLayerState extends ConsumerState<OnlineOrderAlertLayer> {
  final ScreenWakeLock _wakeLock = createScreenWakeLock();
  bool _awake = false;
  late final OnlineOrderAlertController _alerts =
      ref.read(onlineOrderAlertControllerProvider.notifier);

  @override
  void dispose() {
    _wakeLock.disable();
    // Signed out (the shell is gone): stop a ring in progress. Deferred so the
    // alert's state never changes while the widget tree is being torn down.
    final alerts = _alerts;
    scheduleMicrotask(alerts.reset);
    super.dispose();
  }

  void _syncWakeLock(bool want) {
    if (want == _awake) return;
    _awake = want;
    want ? _wakeLock.enable() : _wakeLock.disable();
  }

  void _view() {
    _alerts.openedList();
    ref.read(posViewProvider.notifier).state = PosView.onlineOrders;
    context.go('/pos');
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(onlineOrderAlertsActiveProvider, (_, active) {
      if (!active) scheduleMicrotask(_alerts.reset);
    });
    final active = ref.watch(onlineOrderAlertsActiveProvider);
    if (active) ref.watch(onlineOrdersProvider);

    final alert = ref.watch(onlineOrderAlertControllerProvider);
    final settings = ref.watch(storeSettingsProvider).valueOrNull;
    final surface = active
        ? onlineOrderAlertSurface(
            alert: alert,
            style: settings?.posOnlineOrderAlertStyle ??
                OnlineOrderAlertStyle.banner,
            location: widget.location,
            listOnScreen: ref.watch(onlineOrdersViewActiveProvider),
          )
        : OnlineOrderAlertSurface.none;

    _syncWakeLock(active && widget.location.startsWith('/pos'));

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _alerts.retrySound(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (surface == OnlineOrderAlertSurface.popup)
            OnlineOrderAlertPopup(
              orders: alert.waiting,
              currencySymbol: settings?.currencySymbol ?? '₵',
              reminders: alert.reminders,
              muted: !alert.enabled,
              soundBlocked: alert.soundBlocked,
              onView: _view,
              onLater: _alerts.later,
              onUnmute: _alerts.toggle,
            ),
        ],
      ),
    );
  }
}
