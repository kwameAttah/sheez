import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../models/delivery.dart';
import '../../../models/enums.dart';
import '../../../models/sale.dart';
import '../../../models/store_settings.dart';
import '../../pos/application/online_order_alert_controller.dart';
import '../../pos/presentation/online_order_alarm_bar.dart';
import '../../pos/presentation/online_order_alert_popup.dart';

/// Settings → POS → New-order alerts: Banner or Pop-up, each shown as a small
/// picture of the till, with a "Preview" that opens the real thing.
class AlertStylePicker extends StatelessWidget {
  const AlertStylePicker({
    super.key,
    required this.value,
    required this.onChanged,
    this.currencySymbol = '₵',
  });

  final OnlineOrderAlertStyle value;
  final ValueChanged<OnlineOrderAlertStyle> onChanged;
  final String currencySymbol;

  static const _blurb = {
    OnlineOrderAlertStyle.banner:
        'A red bar across the top. Selling carries on underneath.',
    OnlineOrderAlertStyle.popup:
        'Covers the screen until someone answers it. Best for a busy '
            'counter where orders get missed.',
  };

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'How the POS gets your attention',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: AppColors.charcoal900,
          ),
        ),
        const SizedBox(height: 2),
        const Text(
          'On every screen of the app, for everyone who can use the POS.',
          style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, c) {
            final cards = [
              for (final s in OnlineOrderAlertStyle.values)
                _StyleCard(
                  style: s,
                  blurb: _blurb[s]!,
                  selected: s == value,
                  onTap: () => onChanged(s),
                ),
            ];
            if (c.maxWidth < 440) {
              return Column(
                children: [
                  cards[0],
                  const SizedBox(height: 10),
                  cards[1],
                ],
              );
            }
            // No IntrinsicHeight here: on web it under-measures text and clips
            // the last line (see the Settings menu cards).
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: cards[0]),
                const SizedBox(width: 12),
                Expanded(child: cards[1]),
              ],
            );
          },
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => showAlertPreview(context, value, currencySymbol),
            icon: const Icon(Icons.visibility_outlined, size: 18),
            label: Text('Preview the ${value.label.toLowerCase()}'),
          ),
        ),
      ],
    );
  }
}

class _StyleCard extends StatelessWidget {
  const _StyleCard({
    required this.style,
    required this.blurb,
    required this.selected,
    required this.onTap,
  });

