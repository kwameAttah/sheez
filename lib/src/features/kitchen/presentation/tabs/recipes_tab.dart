import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/api_exception.dart';
import '../../../../core/network/api_response.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/async_value_view.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../../../models/kitchen.dart';
import '../../../../models/product.dart';
import '../../../../models/recipe.dart';
import '../../../products/data/products_repository.dart';
import '../../../../core/widgets/searchable_picker.dart';
import '../../data/kitchen_repository.dart';

class RecipesTab extends ConsumerStatefulWidget {
  const RecipesTab({super.key});

  @override
  ConsumerState<RecipesTab> createState() => _RecipesTabState();
}

class _RecipesTabState extends ConsumerState<RecipesTab> {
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
      ref.read(recipeSearchProvider.notifier).state = value.trim();
      ref.read(recipePageProvider.notifier).state = 1; // new filter → page 1
    });
  }

  @override
  Widget build(BuildContext context) {
    final recipes = ref.watch(recipesProvider);

    // Jump back to the top whenever the page number changes.
    ref.listen<int>(recipePageProvider, (prev, next) {
      if (prev != next && _scroll.hasClients) {
        _scroll.animateTo(0,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });

    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _create(context),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Recipe'),
      ),
      // A bottom bar, so the FAB floats above the pager instead of over it.
      bottomNavigationBar: const _RecipesPager(),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: TextField(
              controller: _controller,
              onChanged: _onChanged,
              decoration: InputDecoration(
                hintText: 'Search recipes by name',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _controller.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () {
                          _controller.clear();
                          ref.read(recipeSearchProvider.notifier).state = '';
                          ref.read(recipePageProvider.notifier).state = 1;
                        },
                      ),
              ),
            ),
          ),
          Expanded(
            child: AsyncValueView<Paginated<Recipe>>(
              value: recipes,
              onRetry: () => ref.invalidate(recipesProvider),
              isEmpty: (d) => d.items.isEmpty,
              empty: const EmptyState(
                title: 'No recipes found',
                message: 'Try a different search, or tap "Recipe" to add one.',
                icon: Icons.menu_book_outlined,
              ),
              data: (page) => ListView.separated(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 96),
                itemCount: page.items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, i) => _RecipeTile(recipe: page.items[i]),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _create(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const _RecipeEditor(),
    );
  }
}

/// Prev / "Page X of Y" / Next bar pinned under the recipes list. Hidden when
/// there's only a single page. Mirrors the Products page pager.
class _RecipesPager extends ConsumerWidget {
  const _RecipesPager();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pagination = ref.watch(recipesProvider).valueOrNull?.pagination;
    if (pagination == null || pagination.totalPages <= 1) {
      return const SizedBox.shrink();
    }
    void go(int page) => ref.read(recipePageProvider.notifier).state = page;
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

/// Minimal recipe creator: name, the product it's sold as, the yield (portions
/// per cook), and the raw ingredients one cook uses — enough to model
/// "1 bag of rice → 25 plates" so batches deduct correctly.
class _RecipeEditor extends ConsumerStatefulWidget {
  const _RecipeEditor({this.existing});
  final Recipe? existing;

  @override
  ConsumerState<_RecipeEditor> createState() => _RecipeEditorState();
}

class _IngredientLine {
  Ingredient? ingredient;
  final qty = TextEditingController();
  void dispose() => qty.dispose();
}

class _RecipeEditorState extends ConsumerState<_RecipeEditor> {
  Product? _product;
  late final List<_IngredientLine> _lines = _initLines();
  bool _saving = false;
  String? _error;

