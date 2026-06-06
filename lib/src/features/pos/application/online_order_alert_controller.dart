import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
  final AudioPlayer _player = AudioPlayer(playerId: 'online-orders-alert');

  @override
  OnlineOrderAlertState build() {
    _player
      ..setReleaseMode(ReleaseMode.loop)
      ..setVolume(1.0); // loudest the player allows (device volume still caps it)
    ref.onDispose(_player.dispose);
    return const OnlineOrderAlertState();
  }

  /// Arm the alert. Invoked from a button tap, which also satisfies the
  /// browser's "audio needs a user gesture" rule for subsequent autoplay.
  void enable() => state = state.copyWith(enabled: true);

  /// Mute and silence the alert (also stops a live ring).
  void disable() {
    _player.stop();
    state = state.copyWith(enabled: false, alarmActive: false);
  }

  void toggle() => state.enabled ? disable() : enable();

  /// Called when polling finds one or more new online orders. Starts the
  /// looping tone (the admin-selected [asset]) if armed and not already ringing.
  Future<void> onNewOrders(String asset) async {
    if (!state.enabled || state.alarmActive) return;
    state = state.copyWith(alarmActive: true);
    try {
      await _player.stop();
      await _player.play(AssetSource(asset));
    } catch (_) {
      // Audio can fail on web before the first gesture — fall back to silent.
    }
  }

  /// Stop the looping tone (the "Stop" action) but stay armed for the next order.
  Future<void> acknowledge() async {
    await _player.stop();
    state = state.copyWith(alarmActive: false);
  }
}

final onlineOrderAlertControllerProvider =
    NotifierProvider<OnlineOrderAlertController, OnlineOrderAlertState>(
        OnlineOrderAlertController.new);
