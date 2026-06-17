import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/audio/sound_player.dart';

/// State of the Kitchen Display audible alert.
class KdsAlertState {
  const KdsAlertState({this.enabled = false, this.alarmActive = false});

  /// Whether the loud alert is armed. Must be turned on via a user tap — that
  /// gesture also unlocks web-browser audio autoplay.
  final bool enabled;

  /// Whether the alert is currently looping (a new order is waiting to be
  /// acknowledged).
  final bool alarmActive;

  KdsAlertState copyWith({bool? enabled, bool? alarmActive}) => KdsAlertState(
        enabled: enabled ?? this.enabled,
        alarmActive: alarmActive ?? this.alarmActive,
      );
}

/// Owns a single [AudioPlayer] and plays the new-order alert tone on loop until
/// the kitchen acknowledges it. See [KdsOrdersNotifier], which calls
/// [onNewOrders] when a fresh ticket is detected during polling.
class KdsAlertController extends Notifier<KdsAlertState> {
  // Cross-platform player: on web this uses a native HTMLAudioElement, because
  // the `audioplayers` web backend throws MissingPluginException and silently
  // breaks playback (the same reason the POS online-order alert uses it).
  final SoundPlayer _player = createSoundPlayer('kds-alert');

  @override
  KdsAlertState build() {
    ref.onDispose(_player.dispose);
    return const KdsAlertState();
  }

  /// Arm the alert. Invoked from a button tap, which satisfies the browser's
  /// "audio needs a user gesture" rule for subsequent automatic playback.
  void enable() => state = state.copyWith(enabled: true);

  /// Disarm and silence the alert.
  void disable() {
    _player.stop();
    state = state.copyWith(enabled: false, alarmActive: false);
  }

  void toggle() => state.enabled ? disable() : enable();

  /// Called when polling finds one or more new orders. Starts the looping tone
  /// (the admin-selected [asset]) if sound is armed and not already ringing.
  Future<void> onNewOrders(String asset) async {
    if (!state.enabled || state.alarmActive) return;
    state = state.copyWith(alarmActive: true);
    try {
      await _player.play(asset, loop: true);
    } catch (_) {
      // Audio can fail on web before the first gesture — fall back to silent.
    }
  }

  /// Stop the looping tone (the "Stop alert" action).
  Future<void> acknowledge() async {
    await _player.stop();
    state = state.copyWith(alarmActive: false);
  }
}

final kdsAlertControllerProvider =
    NotifierProvider<KdsAlertController, KdsAlertState>(KdsAlertController.new);
