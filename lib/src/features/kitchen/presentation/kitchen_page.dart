import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import 'tabs/ingredients_tab.dart';
import 'tabs/preparations_tab.dart';
import 'tabs/recipes_tab.dart';
import 'tabs/waste_tab.dart';

class KitchenPage extends ConsumerWidget {
  const KitchenPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        body: NestedScrollView(
          headerSliverBuilder: (_, __) => [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Text('Kitchen', style: AppTypography.display(size: 26)),
              ),
            ),
            const SliverToBoxAdapter(
              child: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelColor: AppColors.brand700,
                indicatorColor: AppColors.brand500,
                unselectedLabelColor: AppColors.charcoal500,
                tabs: [
                  Tab(text: 'Ingredients'),
                  Tab(text: 'Recipes'),
                  Tab(text: 'Preparations'),
                  Tab(text: 'Waste'),
                ],
              ),
            ),
          ],
          body: const TabBarView(
            children: [
              IngredientsTab(),
              RecipesTab(),
              PreparationsTab(),
              WasteTab(),
            ],
          ),
        ),
      ),
    );
  }
}
