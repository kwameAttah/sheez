import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/formatters.dart';
import '../application/storefront_providers.dart';
import '../data/storefront_models.dart';
import '../data/storefront_repository.dart';
import 'storefront_theme.dart';
import 'storefront_widgets.dart';

/// Live tracking for one placed order, keyed by store slug + order number.
final _orderTrackingProvider = FutureProvider.autoDispose
    .family<OrderTrackingResponse, ({String slug, String orderNumber})>(
      (ref, args) => ref
          .watch(storefrontRepositoryProvider)
          .trackOrder(args.slug, args.orderNumber),
    );

/// One step of the fulfilment timeline. Order matters — index is the progress
/// position used to decide completed / current / future.
enum _Step {
  pending('PENDING', 'Order placed'),
  confirmed('CONFIRMED', 'Confirmed'),
  preparing('PREPARING', 'Preparing'),
  ready('READY', 'Ready'),
  dispatched('DISPATCHED', 'On the way'),
  delivered('DELIVERED', 'Delivered');

  const _Step(this.status, this.label);
  final String status;
  final String label;
}

/// Screen 5 of the storefront — the live order timeline (mirrors the "Tracking"
/// frame in `design/storefront-prototype.html`).
class TrackingView extends ConsumerWidget {
  const TrackingView({
    super.key,
    required this.slug,
    required this.orderNumber,
    this.onBack,
  });

  final String slug;
  final String orderNumber;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final brand = BrandScope.of(context);
    final args = (slug: slug, orderNumber: orderNumber);
    final tracking = ref.watch(_orderTrackingProvider(args));
    final symbol = ref
        .watch(storeBrandingProvider(slug))
        .maybeWhen(data: (b) => b.currencySymbol, orElse: () => '₵');

    return ColoredBox(
      color: Sf.cream50,
      child: SafeArea(
        // Capped like the pre-order tracking (560) so the timeline doesn't
        // stretch on desktop.
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Header(orderNumber: orderNumber, onBack: onBack),
                Expanded(
                  child: tracking.when(
                    loading: () => Center(
                      child: CircularProgressIndicator(
                        valueColor: AlwaysStoppedAnimation(brand.brand500),
                      ),
                    ),
                    error: (_, __) => _ErrorState(
                      onRetry: () =>
                          ref.invalidate(_orderTrackingProvider(args)),
                    ),
                    data: (data) =>
                        _TrackingBody(tracking: data, symbol: symbol),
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

class _Header extends StatelessWidget {
  const _Header({required this.orderNumber, this.onBack});

  final String orderNumber;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
    child: Row(
      children: [
        if (onBack != null) ...[
          _BackButton(onPressed: onBack!),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: Text(
            'Order $orderNumber',
            style: Sf.display(18),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    ),
  );
}

class _BackButton extends StatelessWidget {
  const _BackButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Material(
    color: Sf.surface,
    borderRadius: BorderRadius.circular(12),
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onPressed,
      child: Container(
        width: 38,
        height: 38,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Sf.cream200),
        ),
        child: const Icon(
          Icons.chevron_left_rounded,
          color: Sf.ink700,
          size: 26,
        ),
      ),
    ),
  );
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(26),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.wifi_off_rounded, color: Sf.ink400, size: 40),
          const SizedBox(height: 14),
          Text(
            "We couldn't load your order.",
            textAlign: TextAlign.center,
            style: Sf.display(18),
          ),
          const SizedBox(height: 6),
          Text(
            'Check your connection and try again.',
            textAlign: TextAlign.center,
            style: Sf.body(13.5, color: Sf.ink600, height: 1.5),
          ),
          const SizedBox(height: 20),
          SfPrimaryButton(label: 'Try again', onPressed: onRetry),
        ],
      ),
    ),
  );
}

class _TrackingBody extends StatelessWidget {
  const _TrackingBody({required this.tracking, required this.symbol});

  final OrderTrackingResponse tracking;
  final String symbol;

  bool get _cancelled => tracking.status.toUpperCase() == 'CANCELLED';

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
    children: [
      Text(
        _cancelled ? 'Order cancelled' : _statusHeadline(tracking.status),
        style: Sf.display(21),
      ),
      const SizedBox(height: 18),
      if (_cancelled)
        _CancelledCard(orderType: tracking.orderType)
      else
        _Timeline(tracking: tracking),
      const SizedBox(height: 22),
      _SummaryCard(tracking: tracking, symbol: symbol),
    ],
  );

  /// Humanize a status into a present-tense headline (e.g. PREPARING →
  /// "Preparing your order").
  String _statusHeadline(String status) {
    switch (status.toUpperCase()) {
      case 'PENDING':
        return 'Order received';
      case 'CONFIRMED':
        return 'Order confirmed';
      case 'PREPARING':
        return 'Preparing your order';
      case 'READY':
        return tracking.orderType == StoreOrderType.delivery
            ? 'Ready to dispatch'
            : 'Ready for pickup';
      case 'DISPATCHED':
        return 'On the way';
      case 'DELIVERED':
        return tracking.orderType == StoreOrderType.delivery
            ? 'Delivered'
            : 'Order complete';
      default:
        return 'Order in progress';
    }
  }
}

class _Timeline extends StatelessWidget {
  const _Timeline({required this.tracking});

  final OrderTrackingResponse tracking;

  /// Map the current status to a progress index along [_Step.values].
  int get _progress {
    final i = _Step.values.indexWhere(
      (s) => s.status == tracking.status.toUpperCase(),
    );
    return i < 0 ? 0 : i;
  }

