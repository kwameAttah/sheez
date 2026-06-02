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
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const _CouponEditor(),
    );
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
              ],
            ),
          ),
          PopupMenuButton<CouponStatus>(
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (s) => _setStatus(context, ref, s),
            itemBuilder: (_) => [
              for (final s in [
                CouponStatus.active,
                CouponStatus.paused,
                CouponStatus.archived,
              ])
                PopupMenuItem(value: s, child: Text('Mark ${s.label}')),
            ],
          ),
        ],
      ),
    );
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

class _CouponEditor extends ConsumerStatefulWidget {
  const _CouponEditor();

  @override
  ConsumerState<_CouponEditor> createState() => _CouponEditorState();
}

class _CouponEditorState extends ConsumerState<_CouponEditor> {
  final _code = TextEditingController();
  final _name = TextEditingController();
  final _value = TextEditingController();
  CouponType _type = CouponType.percentage;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    _name.dispose();
    _value.dispose();
    super.dispose();
  }

  bool get _needsValue =>
      _type == CouponType.percentage || _type == CouponType.fixedAmount;

  Future<void> _save() async {
    if (_code.text.trim().isEmpty || _name.text.trim().isEmpty) {
      setState(() => _error = 'Code and name are required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(couponsRepositoryProvider).create(
            code: _code.text.trim().toUpperCase(),
            name: _name.text.trim(),
            type: _type,
            value: double.tryParse(_value.text.trim()) ?? 0,
          );
      ref.invalidate(couponsListProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('New coupon', style: AppTypography.display(size: 22)),
          const SizedBox(height: 16),
          if (_error != null) ...[
            Text(_error!, style: const TextStyle(color: AppColors.danger)),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _code,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(labelText: 'Code (e.g. SAVE10)'),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Name'),
          ),
          const SizedBox(height: 14),
          InputDecorator(
            decoration: const InputDecoration(labelText: 'Type'),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<CouponType>(
                isExpanded: true,
                value: _type,
                items: [
                  for (final t in CouponType.values)
                    DropdownMenuItem(value: t, child: Text(t.label)),
                ],
                onChanged: (v) => setState(() => _type = v ?? _type),
              ),
            ),
          ),
          if (_needsValue) ...[
            const SizedBox(height: 14),
            TextField(
              controller: _value,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: _type == CouponType.percentage
                    ? 'Percentage off'
                    : 'Amount off',
                suffixText: _type == CouponType.percentage ? '%' : null,
                prefixText: _type == CouponType.fixedAmount ? '₵ ' : null,
              ),
            ),
          ],
          const SizedBox(height: 22),
          SizedBox(
            height: 50,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      height: 22,
                      width: 22,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.4, color: Colors.white))
                  : const Text('Create coupon'),
            ),
          ),
        ],
      ),
    );
  }
}
