import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../settings/data/settings_repository.dart';
import 'tabs/ingredients_tab.dart';
import 'tabs/movements_tab.dart';
import 'tabs/preparations_tab.dart';
import 'tabs/recipes_tab.dart';
import 'tabs/waste_tab.dart';

class KitchenPage extends ConsumerWidget {
  const KitchenPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // In FRACTIONAL ("Deduct on sale") mode sales ignore preparation batches —
    // and cooking one would deduct raw ingredients a second time — so hide the
    // Preparations tab entirely to keep staff on a single deduction path.
    final deductionMode = ref
            .watch(storeSettingsProvider)
            .valueOrNull
            ?.ingredientDeductionMode ??
        'OFF';
    final showPreparations = deductionMode != 'FRACTIONAL';

    final tabs = [
      const Tab(text: 'Inventory'),
      const Tab(text: 'Movements'),
      const Tab(text: 'Recipes'),
      if (showPreparations) const Tab(text: 'Preparations'),
      const Tab(text: 'Waste'),
    ];
    final views = [
      const IngredientsTab(),
      const MovementsTab(),
      const RecipesTab(),
      if (showPreparations) const PreparationsTab(),
      const WasteTab(),
    ];

    return DefaultTabController(
      length: tabs.length,
      child: Scaffold(
        body: NestedScrollView(
          headerSliverBuilder: (_, __) => [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Text('Kitchen', style: AppTypography.display(size: 26)),
              ),
            ),
            SliverToBoxAdapter(
              child: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelColor: AppColors.brand700,
                indicatorColor: AppColors.brand500,
                unselectedLabelColor: AppColors.charcoal500,
                tabs: tabs,
              ),
            ),
          ],
          body: TabBarView(children: views),
        ),
      ),
    );
  }
}
