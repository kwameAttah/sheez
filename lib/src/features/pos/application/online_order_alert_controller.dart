import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/audio/sound_player.dart';
import '../../../models/delivery.dart';
import '../../../models/enums.dart';
import '../../../models/store_settings.dart';

/// The POS "new online order" alert: which orders still want a cashier's
/// attention, whether the till is ringing about them, and when it will ring
/// again.
///
/// Why it nags (2026-11-14, Crispy Crust): the original alarm rang ONCE, for at
/// most 3 minutes, and then went silent for good — the banner disappeared with
/// the sound and nothing ever mentioned that order again. In a busy shop with a
/// soft tone that is easy to miss, and orders sat 10–17 minutes (once 3.5
/// hours) while the cashier was at the till ringing up walk-ins. So now:
///
///  - An order **needs attention** while it is still PENDING (nobody accepted
///    it — accepting moves it to CONFIRMED on every till at once), is less than
///    [attentionWindow] old, and has not been opened on this till.
///  - A new order **alerts**: the banner or pop-up shows and the tone loops for
///    [ringFor]. If nobody answers, the alert stays on screen and rings again
///    every [remindEvery] until someone does.
///  - **Later** quiets it for [remindEvery]; a calm "still waiting" strip stays
///    up meanwhile, so a waiting order is never out of sight.
///  - With reminders switched off it behaves exactly like the original: one
///    ring of up to [singleRingFor], and Stop ends it for that order.
///
/// The age limit matters: some stores have online orders that were never
/// accepted sitting open for months (Shawarma Joint had eight from August). A
/// reminder about those would train cashiers to dismiss the alert unread.
class OnlineOrderAlertController extends Notifier<OnlineOrderAlertState> {
  /// How long one ring loops before it pauses (reminders on).
  static const ringFor = Duration(minutes: 1);

  /// The original alarm's single ring, kept for shops with reminders off.
  static const singleRingFor = Duration(minutes: 3);

  /// Gap between rings, and how long "Later" keeps the till quiet.
  static const remindEvery = Duration(minutes: 2);

  /// Older PENDING orders never ring: they were dealt with some other way.
  static const attentionWindow = Duration(hours: 12);

  /// A reminder never rings about data this old. The poller refreshes every
  /// 12 s; if it has stopped (signed out, the till left the app) the timers
  /// must not keep ringing about orders nobody is watching any more.
  static const staleAfter = Duration(seconds: 90);

  late final SoundPlayer _player;
  late final DateTime Function() _now;
  Timer? _ringTimer;
  Timer? _remindTimer;

  /// Ids in the last report. Null until the first one, so the first report
  /// after the till loads can be told apart from "a new order arrived".
  Set<String>? _known;

  /// Orders opened or accepted on this till: they never ring again here.
  final Set<String> _seen = {};
  List<DeliveryOrder> _open = const [];
  DateTime? _lastSync;
  OnlineOrderAlertPrefs _prefs = const OnlineOrderAlertPrefs();

  @override
  OnlineOrderAlertState build() {
    _player = ref.read(onlineOrderAlertPlayerProvider);
    _now = ref.read(onlineOrderAlertClockProvider);
    ref.onDispose(() {
      _ringTimer?.cancel();
      _remindTimer?.cancel();
      _player.stop();
    });
    return const OnlineOrderAlertState();
  }

  bool get _listOnScreen => ref.read(onlineOrdersViewActiveProvider);

  /// The poller's report: every open online order, freshly fetched.
  void sync(List<DeliveryOrder> open, OnlineOrderAlertPrefs prefs) {
    _prefs = prefs;
    final now = _now();
    _lastSync = now;
    final ids = {for (final o in open) o.id};
    final firstReport = _known == null;
    final arrived = firstReport ? const <String>{} : ids.difference(_known!);
    _known = ids;
    _seen.retainAll(ids);
    _open = open;
    // Reminders off is the original alarm: orders already open when the till
    // loaded never ring, only ones that arrive afterwards.
    if (firstReport && !prefs.reminders) _seen.addAll(ids);

    final waiting = _needingAttention(now);
    if (waiting.isEmpty) {
      _clear();
      return;
    }
    state = state.copyWith(waiting: waiting, reminders: prefs.reminders);

    if (waiting.any((o) => arrived.contains(o.id))) {
      // The Online Orders list is on screen: the cashier is looking at it, so
      // one chime instead of the full alert (it used to be total silence,
      // which missed a cashier who left the list open and walked away).
      if (_listOnScreen) {
        _quiet(stopSound: false);
        _play(loop: false);
      } else {
        _alert();
      }
      return;
    }
    if (firstReport) {
      // The till just loaded (or reloaded — Android discards a background tab
      // and reloads it) and an order is already waiting. Say so now.
      _listOnScreen ? _quiet() : _alert();
      return;
    }
    // Waiting but neither alerting nor counting down (reminders were switched
    // on meanwhile, or a stale reminder was dropped): start the countdown.
    if (!state.alerting && _remindTimer == null && prefs.reminders) _quiet();
  }

