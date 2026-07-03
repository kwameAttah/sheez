import 'package:flutter/material.dart';

import '../storefront_theme.dart';

/// Shared, gift-flow-local chrome built from the `Sf` design tokens. Kept in one
/// place so browse / cart / checkout / confirmation read consistently.

/// A back affordance: a chevron + label that sits above each non-browse screen
/// (mirrors the React "Back to packages / cart" links).
class GiftBackLink extends StatelessWidget {
  const GiftBackLink({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(Sf.radiusPill),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.chevron_left_rounded, size: 22, color: Sf.ink600),
                const SizedBox(width: 2),
                Text(
                  label,
                  style: Sf.body(14, weight: FontWeight.w600, color: Sf.ink600),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Small circular icon chip used as a header glyph on the cart/checkout screens,
/// tinted in the plum gift accent.
class GiftGlyph extends StatelessWidget {
  const GiftGlyph({super.key, required this.icon, this.size = 44});

  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          color: Sf.plum50,
        ),
        child: Icon(icon, color: Sf.plum500, size: size * 0.5),
      );
}

/// Section header inside a card: a Fraunces title with an optional plum glyph.
class GiftSectionTitle extends StatelessWidget {
  const GiftSectionTitle(this.title, {super.key, this.icon});

  final String title;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18, color: Sf.plum500),
            const SizedBox(width: 8),
          ],
          Expanded(child: Text(title, style: Sf.display(18))),
        ],
      );
}

/// A labeled text field styled to match the warm market-table inputs (cream
/// fill, terracotta focus ring), with optional leading icon and inline error.
class GiftField extends StatelessWidget {
  const GiftField({
    super.key,
    required this.label,
    required this.controller,
    this.hint,
    this.icon,
    this.keyboardType,
    this.maxLines = 1,
    this.maxLength,
    this.error,
    this.onChanged,
    this.textCapitalization = TextCapitalization.none,
  });

  final String label;
  final TextEditingController controller;
  final String? hint;
  final IconData? icon;
  final TextInputType? keyboardType;
  final int maxLines;
  final int? maxLength;
  final String? error;
  final ValueChanged<String>? onChanged;
  final TextCapitalization textCapitalization;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final hasError = error != null && error!.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: Sf.ink400),
              const SizedBox(width: 6),
            ],
            Text(label.toUpperCase(), style: Sf.label(11.5)),
          ],
        ),
        const SizedBox(height: 7),
        TextField(
          controller: controller,
          keyboardType: keyboardType,
          maxLines: maxLines,
          maxLength: maxLength,
          onChanged: onChanged,
          textCapitalization: textCapitalization,
          style: Sf.body(15, color: Sf.ink900),
          cursorColor: brand.brand500,
          decoration: InputDecoration(
            isDense: true,
            hintText: hint,
            hintStyle: Sf.body(14.5, color: Sf.ink400),
            counterText: '',
            filled: true,
            fillColor: Sf.cream50,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            enabledBorder: _border(hasError ? Sf.danger : Sf.cream200),
            focusedBorder: _border(hasError ? Sf.danger : brand.brand500, width: 2),
          ),
        ),
        if (hasError) ...[
          const SizedBox(height: 6),
          Text(error!, style: Sf.body(12.5, color: Sf.danger)),
        ],
      ],
    );
  }

  OutlineInputBorder _border(Color color, {double width = 1.5}) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(Sf.radiusInput),
        borderSide: BorderSide(color: color, width: width),
      );
}

/// A selectable chip (occasion picker / single-select). Filled plum when active,
/// cream outline otherwise.
class GiftChoiceChip extends StatelessWidget {
  const GiftChoiceChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(Sf.radiusPill),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? Sf.plum500 : Sf.surface,
            borderRadius: BorderRadius.circular(Sf.radiusPill),
            border: Border.all(color: selected ? Sf.plum500 : Sf.cream200, width: 1.5),
          ),
          child: Text(
            label,
            style: Sf.body(
              13.5,
              weight: FontWeight.w600,
              color: selected ? Colors.white : Sf.ink700,
            ),
          ),
        ),
      ),
    );
  }
}

/// Filter pill used on the browse screen (terracotta when active — the gift
/// filter mirrors the food menu's category pills, not the plum accent).
class GiftFilterPill extends StatelessWidget {
  const GiftFilterPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(Sf.radiusPill),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          decoration: BoxDecoration(
            gradient: selected ? brand.gradient : null,
            color: selected ? null : Sf.surface,
            borderRadius: BorderRadius.circular(Sf.radiusPill),
            border: Border.all(
              color: selected ? Colors.transparent : Sf.cream200,
              width: 1.5,
            ),
            boxShadow: selected ? Sf.warmShadow : null,
          ),
          child: Text(
            label,
            style: Sf.body(
              13.5,
              weight: FontWeight.w600,
              color: selected ? Colors.white : Sf.ink700,
            ),
          ),
        ),
      ),
    );
  }
}

/// A round +/- stepper button (cream outline). Disabled-look when [onTap] null.
class GiftStepperButton extends StatelessWidget {
  const GiftStepperButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.filled = false,
  });

  final IconData icon;
  final VoidCallback? onTap;

  /// When true the button uses the terracotta gradient (the "+" affordance).
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final enabled = onTap != null;
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: filled ? brand.gradient : null,
          color: filled ? null : Sf.surface,
          border: filled ? null : Border.all(color: Sf.cream300, width: 1.5),
        ),
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 34,
              height: 34,
              child: Icon(
                icon,
                size: 18,
                color: filled ? Colors.white : Sf.ink700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The terracotta "Save N%" badge shown on discounted package cards.
class GiftSaveBadge extends StatelessWidget {
  const GiftSaveBadge({super.key, required this.percent});

  final int percent;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: brand.brand500,
        borderRadius: BorderRadius.circular(Sf.radiusPill),
      ),
      child: Text(
        'Save $percent%',
        style: Sf.body(11, weight: FontWeight.w700, color: Colors.white),
      ),
    );
  }
}