  final OnlineOrderAlertStyle style;
  final String blurb;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      button: true,
      label: '${style.label} alert',
      child: Material(
        color: selected ? AppColors.brand50 : Colors.white,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: selected ? AppColors.brand600 : AppColors.cream300,
                width: selected ? 2 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _MiniTill(style: style),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(
                      selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 20,
                      color:
                          selected ? AppColors.brand600 : AppColors.charcoal400,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      style.label,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 15,
                        color: AppColors.charcoal900,
                      ),
                    ),
                    if (style == OnlineOrderAlertStyle.banner) ...[
                      const SizedBox(width: 6),
                      const Flexible(
                        child: Text(
                          'original',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.charcoal500,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  blurb,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.charcoal600,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A small, static drawing of the till with the alert on it.
class _MiniTill extends StatelessWidget {
  const _MiniTill({required this.style});
  final OnlineOrderAlertStyle style;

  @override
  Widget build(BuildContext context) {
    Widget tile() => Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: AppColors.cream300),
          ),
        );
    final grid = Padding(
      padding: const EdgeInsets.all(6),
      child: Column(
        children: [
          for (var r = 0; r < 2; r++) ...[
            if (r > 0) const SizedBox(height: 5),
            Expanded(
              child: Row(
                children: [
                  for (var i = 0; i < 4; i++) ...[
                    if (i > 0) const SizedBox(width: 5),
                    Expanded(child: tile()),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
    Widget line(double w, Color c) => Container(
          width: w,
          height: 4,
          decoration: BoxDecoration(
            color: c,
            borderRadius: BorderRadius.circular(2),
          ),
        );

    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Container(
        height: 96,
        color: AppColors.cream100,
        child: style == OnlineOrderAlertStyle.banner
            ? Column(
                children: [
                  Container(
                    height: 22,
                    margin: const EdgeInsets.fromLTRB(6, 6, 6, 0),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [AppColors.danger, AppColors.brand600],
                      ),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.notifications_active_rounded,
                            size: 12, color: Colors.white),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: line(46, Colors.white70),
                          ),
                        ),
                        Container(
                          width: 18,
                          height: 10,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(child: grid),
                ],
              )
            : Stack(
                fit: StackFit.expand,
                children: [
                  grid,
                  Container(color: const Color(0x8C161210)),
                  Center(
                    child: Container(
                      width: 78,
                      height: 70,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          Container(
                            height: 20,
                            decoration: const BoxDecoration(
                              gradient: LinearGradient(
                                colors: [AppColors.brand500, AppColors.danger],
                              ),
                            ),
                            child: const Center(
                              child: Icon(Icons.notifications_active_rounded,
                                  size: 12, color: Colors.white),
                            ),
                          ),
                          const SizedBox(height: 6),
                          line(54, AppColors.charcoal200),
                          const SizedBox(height: 4),
                          line(40, AppColors.cream400),
                          const Spacer(),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Container(
                                    height: 10,
                                    decoration: BoxDecoration(
                                      border: Border.all(
                                          color: AppColors.charcoal200),
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Container(
                                    height: 10,
                                    decoration: BoxDecoration(
                                      color: AppColors.brand600,
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// A made-up order for the preview, so a shop sees the alert before an order
/// ever arrives. Never sent anywhere.
DeliveryOrder sampleAlertOrder(DateTime now) => DeliveryOrder(
      id: 'preview',
      orderNumber: '#123456',
      deliveryAddress: '',
      channel: OrderChannel.online,
      status: DeliveryOrderStatus.pending,
      subtotal: 85,
      deliveryFee: 0,
      total: 85,
      paymentMethod: PaymentMethod.mobileMoney,
      paymentStatus: PaymentStatus.completed,
      createdAt: now.subtract(const Duration(minutes: 2)),
      orderType: OrderType.delivery,
      customer: const SaleCustomerRef(id: 'preview', name: 'Ama Mensah'),
      items: const [
        DeliveryOrderItem(
          id: 'a',
          productName: 'Jollof rice with chicken',
          quantity: 2,
          unitPrice: 35,
          total: 70,
        ),
        DeliveryOrderItem(
          id: 'b',
          productName: 'Sobolo',
          quantity: 1,
          unitPrice: 15,
          total: 15,
        ),
      ],
    );

/// Opens the real pop-up or banner with [sampleAlertOrder]. No sound, no
/// order: every button just closes it.
Future<void> showAlertPreview(
  BuildContext context,
  OnlineOrderAlertStyle style,
  String currencySymbol,
) {
  final order = sampleAlertOrder(DateTime.now());
  if (style == OnlineOrderAlertStyle.popup) {
    return showGeneralDialog<void>(
      context: context,
      barrierColor: Colors.transparent,
      pageBuilder: (ctx, _, __) => OnlineOrderAlertPopup(
        orders: [order],
        currencySymbol: currencySymbol,
        onView: () => Navigator.of(ctx).pop(),
        onLater: () => Navigator.of(ctx).pop(),
      ),
    );
  }
  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  'The banner sits at the top of every screen:',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.charcoal900,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              OnlineOrderAlertBanner(
                alert: OnlineOrderAlertState(waiting: [order], alerting: true),
                currencySymbol: currencySymbol,
                onView: () => Navigator.of(ctx).pop(),
                onLater: () => Navigator.of(ctx).pop(),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('Close'),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
