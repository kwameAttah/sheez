import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/api_response.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/async_value_view.dart';
import '../../../../core/widgets/money_text.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../../../models/recipe.dart';
import '../../data/kitchen_repository.dart';

class RecipesTab extends ConsumerWidget {
  const RecipesTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recipes = ref.watch(recipesProvider);
    return AsyncValueView<Paginated<Recipe>>(
      value: recipes,
      onRetry: () => ref.invalidate(recipesProvider),
      isEmpty: (d) => d.items.isEmpty,
      empty: const EmptyState(
        title: 'No recipes',
        message: 'Recipes cost out your menu items from ingredients.',
        icon: Icons.menu_book_outlined,
      ),
      data: (page) => ListView.separated(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
        itemCount: page.items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (_, i) => _RecipeTile(recipe: page.items[i]),
      ),
    );
  }
}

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
                    'Yields ${recipe.yield_.toStringAsFixed(0)} ${recipe.yieldUnit} · '
                    '${recipe.ingredients.length} ingredients',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal500),
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                MoneyText(recipe.costPerPortion, size: 14),
                const Text('per portion',
                    style: TextStyle(fontSize: 11, color: AppColors.charcoal400)),
              ],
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
            const SizedBox(height: 16),
            Row(
              children: [
                _metric('Ingredient cost', r.ingredientCost),
                const SizedBox(width: 12),
                _metric('Cost / portion', r.costPerPortion),
              ],
            ),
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
                    const SizedBox(width: 12),
                    MoneyText(ing.totalCost, size: 13, weight: FontWeight.w500),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _metric(String label, double value) => Expanded(
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.cream100,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MoneyText(value, size: 18),
              const SizedBox(height: 2),
              Text(label,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500)),
            ],
          ),
        ),
      );
}

final _recipeDetailProvider =
    FutureProvider.autoDispose.family<Recipe, String>((ref, id) {
  return ref.watch(kitchenRepositoryProvider).getRecipe(id);
});
