import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../application/customer_display_snapshot.dart';

/// Pure, data-driven customer-facing display. Renders the active order (line
/// items + running total) at a glanceable size, or a welcome state when idle.
///
/// It has NO platform dependency and reads nothing from providers, so it can be
/// reused unchanged by: the real secondary Android display (fed over the
/// Presentation data channel), the in-app rotatable preview, and any test route.
class CustomerDisplayView extends StatelessWidget {
  const CustomerDisplayView({super.key, required this.snapshot, this.compact = false});

  final CustomerDisplaySnapshot snapshot;

  /// When true, paddings/type scale down for the small preview mock. The real
  /// second screen uses the full (false) scale.
  final bool compact;

  double get _scale => compact ? 0.5 : 1.0;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [AppColors.cream50, AppColors.cream200],
        ),
      ),
      child: Column(
        children: [
          _header(),
          Expanded(
            child: snapshot.isIdle ? _idle() : _order(),
          ),
          if (!snapshot.isIdle) _total(),
        ],
      ),
    );
  }

  Widget _header() {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
          horizontal: 28 * _scale, vertical: 18 * _scale),
      decoration: const BoxDecoration(color: AppColors.brand500),
      child: Row(
        children: [
          if ((snapshot.logo ?? '').isNotEmpty) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(10 * _scale),
              child: CachedNetworkImage(
                imageUrl: snapshot.logo!,
                width: 48 * _scale,
                height: 48 * _scale,
                fit: BoxFit.cover,
                errorWidget: (_, __, ___) => const SizedBox.shrink(),
              ),
            ),
            SizedBox(width: 14 * _scale),
          ],
          Expanded(
            child: Text(
              snapshot.storeName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 26 * _scale,
                letterSpacing: 0.2,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _idle() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.storefront_rounded,
              size: 72 * _scale, color: AppColors.brand400),
          SizedBox(height: 16 * _scale),
          Text(
            'Welcome',
            style: TextStyle(
              fontSize: 40 * _scale,
              fontWeight: FontWeight.w800,
              color: AppColors.charcoal900,
            ),
          ),
          SizedBox(height: 6 * _scale),
          Text(
            'Thank you for shopping with us',
            style: TextStyle(
              fontSize: 17 * _scale,
              color: AppColors.charcoal500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _order() {
    return ListView.separated(
      padding: EdgeInsets.symmetric(
          horizontal: 28 * _scale, vertical: 18 * _scale),
      itemCount: snapshot.lines.length,
      separatorBuilder: (_, __) =>
          Divider(height: 1, color: AppColors.cream400.withValues(alpha: 0.6)),
      itemBuilder: (_, i) {
        final l = snapshot.lines[i];
        return Padding(
          padding: EdgeInsets.symmetric(vertical: 12 * _scale),
          child: Row(
            children: [
              Container(
                width: 34 * _scale,
                height: 34 * _scale,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.brand100,
                  borderRadius: BorderRadius.circular(8 * _scale),
                ),
                child: Text(
                  '${l.quantity}',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 16 * _scale,
                    color: AppColors.brand700,
                  ),
                ),
              ),
              SizedBox(width: 14 * _scale),
              Expanded(
                child: Text(
                  l.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 19 * _scale,
                    fontWeight: FontWeight.w600,
                    color: AppColors.charcoal900,
                  ),
                ),
              ),
              SizedBox(width: 12 * _scale),
              Text(
                Formatters.money(l.lineTotal, symbol: snapshot.currencySymbol),
                style: TextStyle(
                  fontSize: 19 * _scale,
                  fontWeight: FontWeight.w700,
                  color: AppColors.charcoal900,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _total() {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
          horizontal: 28 * _scale, vertical: 22 * _scale),
      decoration: BoxDecoration(
        color: AppColors.sage500,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 12,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            'TOTAL',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.85),
              fontWeight: FontWeight.w700,
              fontSize: 20 * _scale,
              letterSpacing: 1.5,
            ),
          ),
          Text(
            Formatters.money(snapshot.subtotal, symbol: snapshot.currencySymbol),
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w800,
              fontSize: 34 * _scale,
            ),
          ),
        ],
      ),
    );
  }
}