  /// "Later" / "Stop". With reminders on: quiet for [remindEvery], then ring
  /// again if the order is still waiting. With reminders off: the original
  /// Stop — the waiting orders will not ring again on this till.
  void later() => _quiet();

  /// The cashier opened the Online Orders list (or tapped "View"). Same as
  /// [later]: the orders are in front of them, but nobody has accepted them.
  void openedList() => _quiet();

  /// The cashier opened or accepted [orderId] on this till.
  void markSeen(String orderId) {
    _seen.add(orderId);
    final waiting = _needingAttention(_now());
    if (waiting.isEmpty) {
      _clear();
    } else {
      state = state.copyWith(waiting: waiting);
    }
  }

  /// The speaker button on the POS header: sound off/on for this till only.
  /// The banner or pop-up still shows while muted — a muted till must not
  /// also be a blind one.
  void toggle() {
    if (state.enabled) {
      _player.stop();
      state = state.copyWith(enabled: false, soundBlocked: false);
    } else {
      state = state.copyWith(enabled: true);
      if (state.ringing) _play(loop: true);
    }
  }

  /// Any tap on the app. Browsers refuse sound until the page has been
  /// touched; once it has, the ring that was refused can start.
  void retrySound() {
    if (state.soundBlocked && state.ringing && state.enabled) _play(loop: true);
  }

  /// Alerts are off, or this user can't take orders: stop everything.
  void reset() {
    _known = null;
    _clear();
  }

  // ── internals ──────────────────────────────────────────────────────────

  List<DeliveryOrder> _needingAttention(DateTime now) {
    final list = [
      for (final o in _open)
        if (o.status == DeliveryOrderStatus.pending &&
            !_seen.contains(o.id) &&
            now.difference(o.createdAt) <= attentionWindow)
          o,
    ];
    list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  void _alert() {
    _remindTimer?.cancel();
    _remindTimer = null;
    state = state.copyWith(alerting: true, clearQuietUntil: true);
    _ring();
  }

  void _ring() {
    _ringTimer?.cancel();
    _ringTimer =
        Timer(_prefs.reminders ? ringFor : singleRingFor, _ringTimedOut);
    state = state.copyWith(ringing: true);
    _play(loop: true);
  }

  Future<void> _play({required bool loop}) async {
    if (!state.enabled) return;
    try {
      await _player.play(_prefs.asset, loop: loop);
      if (state.soundBlocked) state = state.copyWith(soundBlocked: false);
    } catch (_) {
      // Refused (no tap since the page loaded) or the file failed. Say so on
      // the alert; [retrySound] tries again on the next tap.
      state = state.copyWith(soundBlocked: true);
    }
  }

  void _ringTimedOut() {
    _ringTimer = null;
    _player.stop();
    if (!_prefs.reminders) {
      // The original alarm: one ring, then it is over for these orders.
      _seen.addAll(state.waiting.map((o) => o.id));
      _clear();
      return;
    }
    // Nobody answered: keep the alert on screen, ring again shortly.
    state = state.copyWith(ringing: false);
    _remindTimer?.cancel();
    _remindTimer = Timer(remindEvery, _remind);
  }

  void _remind() {
    _remindTimer = null;
    final now = _now();
    final last = _lastSync;
    if (last == null || now.difference(last) > staleAfter) {
      // Nobody is polling any more — don't ring about what we last knew.
      _clear();
      return;
    }
    final waiting = _needingAttention(now);
    if (waiting.isEmpty) {
      _clear();
      return;
    }
    state = state.copyWith(waiting: waiting);
    state.alerting ? _ring() : _alert();
  }

  void _quiet({bool stopSound = true}) {
    _ringTimer?.cancel();
    _ringTimer = null;
    if (stopSound) _player.stop();
    if (!_prefs.reminders) {
      _seen.addAll(state.waiting.map((o) => o.id));
      _clear(stopSound: stopSound);
      return;
    }
    if (state.waiting.isEmpty) {
      _clear(stopSound: stopSound);
      return;
    }
    _remindTimer?.cancel();
    _remindTimer = Timer(remindEvery, _remind);
    state = state.copyWith(
      alerting: false,
      ringing: false,
      quietUntil: _now().add(remindEvery),
    );
  }

  void _clear({bool stopSound = true}) {
    _ringTimer?.cancel();
    _ringTimer = null;
    _remindTimer?.cancel();
    _remindTimer = null;
    if (stopSound) _player.stop();
    state = state.copyWith(
      waiting: const [],
      alerting: false,
      ringing: false,
      soundBlocked: false,
      clearQuietUntil: true,
    );
  }
}

/// What the shop chose in Settings → POS → New-order alerts that the alarm
/// itself needs (the look is read by the widgets).
class OnlineOrderAlertPrefs {
  const OnlineOrderAlertPrefs({
    this.asset = 'sounds/new_order_alert.wav',
    this.reminders = true,
  });

