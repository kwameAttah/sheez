import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/category.dart';
import '../../../models/product.dart';
import '../../categories/data/categories_repository.dart';
import '../../media/presentation/media_picker.dart';
import '../../publiclinks/data/storefront_design_repository.dart';
import '../../publiclinks/presentation/online_menu_placement_field.dart';
import '../../roles/data/roles_repository.dart';
import '../../settings/data/settings_repository.dart';
import '../data/products_repository.dart';

class ProductsPage extends ConsumerStatefulWidget {
  const ProductsPage({super.key});

  @override
  ConsumerState<ProductsPage> createState() => _ProductsPageState();
}

class _ProductsPageState extends ConsumerState<ProductsPage> {
  final _controller = TextEditingController();
  final _scroll = ScrollController();
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      ref.read(productSearchProvider.notifier).state = value.trim();
      ref.read(productPageProvider.notifier).state = 1; // new filter → page 1
    });
  }

  @override
  Widget build(BuildContext context) {
    final products = ref.watch(productListProvider);
    final perms = ref.watch(permissionsProvider);
    final total = products.valueOrNull?.pagination.total;

    // Jump back to the top whenever the page number changes.
    ref.listen<int>(productPageProvider, (prev, next) {
      if (prev != next && _scroll.hasClients) {
        _scroll.animateTo(0,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Products', style: AppTypography.display(size: 26)),
                    Text(
                      total == null ? ' ' : _countLabel(total),
                      style: const TextStyle(
                          fontSize: 13, color: AppColors.charcoal500),
                    ),
                  ],
                ),
              ),
              if (perms.can('products.create'))
                FilledButton.icon(
                  onPressed: () => _openProductForm(context),
                  icon: const Icon(Icons.add_rounded, size: 20),
                  label: const Text('Add'),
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
                        ref.read(productPageProvider.notifier).state = 1;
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
              message: 'Try a different search, or tap Add to create a product.',
              icon: Icons.inventory_2_rounded,
            ),
            data: (page) => RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(productListProvider);
                await ref.read(productListProvider.future);
              },
              child: ListView.separated(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                itemCount: page.items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (_, i) => InkWell(
                  onTap: perms.can('products.edit')
                      ? () =>
                          _openProductForm(context, product: page.items[i])
                      : null,
                  borderRadius: BorderRadius.circular(16),
                  child: _ProductTile(product: page.items[i]),
                ),
              ),
            ),
          ),
        ),
        const _ProductsPager(),
      ],
    );
  }
}

/// "N products" label shown under the Products title (reflects the active
/// search filter's total, not just the current page).
String _countLabel(int n) => n == 1 ? '1 product' : '$n products';

