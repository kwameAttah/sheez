import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/audio/sound_player.dart';
import 'package:foodbase_mobile/src/features/pos/application/online_order_alert_controller.dart';
import 'package:foodbase_mobile/src/features/pos/presentation/online_order_alarm_bar.dart';
import 'package:foodbase_mobile/src/features/pos/presentation/online_order_alert_popup.dart';
import 'package:foodbase_mobile/src/models/delivery.dart';
import 'package:foodbase_mobile/src/models/enums.dart';
import 'package:foodbase_mobile/src/models/sale.dart';
import 'package:foodbase_mobile/src/models/store_settings.dart';

/// The new-online-order alert (2026-11-14). Crispy Crust kept missing orders:
/// the old alarm rang once, for up to 3 minutes, then went silent for good and
/// took its banner with it. Pinned here:
///   * a new order rings, and keeps reminding every 2 minutes until it is
///     accepted (on any till) or opened on this one;
///   * "Later" quiets it, shows the calm "still waiting" strip, and the
///     reminder comes back; a NEW order during "Later" alerts at once;
///   * an order already waiting when the till (re)loads alerts too — Android
///     reloads a discarded tab, and the old alarm stayed silent for those;
///   * orders older than 12 hours never ring (stores have months-old PENDING
///     orders, and a reminder about those trains staff to dismiss it unread);
///   * reminders OFF is exactly the original alarm;
///   * with the Online Orders list on screen, a new order chimes once;
///   * muted = no sound but the alert still shows; a refused sound says so
///     and the next tap retries;
///   * nothing rings once nobody is polling any more;
///   * where it shows: banner, pop-up, or the KDS keeping the banner;
///   * the pop-up and banner fit a 360 px phone and a desktop.

class _FakePlayer implements SoundPlayer {
  final log = <String>[];
  bool playing = false;
  bool refuse = false;

  @override
  Future<void> play(String assetPath, {bool loop = false}) async {
    if (refuse) throw StateError('NotAllowedError');
    log.add(loop ? 'loop' : 'once');
    playing = true;
  }

  @override
  Future<void> stop() async {
    playing = false;
  }

  @override
  Future<void> dispose() async {}
}

final _t0 = DateTime(2026, 11, 14, 12);

DeliveryOrder _order(
  String id, {
  DateTime? at,
  DeliveryOrderStatus status = DeliveryOrderStatus.pending,
  double total = 85,
}) =>
    DeliveryOrder(
      id: id,
      orderNumber: '#$id',
      deliveryAddress: '',
      channel: OrderChannel.online,
      status: status,
      subtotal: total,
      deliveryFee: 0,
      total: total,
      paymentMethod: PaymentMethod.mobileMoney,
      paymentStatus: PaymentStatus.completed,
      createdAt: at ?? _t0,
      orderType: OrderType.delivery,
      customer: const SaleCustomerRef(id: 'c', name: 'Ama Mensah'),
      items: const [
        DeliveryOrderItem(
          id: 'i',
          productName: 'Jollof rice',
          quantity: 2,
          unitPrice: 35,
          total: 70,
        ),
      ],
    );

/// One till: the alert controller with a fake player and a clock the test
/// moves. [open] is what the poller would report; [step] advances time the
/// way the real till does — a poll every 12 s.
class _Till {
  _Till(this.t, {bool reminders = true}) {
    prefs = OnlineOrderAlertPrefs(asset: 'sounds/alarm.wav', reminders: reminders);
    c = ProviderContainer(overrides: [
      onlineOrderAlertPlayerProvider.overrideWithValue(player),
      onlineOrderAlertClockProvider.overrideWithValue(() => now),
    ]);
  }

  /// Ends the test: disposing the controller cancels its timers, which the
  /// test binding otherwise reports as still pending.
  Future<void> dispose() async {
    c.dispose();
    await t.pump();
  }

  final WidgetTester t;
  final player = _FakePlayer();
  late final ProviderContainer c;
  late final OnlineOrderAlertPrefs prefs;
  DateTime now = _t0;
  List<DeliveryOrder> open = const [];

  OnlineOrderAlertController get alerts =>
      c.read(onlineOrderAlertControllerProvider.notifier);
  OnlineOrderAlertState get state => c.read(onlineOrderAlertControllerProvider);

  void report([List<DeliveryOrder>? orders]) {
    if (orders != null) open = orders;
    alerts.sync(open, prefs);
  }