  /// Timestamp to show beneath a step, when we have one.
  DateTime? _timeFor(_Step step) {
    switch (step) {
      case _Step.pending:
        return tracking.createdAt;
      case _Step.confirmed:
        return tracking.confirmedAt;
      case _Step.preparing:
        return tracking.preparingAt;
      case _Step.ready:
        return tracking.readyAt;
      case _Step.dispatched:
        return tracking
            .deliveredAt; // dispatch precedes delivery; best signal we have
      case _Step.delivered:
        return tracking.deliveredAt;
    }
  }

  @override
  Widget build(BuildContext context) {
    final progress = _progress;
    final steps = _Step.values;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < steps.length; i++)
          _TimelineNode(
            label: steps[i].label,
            time: _timeFor(steps[i]),
            state: i < progress
                ? _NodeState.done
                : i == progress
                ? _NodeState.now
                : _NodeState.future,
            isLast: i == steps.length - 1,
            // The connector below a node is "done" once the next node is reached.
            connectorDone: i < progress,
          ),
      ],
    );
  }
}

enum _NodeState { done, now, future }

class _TimelineNode extends StatelessWidget {
  const _TimelineNode({
    required this.label,
    required this.time,
    required this.state,
    required this.isLast,
    required this.connectorDone,
  });

  final String label;
  final DateTime? time;
  final _NodeState state;
  final bool isLast;
  final bool connectorDone;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final isFuture = state == _NodeState.future;
    final subtitle = switch (state) {
      _NodeState.now when time == null => 'In progress…',
      _ when time != null => Formatters.time(time!),
      _ => null,
    };

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              _Node(state: state),
              if (!isLast)
                Expanded(
                  child: Container(
                    width: 2,
                    margin: const EdgeInsets.symmetric(vertical: 2),
                    color: connectorDone ? brand.brand400 : Sf.cream200,
                  ),
                ),
            ],
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 3, bottom: 22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: Sf.body(
                      14.5,
                      weight: FontWeight.w600,
                      color: isFuture ? Sf.ink400 : Sf.ink900,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle, style: Sf.body(12, color: Sf.ink400)),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Node extends StatelessWidget {
  const _Node({required this.state});

  final _NodeState state;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    switch (state) {
      case _NodeState.done:
        return Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: brand.brand500,
          ),
          child: const Icon(Icons.check_rounded, color: Colors.white, size: 16),
        );
      case _NodeState.now:
        return const _PulsingNode();
      case _NodeState.future:
        return Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Sf.surface,
            border: Border.all(color: Sf.cream300, width: 2),
          ),
        );
    }
  }
}

/// The current step: a brand-ringed node with a softly pulsing halo (the
/// prototype's `@keyframes pulse`).
class _PulsingNode extends StatefulWidget {
  const _PulsingNode();

  @override
  State<_PulsingNode> createState() => _PulsingNodeState();
}

class _PulsingNodeState extends State<_PulsingNode>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return SizedBox(
      width: 28,
      height: 28,
      child: Stack(
        alignment: Alignment.center,
        children: [
          AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final t = _controller.value;
              return Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: brand.brand500.withValues(
                        alpha: (0.5 * (1 - t)).clamp(0.0, 1.0),
                      ),
                      blurRadius: 0,
                      spreadRadius: 9 * t,
                    ),
                  ],
                ),
              );
            },
          ),
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: brand.brand50,
              border: Border.all(color: brand.brand500, width: 2),
            ),
            alignment: Alignment.center,
            child: Container(
              width: 11,
              height: 11,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: brand.brand500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CancelledCard extends StatelessWidget {
  const _CancelledCard({required this.orderType});

  final StoreOrderType orderType;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: Sf.danger.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(Sf.radiusCard),
      border: Border.all(color: Sf.danger.withValues(alpha: 0.25)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.cancel_rounded, color: Sf.danger, size: 26),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'This order was cancelled',
                style: Sf.body(15, weight: FontWeight.w600, color: Sf.danger),
              ),
              const SizedBox(height: 4),
              Text(
                'If this looks wrong, please contact the store.',
                style: Sf.body(13, color: Sf.ink600, height: 1.45),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.tracking, required this.symbol});

  final OrderTrackingResponse tracking;
  final String symbol;

  @override
  Widget build(BuildContext context) => SfCard(
    child: Column(
      children: [
        for (final item in tracking.items)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${item.name} × ${item.quantity}',
                    style: Sf.body(13.5, color: Sf.ink600),
                  ),
                ),
                SfPriceText(
                  item.total,
                  symbol: symbol,
                  size: 13.5,
                  color: Sf.ink600,
                ),
              ],
            ),
          ),
        const SizedBox(height: 6),
        _SummaryRow(
          label: 'Subtotal',
          amount: tracking.subtotal,
          symbol: symbol,
        ),
        if (tracking.deliveryFee > 0)
          _SummaryRow(
            label: 'Delivery',
            amount: tracking.deliveryFee,
            symbol: symbol,
          ),
        if (tracking.tax > 0)
          _SummaryRow(label: 'Tax', amount: tracking.tax, symbol: symbol),
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Container(
            padding: const EdgeInsets.only(top: 10),
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: Sf.cream100)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Total',
                    style: Sf.body(
                      14,
                      weight: FontWeight.w600,
                      color: Sf.ink900,
                    ),
                  ),
                ),
                SfPriceText(tracking.total, symbol: symbol, size: 16),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({
    required this.label,
    required this.amount,
    required this.symbol,
  });

  final String label;
  final double amount;
  final String symbol;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Expanded(
          child: Text(label, style: Sf.body(14, color: Sf.ink600)),
        ),
        SfPriceText(
          amount,
          symbol: symbol,
          size: 14,
          color: Sf.ink600,
          weight: FontWeight.w500,
        ),
      ],
    ),
  );
}
