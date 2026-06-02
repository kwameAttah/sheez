import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/status_chip.dart';
import '../data/gifts_repository.dart';

class GiftsPage extends ConsumerWidget {
  const GiftsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gifts = ref.watch(giftPackagesProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _create(context, ref),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Package'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Text('Gift packages', style: AppTypography.display(size: 26)),
          ),
          Expanded(
            child: AsyncValueView<Paginated<GiftPackage>>(
              value: gifts,
              onRetry: () => ref.invalidate(giftPackagesProvider),
              isEmpty: (d) => d.items.isEmpty,
              empty: const EmptyState(
                title: 'No gift packages',
                message: 'Bundle products into gift packages to sell.',
                icon: Icons.card_giftcard_outlined,
              ),
              data: (page) => ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 96),
                itemCount: page.items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (_, i) {
                  final g = page.items[i];
                  return Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppColors.cream100),
                    ),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: SizedBox(
                            width: 56,
                            height: 56,
                            child: g.image != null && g.image!.isNotEmpty
                                ? CachedNetworkImage(
                                    imageUrl: g.image!,
                                    fit: BoxFit.cover,
                                    errorWidget: (_, __, ___) => _ph(),
                                    placeholder: (_, __) =>
                                        Container(color: AppColors.cream100),
                                  )
                                : _ph(),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(children: [
                                Flexible(
                                  child: Text(g.name,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w600)),
                                ),
                                const SizedBox(width: 8),
                                if (!g.isActive)
                                  const StatusChip('Inactive',
                                      tone: StatusTone.neutral),
                              ]),
                              const SizedBox(height: 3),
                              Text('${g.itemCount} items',
                                  style: const TextStyle(
                                      fontSize: 12,
                                      color: AppColors.charcoal500)),
                            ],
                          ),
                        ),
                        MoneyText(g.price),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _ph() => Container(
        color: AppColors.cream100,
        child: const Icon(Icons.card_giftcard_rounded, color: AppColors.cream700),
      );

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final name = TextEditingController();
    final price = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New gift package'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Name')),
            const SizedBox(height: 10),
            TextField(
                controller: price,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration:
                    const InputDecoration(labelText: 'Price', prefixText: '₵ ')),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Create')),
        ],
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    try {
      await ref.read(giftsRepositoryProvider).create(
            name: name.text.trim(),
            price: double.tryParse(price.text.trim()) ?? 0,
          );
      ref.invalidate(giftPackagesProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}
