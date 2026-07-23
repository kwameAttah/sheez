import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/coupon.dart';
import '../../../models/enums.dart';
import '../data/coupons_repository.dart';
import 'coupon_editor.dart';

class CouponsPage extends ConsumerWidget {
  const CouponsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final coupons = ref.watch(couponsListProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _create(context, ref),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Coupon'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Text('Coupons', style: AppTypography.display(size: 26)),
          ),
          Expanded(
            child: AsyncValueView<Paginated<Coupon>>(
              value: coupons,
              onRetry: () => ref.invalidate(couponsListProvider),
              isEmpty: (d) => d.items.isEmpty,
              empty: const EmptyState(
                title: 'No coupons',
                message: 'Create discount codes to run promotions.',
                icon: Icons.local_offer_outlined,
              ),
              data: (page) => ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 96),
                itemCount: page.items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, i) => _CouponTile(coupon: page.items[i]),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    await showCouponEditor(context);
  }
}

class _CouponTile extends ConsumerWidget {
  const _CouponTile({required this.coupon});
  final Coupon coupon;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tone = switch (coupon.status) {
      CouponStatus.active => StatusTone.success,
      CouponStatus.paused => StatusTone.warning,
      CouponStatus.expired => StatusTone.danger,
      CouponStatus.archived => StatusTone.neutral,
      CouponStatus.draft => StatusTone.info,
    };
    final valueLabel = switch (coupon.type) {
      CouponType.percentage => '${coupon.value.toStringAsFixed(0)}% off',
      CouponType.fixedAmount => '${Formatters.money(coupon.value)} off',
      CouponType.deliveryFee => 'Free delivery',
      CouponType.freeItem => 'Free item',
    };

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.cream100),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Text(coupon.code,
                      style: AppTypography.mono(
                          size: 14, weight: FontWeight.w700)),
                  const SizedBox(width: 8),
                  StatusChip(coupon.status.label, tone: tone),
                ]),
                const SizedBox(height: 3),
                Text('$valueLabel · ${coupon.name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13, color: AppColors.charcoal500)),
                Text('${coupon.currentRedemptions} redeemed',
                    style: const TextStyle(
                        fontSize: 11, color: AppColors.charcoal400)),
                if (_meta() != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(_meta()!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 11, color: AppColors.brand600)),
                  ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (v) {
              if (v == '__edit') {
                showCouponEditor(context, existing: coupon);
              } else {
                _setStatus(context, ref, CouponStatus.values.byName(v));
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: '__edit', child: Text('Edit')),
              const PopupMenuDivider(),
              for (final s in [
                CouponStatus.active,
                CouponStatus.paused,
                CouponStatus.archived,
              ])
                PopupMenuItem(value: s.name, child: Text('Mark ${s.label}')),
            ],
          ),
        ],
      ),
    );
  }

  /// Compact one-liner summarising a coupon's constraints, shown under the tile.
  String? _meta() {
    final parts = <String>[];
    if (coupon.eligibleProductIds.isNotEmpty ||
        coupon.eligibleCategoryIds.isNotEmpty) {
      parts.add('Product-scoped');
    }
    if (coupon.audienceType != CouponAudienceType.all) {
      parts.add(coupon.audienceType.label);
    }
    if (coupon.channel != CouponChannel.all) parts.add(coupon.channel.label);
    if (coupon.endDate != null) {
      parts.add('Ends ${Formatters.date(coupon.endDate!)}');
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Future<void> _setStatus(
      BuildContext context, WidgetRef ref, CouponStatus s) async {
    try {
      await ref.read(couponsRepositoryProvider).setStatus(coupon.id, s);
      ref.invalidate(couponsListProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}
