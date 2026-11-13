import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../models/pos_design.dart';
import '../../../models/product.dart';
import '../../pos/data/pos_repository.dart';
import '../../pos/presentation/main_category_icon.dart';
import '../../pos/presentation/main_menu_landing.dart';
import '../../pos/presentation/pos_category_cards.dart';
import '../../pos/presentation/product_grid.dart';

/// "POS design": how the till's selling screen looks — items as cards or
/// tiles, categories as chips or cards, how big the text is and how big the
/// photos are — with a preview drawn by the till's own widgets, so what the
/// shop sees here is what the cashier gets.
///
/// Settings → POS → POS design (`pos_design_settings_page.dart`) lays the
/// [PosDesignControls] and the [PosDesignPreview] side by side. This widget
/// stacks the two, for narrow embeds and the local preview tool.
///
/// Controlled: the caller owns the value and saves it. Only the look changes;
/// nothing here touches the cart, checkout, prices or stock.
class PosDesignSection extends StatelessWidget {
  const PosDesignSection({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final PosDesign value;
  final ValueChanged<PosDesign> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PosDesignControls(value: value, onChanged: onChanged),
        const SizedBox(height: 16),
        const Text('Preview',
            style: TextStyle(
                fontWeight: FontWeight.w700, color: AppColors.charcoal900)),
        const SizedBox(height: 6),
        PosDesignPreview(design: value),
      ],
    );
  }
}

/// The four choices, plus "Back to the original look" once something differs.
class PosDesignControls extends StatelessWidget {
  const PosDesignControls({
    super.key,
    required this.value,
    required this.onChanged,
    this.showIntro = true,
  });

  final PosDesign value;
  final ValueChanged<PosDesign> onChanged;