  /// Let [d] pass, polling every 12 s (unless [polling] is false).
  Future<void> step(Duration d, {bool polling = true}) async {
    var left = d;
    while (left > Duration.zero) {
      final s = left < const Duration(seconds: 12)
          ? left
          : const Duration(seconds: 12);
      now = now.add(s);
      await t.pump(s);
      if (polling) report();
      left -= s;
    }
    await t.pump();
  }

  OnlineOrderAlertSurface surface({
    OnlineOrderAlertStyle style = OnlineOrderAlertStyle.banner,
    String location = '/pos',
  }) =>
      onlineOrderAlertSurface(
        alert: state,
        style: style,
        location: location,
        listOnScreen: c.read(onlineOrdersViewActiveProvider),
      );
}

void main() {
  group('Reminders', () {
    testWidgets('a new order rings, then again every 2 min until accepted',
        (t) async {
      final till = _Till(t);
      till.report(const []); // the till has loaded; nothing waiting
      expect(till.state.hasWaiting, isFalse);

      till.report([_order('1001')]);
      await t.pump();
      expect(till.state.alerting, isTrue);
      expect(till.state.ringing, isTrue);
      expect(till.player.log, ['loop']);
      expect(till.player.playing, isTrue);

      // Nobody answers for a minute: the ring pauses but the alert stays up.
      await till.step(const Duration(seconds: 60));
      expect(till.state.ringing, isFalse);
      expect(till.state.alerting, isTrue);
      expect(till.player.playing, isFalse);

      // Two minutes later it rings again — the old alarm never did.
      await till.step(const Duration(minutes: 2));
      expect(till.state.ringing, isTrue);
      expect(till.player.log, ['loop', 'loop']);

      // Someone accepts it (here or on another till): it stops, for good.
      till.open = [_order('1001', status: DeliveryOrderStatus.confirmed)];
      await till.step(const Duration(seconds: 12));
      expect(till.state.hasWaiting, isFalse);
      expect(till.state.alerting, isFalse);
      expect(till.player.playing, isFalse);
      await till.step(const Duration(minutes: 10));
      expect(till.player.log, ['loop', 'loop']);
      await till.dispose();
    });

    testWidgets('Later quiets it for 2 min behind a "still waiting" strip',
        (t) async {
      final till = _Till(t);
      till.report(const []);
      till.report([_order('1001')]);
      await t.pump();

      till.alerts.later();
      await t.pump();
      expect(till.player.playing, isFalse);
      expect(till.state.alerting, isFalse);
      expect(till.state.quietUntil, till.now.add(const Duration(minutes: 2)));
      expect(till.surface(), OnlineOrderAlertSurface.waitingStrip);

      await till.step(const Duration(seconds: 100));
      expect(till.state.alerting, isFalse);
      await till.step(const Duration(seconds: 24));
      expect(till.state.alerting, isTrue);
      expect(till.state.ringing, isTrue);
      expect(till.surface(), OnlineOrderAlertSurface.banner);
      await till.dispose();
    });

    testWidgets('a new order during Later alerts at once', (t) async {
      final till = _Till(t);
      till.report(const []);
      till.report([_order('1001')]);
      await t.pump();
      till.alerts.later();
      await till.step(const Duration(seconds: 24));
      expect(till.state.alerting, isFalse);

      till.report([
        _order('1002', at: till.now),
        _order('1001'),
      ]);
      await t.pump();
      expect(till.state.alerting, isTrue);
      expect(till.state.waiting.map((o) => o.id), ['1002', '1001']);
      await till.dispose();
    });

    testWidgets('opening an order on this till stops its reminders',
        (t) async {
      final till = _Till(t);
      till.report(const []);
      till.report([_order('1001')]);
      await t.pump();

      till.alerts.markSeen('1001');
      await t.pump();
      expect(till.state.hasWaiting, isFalse);
      expect(till.player.playing, isFalse);
      await till.step(const Duration(minutes: 5));
      expect(till.player.log, ['loop']);
      await till.dispose();
    });

    testWidgets('an order already waiting when the till loads alerts too',
        (t) async {
      final till = _Till(t);
      till.report([_order('1001', at: _t0.subtract(const Duration(minutes: 9)))]);
      await t.pump();
      expect(till.state.alerting, isTrue);
      expect(till.player.log, ['loop']);
      await till.dispose();
    });

    testWidgets('orders older than 12 hours never ring', (t) async {
      final till = _Till(t);
      till.report([
        _order('old', at: _t0.subtract(const Duration(hours: 13))),
        _order('older', at: _t0.subtract(const Duration(days: 90))),
      ]);
      await till.step(const Duration(minutes: 5));
      expect(till.state.hasWaiting, isFalse);
      expect(till.player.log, isEmpty);
      await till.dispose();
    });

    testWidgets('nothing rings once nobody is polling any more', (t) async {
      final till = _Till(t);
      till.report(const []);
      till.report([_order('1001')]);
      await t.pump();
      // The poller stops (signed out, app left): one ring, then silence.
      await till.step(const Duration(minutes: 5), polling: false);
      expect(till.player.log, ['loop']);
      expect(till.state.hasWaiting, isFalse);
      await till.dispose();
    });
  });

  group('Reminders off is the original alarm', () {
    testWidgets('one ring of up to 3 min, then quiet for good', (t) async {
      final till = _Till(t, reminders: false);
      till.report(const []);
      till.report([_order('1001')]);
      await t.pump();
      expect(till.state.ringing, isTrue);

      await till.step(const Duration(minutes: 2, seconds: 48));
      expect(till.state.ringing, isTrue);
      await till.step(const Duration(seconds: 12));
      expect(till.state.hasWaiting, isFalse);
      await till.step(const Duration(minutes: 10));
      expect(till.player.log, ['loop']);
      expect(till.surface(), OnlineOrderAlertSurface.none);
      await till.dispose();
    });

    testWidgets('Stop ends it, and what was open at load never rings',
        (t) async {
      final till = _Till(t, reminders: false);
      till.report([_order('0999')]);
      await t.pump();
      expect(till.state.hasWaiting, isFalse);

      till.report([_order('1001', at: till.now), _order('0999')]);
      await t.pump();
      expect(till.state.alerting, isTrue);
      till.alerts.later();
      await till.step(const Duration(minutes: 10));
      expect(till.player.log, ['loop']);
      expect(till.state.hasWaiting, isFalse);
      await till.dispose();
    });
  });

  group('Sound', () {
    testWidgets('with the Online Orders list on screen a new order chimes once',
        (t) async {
      final till = _Till(t);
      till.report(const []);
      till.c.read(onlineOrdersViewActiveProvider.notifier).state = true;
      till.report([_order('1001')]);
      await t.pump();
      expect(till.player.log, ['once']);
      expect(till.state.alerting, isFalse);
      expect(till.surface(), OnlineOrderAlertSurface.none);
      await till.dispose();
    });

    testWidgets('muted: no sound, but the alert still shows', (t) async {
      final till = _Till(t);
      till.report(const []);
      till.alerts.toggle();
      till.report([_order('1001')]);
      await t.pump();
      expect(till.player.log, isEmpty);
      expect(till.state.alerting, isTrue);
      expect(till.surface(), OnlineOrderAlertSurface.banner);

      // Sound back on mid-ring: it starts ringing.
      till.alerts.toggle();
      await t.pump();
      expect(till.player.log, ['loop']);
      await till.dispose();
    });

    testWidgets('a refused sound says so, and the next tap plays it',
        (t) async {
      final till = _Till(t);
      till.player.refuse = true;
      till.report(const []);
      till.report([_order('1001')]);
      await t.pump();
      expect(till.state.soundBlocked, isTrue);
      expect(till.state.alerting, isTrue);

      till.player.refuse = false;
      till.alerts.retrySound();
      await t.pump();
      expect(till.state.soundBlocked, isFalse);
      expect(till.player.log, ['loop']);
      await till.dispose();
    });
  });

  group('Where it shows', () {
    final waiting = OnlineOrderAlertState(
      waiting: [_order('1001')],
      alerting: true,
    );
    OnlineOrderAlertSurface at(
      OnlineOrderAlertStyle style,
      String location, {
      OnlineOrderAlertState? alert,
      bool list = false,
    }) =>
        onlineOrderAlertSurface(
          alert: alert ?? waiting,
          style: style,
          location: location,
          listOnScreen: list,
        );

    test('banner shops get the banner, pop-up shops the pop-up', () {
      expect(at(OnlineOrderAlertStyle.banner, '/pos'),
          OnlineOrderAlertSurface.banner);
      expect(at(OnlineOrderAlertStyle.popup, '/sales'),
          OnlineOrderAlertSurface.popup);
    });

    test('the Kitchen Display keeps the banner', () {
      expect(at(OnlineOrderAlertStyle.popup, '/kds'),
          OnlineOrderAlertSurface.banner);
    });

    test('nothing over the Online Orders list, nothing when none waiting', () {
      expect(at(OnlineOrderAlertStyle.popup, '/pos', list: true),
          OnlineOrderAlertSurface.none);
      expect(
          at(OnlineOrderAlertStyle.popup, '/pos',
              alert: const OnlineOrderAlertState()),
          OnlineOrderAlertSurface.none);
    });

    test('an absent or unknown style reads as the banner', () {
      expect(OnlineOrderAlertStyle.fromWire(null), OnlineOrderAlertStyle.banner);
      expect(
          OnlineOrderAlertStyle.fromWire('LOUD'), OnlineOrderAlertStyle.banner);
      expect(OnlineOrderAlertStyle.fromWire('POPUP'),
          OnlineOrderAlertStyle.popup);
      final s = StoreSettings.fromJson(const {'id': 'store', 'name': 'x'});
      expect(s.posOnlineOrderAlertStyle, OnlineOrderAlertStyle.banner);
      expect(s.posOnlineOrderReminders, isTrue);
    });
  });

  group('Pop-up and banner fit', () {
    final now = _t0.add(const Duration(minutes: 7));
    final four = [
      for (var i = 4; i >= 1; i--)
        _order('100$i', at: _t0.add(Duration(minutes: i))),
    ];

    Future<void> pumpAt(WidgetTester t, double w, double h, Widget child) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(w, h);
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: child)));
      await t.pump(const Duration(milliseconds: 300));
    }

    for (final size in const [Size(360, 640), Size(1280, 800)]) {
      for (final n in [1, 4]) {
        testWidgets(
            'pop-up with $n order(s) at ${size.width.toInt()} px', (t) async {
          var viewed = 0, later = 0;
          await pumpAt(
            t,
            size.width,
            size.height,
            OnlineOrderAlertPopup(
              orders: four.take(n).toList(),
              currencySymbol: 'GH₵',
              clock: () => now,
              onView: () => viewed++,
              onLater: () => later++,
            ),
          );
          expect(t.takeException(), isNull);
          expect(
            find.text(n == 1 ? 'New online order' : '$n online orders waiting'),
            findsOneWidget,
          );
          if (n == 4) {
            expect(find.text('+ 1 more waiting', skipOffstage: false),
                findsOneWidget);
          }
          await t.tap(find.text(n == 1 ? 'View order' : 'View orders'));
          await t.tap(find.text('Remind me in 2 min'));
          expect((viewed, later), (1, 1));
        });
      }

      testWidgets('banner at ${size.width.toInt()} px', (t) async {
        var viewed = 0;
        await pumpAt(
          t,
          size.width,
          size.height,
          Column(
            children: [
              OnlineOrderAlertBanner(
                alert: OnlineOrderAlertState(
                    waiting: [four.last], alerting: true),
                currencySymbol: 'GH₵',
                clock: () => now,
                onView: () => viewed++,
                onLater: () {},
              ),
              OnlineOrderWaitingStrip(
                alert: OnlineOrderAlertState(
                  waiting: four,
                  quietUntil: now.add(const Duration(seconds: 100)),
                ),
                clock: () => now,
                onView: () {},
              ),
            ],
          ),
        );
        expect(t.takeException(), isNull);
        expect(find.text('New online order #1001'), findsOneWidget);
        expect(find.textContaining('Reminder in 2 min'), findsOneWidget);
        await t.tap(find.text('View order'));
        expect(viewed, 1);
      });
    }

    testWidgets('the pop-up says when sound is off, and offers to turn it on',
        (t) async {
      var unmuted = 0;
      await pumpAt(
        t,
        360,
        640,
        OnlineOrderAlertPopup(
          orders: [four.last],
          currencySymbol: 'GH₵',
          muted: true,
          reminders: false,
          clock: () => now,
          onView: () {},
          onLater: () {},
          onUnmute: () => unmuted++,
        ),
      );
      expect(find.text('Sound is off on this till.'), findsOneWidget);
      expect(find.text('Dismiss'), findsOneWidget);
      await t.tap(find.text('Turn on'));
      expect(unmuted, 1);
    });
  });
}