/// Prev / "Page X of Y" / Next bar pinned under the products list. Hidden when
/// there's only a single page. Mirrors the Sales page pager.
class _ProductsPager extends ConsumerWidget {
  const _ProductsPager();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pagination = ref.watch(productListProvider).valueOrNull?.pagination;
    if (pagination == null || pagination.totalPages <= 1) {
      return const SizedBox.shrink();
    }
    void go(int page) => ref.read(productPageProvider.notifier).state = page;
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: AppColors.cream200)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: SafeArea(
        top: false,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton.icon(
              onPressed:
                  pagination.page > 1 ? () => go(pagination.page - 1) : null,
              icon: const Icon(Icons.chevron_left_rounded),
              label: const Text('Prev'),
            ),
            Text('Page ${pagination.page} of ${pagination.totalPages}',
                style: const TextStyle(color: AppColors.charcoal500)),
            TextButton(
              onPressed:
                  pagination.hasMore ? () => go(pagination.page + 1) : null,
              child: const Row(mainAxisSize: MainAxisSize.min, children: [
                Text('Next'),
                Icon(Icons.chevron_right_rounded),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProductTile extends ConsumerWidget {
  const _ProductTile({required this.product});
  final Product product;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tracked = product.tracksStock(ref.watch(stockTrackingEnabledProvider));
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
              if (!tracked)
                const StatusChip('Not tracked', tone: StatusTone.neutral)
              else if (product.isOutOfStock)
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

/// Opens the create/edit product sheet. Pass [product] to edit, omit to create.
void _openProductForm(BuildContext context, {Product? product}) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _ProductFormSheet(product: product),
  );
}

class _ProductFormSheet extends ConsumerStatefulWidget {
  const _ProductFormSheet({this.product});
  final Product? product;

  @override
  ConsumerState<_ProductFormSheet> createState() => _ProductFormSheetState();
}

class _ProductFormSheetState extends ConsumerState<_ProductFormSheet> {
  late final TextEditingController _name;
  late final TextEditingController _sku;
  late final TextEditingController _barcode;
  late final TextEditingController _cost;
  late final TextEditingController _price;
  late final TextEditingController _qty;
  late final TextEditingController _minStock;
  String? _categoryId;
  String? _imageUrl;
  late bool _giftOnly;
  late bool _trackStock;
  final _menuChoice = OnlineMenuChoice();
  bool _submitting = false;
  String? _error;

  bool get _isEdit => widget.product != null;

  @override
  void initState() {
    super.initState();
    final p = widget.product;
    _name = TextEditingController(text: p?.name ?? '');
    _sku = TextEditingController(text: p?.sku ?? '');
    _barcode = TextEditingController(text: p?.barcode ?? '');
    _cost = TextEditingController(text: p != null ? _fmt(p.costPrice) : '');
    _price = TextEditingController(text: p != null ? _fmt(p.sellingPrice) : '');
    _qty = TextEditingController(text: p != null ? _fmt(p.quantity) : '');
    _minStock = TextEditingController(text: p != null ? _fmt(p.minStock) : '5');
    _categoryId = p?.categoryId;
    _imageUrl = p?.image;
    _giftOnly = p?.giftOnly ?? false;
    _trackStock = p?.trackStock ?? true;
  }

  String _fmt(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  @override
  void dispose() {
    _name.dispose();
    _sku.dispose();
    _barcode.dispose();
    _cost.dispose();
    _price.dispose();
    _qty.dispose();
    _minStock.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final price = double.tryParse(_price.text.trim());
    if (name.isEmpty) {
      setState(() => _error = 'Name is required.');
      return;
    }
    if (price == null) {
      setState(() => _error = 'Enter a valid selling price.');
      return;
    }
    // Gift-only products never reach the online menu, so the section is hidden.
    final menuPlace = _giftOnly ? null : _menuChoice.place;
    if (!_giftOnly && _menuChoice.missingPlace) {
      setState(
        () => _error =
            'Pick where it goes on your online menu, or switch "Add to my online menu" off.',
      );
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final input = <String, dynamic>{
      'name': name,
      'sellingPrice': price,
      'giftOnly': _giftOnly,
      'trackStock': _trackStock,
      if (_sku.text.trim().isNotEmpty) 'sku': _sku.text.trim(),
      if (_barcode.text.trim().isNotEmpty) 'barcode': _barcode.text.trim(),
      if (_cost.text.trim().isNotEmpty)
        'costPrice': double.tryParse(_cost.text.trim()) ?? 0,
      if (_qty.text.trim().isNotEmpty)
        'quantity': double.tryParse(_qty.text.trim()) ?? 0,
      if (_minStock.text.trim().isNotEmpty)
        'minStock': double.tryParse(_minStock.text.trim()) ?? 0,
      if (_categoryId != null) 'categoryId': _categoryId,
      if (_isEdit) 'image': _imageUrl ?? '',
      if (!_isEdit && _imageUrl != null && _imageUrl!.isNotEmpty)
        'image': _imageUrl,
    };
    try {
      final repo = ref.read(productsRepositoryProvider);
      final saved = _isEdit
          ? await repo.update(widget.product!.id, input)
          : await repo.create(input);
      ref.invalidate(productListProvider);
      String? menuNote;
      if (menuPlace != null) {
        try {
          await ref
              .read(storefrontDesignRepositoryProvider)
              .addMenuItem(
                productId: saved.id,
                mainId: menuPlace.mainId,
                subId: menuPlace.subId,
              );
          ref.invalidate(customMenuProvider);
          menuNote = 'Added to your online menu: ${menuPlace.label}.';
        } on ApiException catch (e) {
          // The product IS saved: say so and close, rather than leave the sheet
          // open offering to create it a second time.
          menuNote = 'Saved, but not added to your online menu: ${e.message}';
        }
      }
      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        if (menuNote != null) {
          messenger.showSnackBar(SnackBar(content: Text(menuNote)));
        }
      }
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete product?'),
        content: Text('"${widget.product!.name}" will be removed.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await ref.read(productsRepositoryProvider).deleteProduct(widget.product!.id);
      ref.invalidate(productListProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _pickImage() async {
    final url = await pickMediaUrl(context);
    if (url != null && mounted) setState(() => _imageUrl = url);
  }

  @override
  Widget build(BuildContext context) {
    final categories = ref.watch(categoriesListProvider);
    final perms = ref.watch(permissionsProvider);
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_isEdit ? 'Edit product' : 'New product',
                style: AppTypography.display(size: 22)),
            const SizedBox(height: 16),
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
              const SizedBox(height: 12),
            ],
            // Product image — chosen from the media library (no inline upload).
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    width: 56,
                    height: 56,
                    color: AppColors.cream100,
                    child: (_imageUrl != null && _imageUrl!.isNotEmpty)
                        ? CachedNetworkImage(
                            imageUrl: _imageUrl!,
                            fit: BoxFit.cover,
                            errorWidget: (_, __, ___) => const Icon(
                                Icons.broken_image_rounded,
                                color: AppColors.cream700),
                          )
                        : const Icon(Icons.image_outlined,
                            color: AppColors.cream700),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    (_imageUrl != null && _imageUrl!.isNotEmpty)
                        ? 'Image selected'
                        : 'No image',
                    style: const TextStyle(color: AppColors.charcoal500),
                  ),
                ),
                TextButton(
                  onPressed: _pickImage,
                  child: Text((_imageUrl != null && _imageUrl!.isNotEmpty)
                      ? 'Change'
                      : 'Choose from media'),
                ),
                if (_imageUrl != null && _imageUrl!.isNotEmpty)
                  IconButton(
                    tooltip: 'Remove image',
                    onPressed: () => setState(() => _imageUrl = null),
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name *')),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                  child: TextField(
                      controller: _sku,
                      decoration: const InputDecoration(labelText: 'SKU'))),
              const SizedBox(width: 12),
              Expanded(
                  child: TextField(
                      controller: _barcode,
                      decoration:
                          const InputDecoration(labelText: 'Barcode'))),
            ]),
            const SizedBox(height: 12),
            categories.when(
              data: (cats) => DropdownButtonFormField<String?>(
                initialValue: _categoryId,
                decoration: const InputDecoration(labelText: 'Category'),
                items: [
                  const DropdownMenuItem<String?>(
                      value: null, child: Text('No category')),
                  for (final Category c in cats)
                    DropdownMenuItem<String?>(
                        value: c.id, child: Text(c.name)),
                ],
                onChanged: (v) => setState(() => _categoryId = v),
              ),
              loading: () => const SkeletonField(),
              error: (_, __) => const SizedBox.shrink(),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                  child: TextField(
                      controller: _cost,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      decoration:
                          const InputDecoration(labelText: 'Cost price'))),
              const SizedBox(width: 12),
              Expanded(
                  child: TextField(
                      controller: _price,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      decoration: const InputDecoration(
                          labelText: 'Selling price *'))),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                  child: TextField(
                      controller: _qty,
                      enabled: _trackStock,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      decoration:
                          const InputDecoration(labelText: 'Current stock'))),
              const SizedBox(width: 12),
              Expanded(
                  child: TextField(
                      controller: _minStock,
                      enabled: _trackStock,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      decoration:
                          const InputDecoration(labelText: 'Min stock'))),
            ]),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Track stock'),
              subtitle: const Text(
                  'Reduce stock on sales and show low-stock alerts. Off = always '
                  'sellable, hidden from low-stock.'),
              value: _trackStock,
              onChanged: (v) => setState(() => _trackStock = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Gift only'),
              subtitle:
                  const Text('Only appears in gift packages, not in POS'),
              value: _giftOnly,
              onChanged: (v) => setState(() => _giftOnly = v),
            ),
            if (perms.can('settings.edit') && !_giftOnly)
              OnlineMenuPlacementField(
                choice: _menuChoice,
                productId: widget.product?.id,
                categoryId: _categoryId,
              ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _submitting ? null : _save,
              child: _submitting
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(_isEdit ? 'Save changes' : 'Create product'),
            ),
            if (_isEdit && perms.can('products.delete')) ...[
              const SizedBox(height: 8),
              TextButton(
                onPressed: _submitting ? null : _delete,
                child: const Text('Delete product',
                    style: TextStyle(color: AppColors.danger)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