  /// The page around it may already say what this is for.
  final bool showIntro;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showIntro)
        const Text(
          'Choose how the selling screen looks on every till in this shop. '
          'Only the look changes: prices, the cart and checkout stay the same.',
          style: TextStyle(color: AppColors.charcoal600, height: 1.35),
        ),
        _choice<PosItemStyle>(
          'Show items as',
          'Cards have a big photo. Tiles are compact rows, so more items fit.',
          PosItemStyle.values,
          value.itemStyle,
          (e) => e.label,
          (e) => onChanged(value.copyWith(itemStyle: e)),
        ),
        _choice<PosCategoryStyle>(
          'Show categories as',
          'Chips sit above the items. Cards are picked first, then the '
              "category's items open.",
          PosCategoryStyle.values,
          value.categoryStyle,
          (e) => e.label,
          (e) => onChanged(value.copyWith(categoryStyle: e)),
        ),
        _choice<PosTextSize>(
          'Text size',
          'How big names and prices are.',
          PosTextSize.ordered,
          value.textSize,
          (e) => e.label,
          (e) => onChanged(value.copyWith(textSize: e)),
        ),
        _choice<PosImageSize>(
          'Photo size',
          'Smaller photos fit more items on the screen.',
          PosImageSize.values,
          value.imageSize,
          (e) => e.label,
          (e) => onChanged(value.copyWith(imageSize: e)),
        ),
        if (!value.isDefault)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => onChanged(const PosDesign()),
              child: const Text('Back to the original look',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
          ),
      ],
    );
  }

  Widget _choice<T>(
    String title,
    String hint,
    List<T> options,
    T selected,
    String Function(T) labelOf,
    ValueChanged<T> onPick,
  ) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: const TextStyle(
                  fontWeight: FontWeight.w700, color: AppColors.charcoal900)),
          const SizedBox(height: 2),
          Text(hint,
              style:
                  const TextStyle(fontSize: 12.5, color: AppColors.charcoal500)),
          const SizedBox(height: 8),
          // A Wrap of chips rather than a segmented control: four text sizes
          // do not fit one row on a 360 px phone.
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final o in options)
                ChoiceChip(
                  label: Text(labelOf(o)),
                  selected: o == selected,
                  onSelected: (_) => onPick(o),
                  showCheckmark: false,
                  labelStyle: TextStyle(
                    color:
                        o == selected ? Colors.white : AppColors.charcoal700,
                    fontWeight: FontWeight.w600,
                  ),
                  backgroundColor: Colors.white,
                  selectedColor: AppColors.brand700,
                  side: BorderSide(
                      color: o == selected
                          ? AppColors.brand700
                          : AppColors.cream200),
                  shape: const StadiumBorder(),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A small, non-interactive copy of the selling screen in [design]. Uses the
/// shop's own first few products and categories when they are loaded, and
/// stand-ins otherwise.
class PosDesignPreview extends ConsumerWidget {
  const PosDesignPreview({super.key, required this.design, this.maxItems = 4});

  final PosDesign design;

  /// How many of the shop's items to draw. A wide preview shows more, so the
  /// difference between cards and tiles (how many fit) is visible.
  final int maxItems;

  static const _sampleCategories = <PosCategoryEntry>[
    (id: 's1', name: 'Rice dishes', color: '#F59E0B', group: null),
    (id: 's2', name: 'Grills', color: '#EF4444', group: null),
    (id: 's3', name: 'Drinks', color: '#3B82F6', group: null),
  ];

  static const _sampleProducts = <Product>[
    Product(
      id: 'p1',
      name: 'Jollof rice with chicken',
      costPrice: 0,
      sellingPrice: 45,
      quantity: 10,
      minStock: 0,
      isActive: true,
      category: ProductCategoryRef(id: 's1', name: 'Rice dishes', color: '#F59E0B'),
    ),
    Product(
      id: 'p2',
      name: 'Grilled tilapia',
      costPrice: 0,
      sellingPrice: 80,
      quantity: 10,
      minStock: 0,
      isActive: true,
      category: ProductCategoryRef(id: 's2', name: 'Grills', color: '#EF4444'),
    ),
    Product(
      id: 'p3',
      name: 'Fried rice',
      costPrice: 0,
      sellingPrice: 40,
      quantity: 10,
      minStock: 0,
      isActive: true,
      category: ProductCategoryRef(id: 's1', name: 'Rice dishes', color: '#F59E0B'),
    ),
    Product(
      id: 'p4',
      name: 'Fresh pineapple juice',
      costPrice: 0,
      sellingPrice: 20,
      quantity: 10,
      minStock: 0,
      isActive: true,
      category: ProductCategoryRef(id: 's3', name: 'Drinks', color: '#3B82F6'),
    ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scale = design.textSize.scale;
    final live = ref.watch(posCatalogProvider).valueOrNull;
    final products = (live != null && live.length >= 2)
        ? live.take(maxItems).toList()
        : _sampleProducts;
    final liveCats = ref.watch(posCategoriesProvider).valueOrNull;
    final cats = (liveCats != null && liveCats.length >= 2)
        ? <PosCategoryEntry>[
            for (final c in liveCats.take(3))
              (id: c.id, name: c.name, color: c.color, group: c.group)
          ]
        : _sampleCategories;
    final cards = design.categoryStyle == PosCategoryStyle.cards;

    return Container(
      decoration: BoxDecoration(
        color: AppColors.cream100,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.cream200),
      ),
      clipBehavior: Clip.antiAlias,
      // The preview shows the look; it must not add to a cart or scroll away.
      child: IgnorePointer(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (cards) ...[
              _caption('1. The cashier picks a category'),
              GridView(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                gridDelegate: posMenuCardGrid(scale),
                children: [
                  for (final c in cats)
                    PosMenuCard(
                      name: c.name,
                      icon: mainCategoryIcon(c.name),
                      color: parsePosColor(c.color),
                      scale: scale,
                      onTap: () {},
                    ),
                ],
              ),
              _caption('2. Then its items'),
            ] else
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _chip('All', true, null, scale),
                    for (final c in cats)
                      _chip(c.name, false, parsePosColor(c.color), scale),
                  ],
                ),
              ),
            ProductGrid(
              products: products,
              onTap: (_) {},
              stockTrackingEnabled: false,
              design: design,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: const EdgeInsets.all(12),
            ),
          ],
        ),
      ),
    );
  }

  Widget _caption(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
        child: Text(text,
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal600)),
      );

  Widget _chip(String label, bool selected, Color? color, double scale) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: selected ? AppColors.brand700 : Colors.white,
        borderRadius: BorderRadius.circular(40),
        border: Border.all(
            color: selected ? AppColors.brand700 : AppColors.cream200),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (color != null) ...[
            CircleAvatar(backgroundColor: color, radius: 6),
            const SizedBox(width: 6),
          ],
          Text(label,
              style: TextStyle(
                fontSize: 14 * scale,
                fontWeight: FontWeight.w600,
                color: selected ? Colors.white : AppColors.charcoal700,
              )),
        ],
      ),
    );
  }
}