  static String _numY(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  /// Prefill ingredient lines from an existing recipe. Sub-recipe lines (no
  /// ingredientId) aren't editable here and are skipped.
  List<_IngredientLine> _initLines() {
    final ex = widget.existing;
    if (ex == null) return [_IngredientLine()];
    final lines = <_IngredientLine>[];
    for (final ri in ex.ingredients) {
      final iid = ri.ingredientId;
      if (iid == null) continue;
      final line = _IngredientLine();
      line.ingredient = Ingredient(
        id: iid,
        name: ri.ingredientName ?? ri.name,
        unit: ri.unit,
        costPerUnit: 0,
        isActive: true,
      );
      line.qty.text = _numY(ri.quantity);
      lines.add(line);
    }
    return lines.isEmpty ? [_IngredientLine()] : lines;
  }

  @override
  void dispose() {
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final lines = _lines
        .where((l) =>
            l.ingredient != null &&
            (double.tryParse(l.qty.text.trim()) ?? 0) > 0)
        .toList();
    final productId = _product?.id ?? widget.existing?.productId;
    if (productId == null) {
      setState(() => _error = 'Choose the menu product this recipe is for.');
      return;
    }
    if (lines.isEmpty) {
      setState(() => _error = 'Add at least one ingredient with a quantity.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final ingredients = [
        for (final l in lines)
          (
            ingredientId: l.ingredient!.id,
            quantity: double.parse(l.qty.text.trim()),
            unit: l.ingredient!.unit,
          ),
      ];
      final repo = ref.read(kitchenRepositoryProvider);
      if (widget.existing == null) {
        await repo.createRecipe(
          productId: productId,
          ingredients: ingredients,
        );
      } else {
        await repo.updateRecipe(
          widget.existing!.id,
          productId: productId,
          ingredients: ingredients,
        );
        ref.invalidate(_recipeDetailProvider(widget.existing!.id));
      }
      ref.invalidate(recipesProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ingredients =
        ref.watch(ingredientsProvider).valueOrNull?.items ?? const <Ingredient>[];
    final products = ref.watch(_recipeProductsProvider).valueOrNull ?? const [];

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      maxChildSize: 0.95,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: EdgeInsets.only(
            left: 20,
            right: 20,
            top: 20,
            bottom: MediaQuery.of(context).viewInsets.bottom + 24),
        children: [
          Text(widget.existing == null ? 'New recipe' : 'Edit recipe',
              style: AppTypography.display(size: 22)),
          const SizedBox(height: 4),
          const Text(
            'Pick the menu product, then list what one of it uses. Selling it '
            'takes those ingredients out of inventory.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 16),
          if (_error != null) ...[
            Text(_error!, style: const TextStyle(color: AppColors.danger)),
            const SizedBox(height: 12),
          ],
          SearchablePickerField(
            label: 'Sold as (menu product)',
            value: _product?.name ?? widget.existing?.productName,
            hint: 'Choose product',
            onTap: () async {
              final picked = await showSearchablePicker<Product>(
                context: context,
                title: 'Sold as (menu product)',
                items: products,
                labelOf: (p) => p.name,
                detailOf: (p) => p.sku ?? '',
                selected: _product,
              );
              if (picked != null) setState(() => _product = picked);
            },
          ),
          const SizedBox(height: 18),
          Text('Ingredients used per cook',
              style: AppTypography.display(size: 15)),
          const SizedBox(height: 8),
          for (var i = 0; i < _lines.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: SearchablePickerField(
                      label: 'Ingredient',
                      value: _lines[i].ingredient == null
                          ? null
                          : '${_lines[i].ingredient!.name} '
                              '(${_lines[i].ingredient!.unit.label})',
                      onTap: () async {
                        final picked = await showSearchablePicker<Ingredient>(
                          context: context,
                          title: 'Ingredient',
                          items: ingredients,
                          labelOf: (ing) => '${ing.name} (${ing.unit.label})',
                          selected: _lines[i].ingredient,
                        );
                        if (picked != null) {
                          setState(() => _lines[i].ingredient = picked);
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: TextField(
                      controller: _lines[i].qty,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      decoration: InputDecoration(
                        labelText: 'Qty',
                        suffixText: _lines[i].ingredient?.unit.label,
                      ),
                    ),
                  ),
                  if (_lines.length > 1)
                    IconButton(
                      icon: const Icon(Icons.remove_circle_outline,
                          size: 20, color: AppColors.charcoal400),
                      onPressed: () => setState(() {
                        _lines.removeAt(i).dispose();
                      }),
                    ),
                ],
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _lines.add(_IngredientLine())),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Add ingredient'),
            ),
          ),
          const SizedBox(height: 16),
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
                  : Text(widget.existing == null
                      ? 'Create recipe'
                      : 'Save changes'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Active products for the "sold as" picker. Fetches the whole menu (name
/// order) so nothing is missing from the searchable sheet — a 100-item cap
/// silently hid the tail of larger menus.
final _recipeProductsProvider =
    FutureProvider.autoDispose<List<Product>>((ref) async {
  final page = await ref
      .watch(productsRepositoryProvider)
      .list(const ProductFilters(page: 1, limit: 500));
  return page.items;
});

class _RecipeTile extends ConsumerWidget {
  const _RecipeTile({required this.recipe});
  final Recipe recipe;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: (_) => _RecipeDetail(recipeId: recipe.id),
      ),
      child: Container(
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
                    Flexible(
                      child: Text(recipe.name,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(width: 8),
                    if (recipe.isSemiFinished)
                      const StatusChip('Semi', tone: StatusTone.info),
                  ]),
                  const SizedBox(height: 3),
                  Text(
                    '${recipe.ingredients.length} ingredients',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal500),
                  ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.edit_outlined, size: 20),
              tooltip: 'Edit recipe',
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                backgroundColor: Colors.white,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                ),
                builder: (_) => _RecipeEditor(existing: recipe),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RecipeDetail extends ConsumerWidget {
  const _RecipeDetail({required this.recipeId});
  final String recipeId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recipe = ref.watch(_recipeDetailProvider(recipeId));
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.92,
      builder: (context, controller) => AsyncValueView<Recipe>(
        value: recipe,
        onRetry: () => ref.invalidate(_recipeDetailProvider(recipeId)),
        data: (r) => ListView(
          controller: controller,
          padding: const EdgeInsets.all(20),
          children: [
            Text(r.name, style: AppTypography.display(size: 22)),
            if (r.productName != null)
              Text('Sold as ${r.productName}',
                  style: const TextStyle(color: AppColors.charcoal500)),
            const Divider(height: 28),
            Text('Ingredients', style: AppTypography.display(size: 16)),
            const SizedBox(height: 8),
            for (final ing in r.ingredients)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(child: Text(ing.name)),
                    Text(
                        '${ing.quantity.toStringAsFixed(ing.quantity % 1 == 0 ? 0 : 2)} ${ing.unit.label}',
                        style: const TextStyle(color: AppColors.charcoal500)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

final _recipeDetailProvider =
    FutureProvider.autoDispose.family<Recipe, String>((ref, id) {
  return ref.watch(kitchenRepositoryProvider).getRecipe(id);
});
