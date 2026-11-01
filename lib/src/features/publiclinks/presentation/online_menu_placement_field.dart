import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../storefront/data/storefront_models.dart';
import '../application/online_menu_placement.dart';
import '../data/storefront_design_repository.dart';

/// What the product form does with the online menu when it saves. Written by
/// [OnlineMenuPlacementField] as it builds, read by the form on save.
class OnlineMenuChoice {
  /// Add the product here on save; null = leave the online menu alone.
  MenuPlace? place;

  /// "Add to my online menu" is on but no place is picked yet: the form must
  /// not save, or the product would quietly stay off the menu.
  bool missingPlace = false;
}

/// The product form's online-menu section. Only for a store whose online menu
/// is its own custom menu: on the POS menu a product shows up under its
/// category by itself, so there is nothing to ask. Shows where the product
/// already sits; otherwise offers "Add to my online menu" with a place picker.
///
/// The switch starts ON only for a NEW product whose category already has a
/// home on the menu ([suggestMenuPlace]). Editing never adds a product unasked:
/// re-adding an item the shop took off, because someone changed its price,
/// would quietly undo their pruning.
class OnlineMenuPlacementField extends ConsumerStatefulWidget {
  const OnlineMenuPlacementField({
    super.key,
    required this.choice,
    this.productId,
    this.categoryId,
  });

  final OnlineMenuChoice choice;

  /// Null while the product is being created.
  final String? productId;
  final String? categoryId;

  @override
  ConsumerState<OnlineMenuPlacementField> createState() =>
      _OnlineMenuPlacementFieldState();
}

class _OnlineMenuPlacementFieldState
    extends ConsumerState<OnlineMenuPlacementField> {
  // The user's own choices; null = not touched, so follow the category.
  bool? _add;
  MenuPlace? _picked;

  @override
  Widget build(BuildContext context) {
    final choice = widget.choice
      ..place = null
      ..missingPlace = false;
    final design = ref.watch(storefrontDesignProvider).valueOrNull;
    final mains = ref.watch(customMenuProvider).valueOrNull;
    final sellable = ref.watch(sellableMenuProvider).valueOrNull;
    if (design == null || mains == null || sellable == null) {
      return const SizedBox.shrink();
    }
    final places = menuPlaces(mains);
    if (design.layout != StorefrontLayout.menu ||
        design.menuSource != StoreMenuSource.custom ||
        places.isEmpty) {
      return const SizedBox.shrink();
    }

    final creating = widget.productId == null;
    final at = creating ? const <MenuPlace>[] : placesOf(mains, widget.productId!);
    if (at.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            const Icon(
              Icons.storefront_rounded,
              size: 18,
              color: AppColors.brand600,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'On your online menu: ${at.map((p) => p.label).join(', ')}',
                style: const TextStyle(color: AppColors.charcoal700),
              ),
            ),
          ],
        ),
      );
    }

    final suggested = suggestMenuPlace(mains, sellable, widget.categoryId);
    final place = _picked != null && places.contains(_picked)
        ? _picked
        : suggested;
    final add = _add ?? (creating && suggested != null);
    choice
      ..place = add ? place : null
      ..missingPlace = add && place == null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Add to my online menu'),
          subtitle: Text(
            !creating
                ? "It isn't on your online menu. Switch on to add it."
                : suggested != null
                ? 'Customers can order it online once it is saved.'
                : widget.categoryId == null
                ? 'Switch on to choose where it goes on your online menu.'
                : "Its category isn't on your online menu, so this starts off.",
          ),
          value: add,
          onChanged: (v) => setState(() => _add = v),
        ),
        if (add)
          DropdownButtonFormField<MenuPlace>(
            // A new default place (the category changed) rebuilds the field.
            key: ValueKey(place),
            initialValue: place,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Where on the online menu',
            ),
            hint: const Text('Pick where it goes'),
            items: [
              for (final p in places)
                DropdownMenuItem(
                  value: p,
                  child: Text(p.label, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (p) => setState(() => _picked = p),
          ),
      ],
    );
  }
}
