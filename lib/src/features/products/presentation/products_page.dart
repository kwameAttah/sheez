import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/product.dart';
import '../data/products_repository.dart';

class ProductsPage extends ConsumerStatefulWidget {
  const ProductsPage({super.key});

  @override
  ConsumerState<ProductsPage> createState() => _ProductsPageState();
}

class _ProductsPageState extends ConsumerState<ProductsPage> {
  final _controller = TextEditingController();
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      ref.read(productSearchProvider.notifier).state = value.trim();
    });
  }

  @override
  Widget build(BuildContext context) {
    final products = ref.watch(productListProvider);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
          child: Row(
            children: [
              Expanded(
                child: Text('Products', style: AppTypography.display(size: 26)),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
          child: TextField(
            controller: _controller,
            onChanged: _onChanged,
            decoration: InputDecoration(
              hintText: 'Search products by name, SKU or barcode',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _controller.text.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () {
                        _controller.clear();
                        ref.read(productSearchProvider.notifier).state = '';
                      },
                    ),
            ),
          ),
        ),
        Expanded(
          child: AsyncValueView<Paginated<Product>>(
            value: products,
            onRetry: () => ref.invalidate(productListProvider),
            isEmpty: (d) => d.items.isEmpty,
            empty: const EmptyState(
              title: 'No products found',
              message: 'Try a different search, or add products from the web admin.',
              icon: Icons.inventory_2_rounded,
            ),
            data: (page) => RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(productListProvider);
                await ref.read(productListProvider.future);
              },
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                itemCount: page.items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (_, i) => _ProductTile(product: page.items[i]),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ProductTile extends StatelessWidget {
  const _ProductTile({required this.product});
  final Product product;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.cream100),
      ),
      child: Row(
        children: [
          _thumb(),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(product.name,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
                const SizedBox(height: 3),
                Row(
                  children: [
                    if (product.sku != null)
                      Text(product.sku!,
                          style: AppTypography.mono(
                              size: 12, color: AppColors.charcoal500)),
                    if (product.category != null) ...[
                      if (product.sku != null) const SizedBox(width: 8),
                      Text(product.category!.name,
                          style: const TextStyle(
                              fontSize: 12, color: AppColors.charcoal500)),
                    ],
                  ],
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              MoneyText(product.sellingPrice),
              const SizedBox(height: 6),
              if (product.isOutOfStock)
                const StatusChip('Out of stock', tone: StatusTone.danger)
              else if (product.isLowStock)
                StatusChip('${product.quantity.toStringAsFixed(0)} left',
                    tone: StatusTone.warning)
              else
                Text('${product.quantity.toStringAsFixed(0)} in stock',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal500)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _thumb() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: 52,
        height: 52,
        child: product.image != null && product.image!.isNotEmpty
            ? CachedNetworkImage(
                imageUrl: product.image!,
                fit: BoxFit.cover,
                errorWidget: (_, __, ___) => _placeholder(),
                placeholder: (_, __) => Container(color: AppColors.cream100),
              )
            : _placeholder(),
      ),
    );
  }

  Widget _placeholder() => Container(
        color: AppColors.cream100,
        child: const Icon(Icons.fastfood_rounded, color: AppColors.cream700),
      );
}
