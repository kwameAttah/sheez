import 'package:flutter/material.dart';
import 'package:foodbase_mobile/src/core/theme/app_colors.dart';
import 'package:foodbase_mobile/src/core/theme/app_theme.dart';
import 'package:foodbase_mobile/src/features/pos/application/online_order_alert_controller.dart';
import 'package:foodbase_mobile/src/features/pos/presentation/online_order_alarm_bar.dart';
import 'package:foodbase_mobile/src/features/pos/presentation/online_order_alert_popup.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/alert_style_picker.dart';
import 'package:foodbase_mobile/src/models/delivery.dart';

/// Local screenshots of the new-online-order alert over a stand-in till, with
/// sample orders and no backend:
///
///   flutter build web -t tool/order_alert_preview_main.dart -o <dir>
///   …/index.html?style=popup        (the pop-up; also banner | strip)
///   &n=3                            (three orders waiting)
///   &muted=1 / &blocked=1           (sound off / refused by the browser)
void main() {
  final q = Uri.base.queryParameters;
  runApp(_Preview(
    style: q['style'] ?? 'popup',
    count: int.tryParse(q['n'] ?? '') ?? 1,
    muted: q['muted'] == '1',
    blocked: q['blocked'] == '1',
  ));
}

class _Preview extends StatelessWidget {
  const _Preview({
    required this.style,
    required this.count,
    required this.muted,
    required this.blocked,
  });

  final String style;
  final int count;
  final bool muted;
  final bool blocked;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final base = sampleAlertOrder(now);
    final orders = <DeliveryOrder>[
      for (var i = 0; i < count; i++)
        DeliveryOrder(
          id: 'o$i',
          orderNumber: '#54597${i + 1}',
          deliveryAddress: '',
          channel: base.channel,
          status: base.status,
          subtotal: base.subtotal + i * 20,
          deliveryFee: 0,
          total: base.total + i * 20,
          paymentMethod: base.paymentMethod,
          paymentStatus: base.paymentStatus,
          createdAt: now.subtract(Duration(minutes: 2 + i * 5)),
          orderType: base.orderType,
          customer: base.customer,
          items: base.items,
        ),
    ];
    final alert = OnlineOrderAlertState(
      waiting: orders,
      alerting: style != 'strip',
      enabled: !muted,
      soundBlocked: blocked,
      quietUntil: now.add(const Duration(seconds: 100)),
    );

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            Column(
              children: [
                if (style == 'banner')
                  OnlineOrderAlertBanner(
                    alert: alert,
                    currencySymbol: 'GH₵',
                    onView: () {},
                    onLater: () {},
                    onUnmute: () {},
                  ),
                if (style == 'strip')
                  OnlineOrderWaitingStrip(alert: alert, onView: () {}),
                const Expanded(child: _FakeTill()),
              ],
            ),
            if (style == 'popup')
              OnlineOrderAlertPopup(
                orders: orders,
                currencySymbol: 'GH₵',
                muted: muted,
                soundBlocked: blocked,
                onView: () {},
                onLater: () {},
                onUnmute: () {},
              ),
          ],
        ),
      ),
    );
  }
}

/// A stand-in for the selling screen behind the alert.
class _FakeTill extends StatelessWidget {
  const _FakeTill();

  @override
  Widget build(BuildContext context) {
    const names = [
      'Jollof rice', 'Fried rice', 'Waakye', 'Banku & tilapia',
      'Kelewele', 'Chicken wings', 'Sobolo', 'Pizza slice',
    ];
    return Container(
      color: AppColors.cream50,
      padding: const EdgeInsets.all(12),
      child: GridView.count(
        crossAxisCount: MediaQuery.sizeOf(context).width < 600 ? 2 : 4,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 1.1,
        children: [
          for (final n in names)
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.cream200),
              ),
              padding: const EdgeInsets.all(12),
              alignment: Alignment.bottomLeft,
              child: Text(n,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
        ],
      ),
    );
  }
}