  /// The tone, as a path under `assets/`.
  final String asset;

  /// Keep ringing until the order is accepted (see the controller).
  final bool reminders;
}

class OnlineOrderAlertState {
  const OnlineOrderAlertState({
    this.enabled = true,
    this.waiting = const [],
    this.alerting = false,
    this.ringing = false,
    this.soundBlocked = false,
    this.quietUntil,
    this.reminders = true,
  });

  /// The cashier's mute (speaker button on the POS header). On by default;
  /// back on whenever the app loads. Sound only — the alert still shows.
  final bool enabled;

  /// Orders that still need attention, newest first.
  final List<DeliveryOrder> waiting;

  /// The loud phase: the banner turns red / the pop-up is up. Stays true
  /// between rings until a cashier answers.
  final bool alerting;

  /// Inside a ring (the tone is meant to be playing).
  final bool ringing;

  /// The browser refused to play the tone (no tap since the page loaded).
  final bool soundBlocked;

  /// After "Later": when the next reminder rings.
  final DateTime? quietUntil;

  /// Whether this shop keeps reminding (decides "Later" vs "Stop").
  final bool reminders;

  bool get hasWaiting => waiting.isNotEmpty;

  /// Kept for older callers: the alert is up.
  bool get alarmActive => alerting;

  OnlineOrderAlertState copyWith({
    bool? enabled,
    List<DeliveryOrder>? waiting,
    bool? alerting,
    bool? ringing,
    bool? soundBlocked,
    DateTime? quietUntil,
    bool clearQuietUntil = false,
    bool? reminders,
  }) =>
      OnlineOrderAlertState(
        enabled: enabled ?? this.enabled,
        waiting: waiting ?? this.waiting,
        alerting: alerting ?? this.alerting,
        ringing: ringing ?? this.ringing,
        soundBlocked: soundBlocked ?? this.soundBlocked,
        quietUntil: clearQuietUntil ? null : (quietUntil ?? this.quietUntil),
        reminders: reminders ?? this.reminders,
      );
}

/// Where the alert shows right now.
enum OnlineOrderAlertSurface {
  /// Nothing is waiting, or the Online Orders list is already on screen.
  none,

  /// The red bar across the top.
  banner,

  /// The card covering the screen.
  popup,

  /// The calm "still waiting" bar while a "Later" counts down.
  waitingStrip,
}

/// Pure: which surface the alert uses, given the shop's [style] and where the
/// user is. The Kitchen Display keeps the banner even in pop-up shops — it has
/// its own alarm, and a card over it would hide the very tickets being cooked.
OnlineOrderAlertSurface onlineOrderAlertSurface({
  required OnlineOrderAlertState alert,
  required OnlineOrderAlertStyle style,
  required String location,
  required bool listOnScreen,
}) {
  if (!alert.hasWaiting || listOnScreen) return OnlineOrderAlertSurface.none;
  if (!alert.alerting) {
    return alert.reminders
        ? OnlineOrderAlertSurface.waitingStrip
        : OnlineOrderAlertSurface.none;
  }
  if (style == OnlineOrderAlertStyle.popup && !location.startsWith('/kds')) {
    return OnlineOrderAlertSurface.popup;
  }
  return OnlineOrderAlertSurface.banner;
}

/// True while the POS Online Orders list is on screen. The alert treats that
/// as "the cashier is looking": no banner or pop-up over the list, and a new
/// order chimes once instead of ringing. Set by `OnlineOrdersView`.
final onlineOrdersViewActiveProvider = StateProvider<bool>((ref) => false);

/// The alert's player. A provider so tests can swap in a silent one.
final onlineOrderAlertPlayerProvider = Provider<SoundPlayer>((ref) {
  final player = createSoundPlayer('online-orders-alert');
  ref.onDispose(player.dispose);
  return player;
});

/// The alert's clock. A provider so tests can move time.
final onlineOrderAlertClockProvider =
    Provider<DateTime Function()>((ref) => DateTime.now);

final onlineOrderAlertControllerProvider =
    NotifierProvider<OnlineOrderAlertController, OnlineOrderAlertState>(
        OnlineOrderAlertController.new);
