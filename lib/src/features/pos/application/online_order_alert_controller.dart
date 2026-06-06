import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/audio/sound_player.dart';

/// State of the POS "new online order" audible alert. Mirrors the Kitchen
/// Display alert ([KdsAlertController]) but is armed by default — the cashier
/// can quick-mute it from the POS header without leaving the register.
class OnlineOrderAlertState {
  const OnlineOrderAlertState({this.enabled = true, this.alarmActive = false});

  /// Cashier quick-mute. On by default; resets to on each app load (not
  /// persisted). The admin master switch (`posOnlineOrderSound` store setting)
  /// gates the feature separately at the call site.
  final bool enabled;

  /// Whether the alert is currently looping (a new order is waiting to be
  /// acknowledged).
  final bool alarmActive;

  OnlineOrderAlertState copyWith({bool? enabled, bool? alarmActive}) =>
      OnlineOrderAlertState(
        enabled: enabled ?? this.enabled,
        alarmActive: alarmActive ?? this.alarmActive,
      );
}

/// Owns a single [AudioPlayer] and loops the new-order alert tone until a
/// cashier stops it. See [OnlineOrdersNotifier], which calls [onNewOrders] when
/// a fresh online order is detected during polling (when the store setting is
/// on).
class OnlineOrderAlertController extends Notifier<OnlineOrderAlertState> {
  final SoundPlayer _player = createSoundPlayer('online-orders-alert');

  /// Safety net: stop the loop if nobody attends to it within this window.
  static const _autoStopAfter = Duration(minutes: 3);
  Timer? _autoStop;

  @override
  OnlineOrderAlertState build() {
    ref.onDispose(() {
      _autoStop?.cancel();
      _player.dispose();
    });
    return const OnlineOrderAlertState();
  }

  /// Arm the alert. Invoked from a button tap, which also satisfies the
  /// browser's "audio needs a user gesture" rule for subsequent autoplay.
  void enable() => state = state.copyWith(enabled: true);

  /// Mute and silence the alert (also stops a live ring).
  void disable() {
    _autoStop?.cancel();
    _player.stop();
    state = state.copyWith(enabled: false, alarmActive: false);
  }

  void toggle() => state.enabled ? disable() : enable();

  /// Called when polling finds one or more new online orders. Starts the
  /// looping tone (the admin-selected [asset]) if armed and not already ringing.
  Future<void> onNewOrders(String asset) async {
    if (!state.enabled || state.alarmActive) return;
    state = state.copyWith(alarmActive: true);
    _autoStop?.cancel();
    _autoStop = Timer(_autoStopAfter, acknowledge);
    try {
      await _player.play(asset, loop: true);
    } catch (_) {
      // Audio can fail on web before the first gesture — fall back to silent.
    }
  }

  /// Stop the looping tone (the "Stop" action) but stay armed for the next order.
  Future<void> acknowledge() async {
    _autoStop?.cancel();
    _autoStop = null;
    await _player.stop();
    state = state.copyWith(alarmActive: false);
  }
}

final onlineOrderAlertControllerProvider =
    NotifierProvider<OnlineOrderAlertController, OnlineOrderAlertState>(
        OnlineOrderAlertController.new);
