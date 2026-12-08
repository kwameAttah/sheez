import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_config.dart';
import '../application/storefront_cart_controller.dart';
import '../data/storefront_models.dart';
import 'modifier_sheet.dart';
import 'storefront_theme.dart';
import 'storefront_widgets.dart';

/// Menu chrome shared by every storefront layout (Classic, Menu sections,
/// Showcase): header, search, chips, the Add control and the floating bars.
/// Extracted from `menu_view.dart` unchanged, so Classic looks exactly as it
/// did; the new layouts reuse the same pieces rather than drifting copies.

class SfMenuHeader extends StatelessWidget {
  const SfMenuHeader({
    super.key,
    required this.storeName,
    required this.logoUrl,
    required this.cartCount,
    required this.onCart,
    this.onBack,
    this.subtitle = AppConfig.slogan,
    this.statusDot = false,
    this.trailing,
  });

  final String storeName;
  final String? logoUrl;
  final int cartCount;
  final VoidCallback onCart;
  final VoidCallback? onBack;

  /// The line under the store name. Defaults to the store's slogan.
  final String subtitle;

  /// A small green "open" dot before [subtitle].
  final bool statusDot;

  /// Replaces the cart button (e.g. a call button on a browse-only store).
  final Widget? trailing;

  /// First letters of the first two words, e.g. "Africon Kitchen" -> "AK".
  String get _monogram {
    final words = storeName
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return '?';
    if (words.length == 1) {
      final w = words.first;
      return (w.length >= 2 ? w.substring(0, 2) : w).toUpperCase();
    }
    return '${words[0][0]}${words[1][0]}'.toUpperCase();
  }

  static const _logoSize = 54.0;

  /// White tile behind the logo, so a transparent or white-edged logo reads
  /// on the tinted page.
  Widget _logoTile(Widget image) {
    return Container(
      width: _logoSize,
      height: _logoSize,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: Sf.cream200),
        boxShadow: Sf.warmShadow,
      ),
      child: image,
    );
  }

  /// Shown when the store has no logo, or its logo fails to load: the bundled
  /// Sheez logo. (This deployment serves a single store.)
  Widget _bundledLogo(BrandPalette brand) {
    return _logoTile(
      Image.asset(
        'assets/sheez-logo.png',
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => _monogramBox(brand),
      ),
    );
  }

  Widget _monogramBox(BrandPalette brand) {
    return Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(
        gradient: brand.gradient,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Text(_monogram, style: Sf.display(16, color: Colors.white)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
      child: Row(
        children: [
          if (onBack != null) ...[
            InkWell(
              onTap: onBack,
              borderRadius: BorderRadius.circular(12),
              child: const Padding(
                padding: EdgeInsets.all(6),
                child: Icon(
                  Icons.arrow_back_rounded,
                  size: 22,
                  color: Sf.ink700,
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          if (logoUrl != null && logoUrl!.isNotEmpty)
            Image.network(
              logoUrl!,
              width: _logoSize,
              height: _logoSize,
              fit: BoxFit.contain,
              frameBuilder: (_, child, frame, sync) =>
                  frame == null && !sync ? _bundledLogo(brand) : _logoTile(child),
              errorBuilder: (_, __, ___) => _bundledLogo(brand),
            )
          else
            _bundledLogo(brand),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  storeName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Sf.display(16.5, height: 1.1),
                ),
                Row(
                  children: [
                    if (statusDot) ...[
                      Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: Sf.sage500,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                    ],
                    Flexible(
                      child: Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Sf.body(11.5, color: Sf.ink400),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 11),
          trailing ?? SfCartButton(count: cartCount, onTap: onCart),
        ],
      ),
    );
  }
}

class SfCartButton extends StatelessWidget {
  const SfCartButton({super.key, required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return SizedBox(
      width: 48,
      height: 48,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // The shadow lives OUTSIDE the Material: ink is clipped to the
          // Material's rectangle, which drew a grey square behind the corners.
          DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(13),
              boxShadow: Sf.warmShadow,
            ),
            child: Material(
              color: Sf.surface,
              borderRadius: BorderRadius.circular(13),
              child: InkWell(
                borderRadius: BorderRadius.circular(13),
                onTap: onTap,
                child: Ink(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: Sf.surface,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: Sf.cream200),
                  ),
                  child: const Icon(
                    Icons.shopping_cart_outlined,
                    size: 18,
                    color: Sf.ink700,
                  ),
                ),
              ),
            ),
          ),
          if (count > 0)
            Positioned(
              top: -2,
              right: -2,
              child: Container(
                constraints: const BoxConstraints(minWidth: 20),
                height: 20,
                padding: const EdgeInsets.symmetric(horizontal: 5),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: brand.brand600,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '$count',
                  style: Sf.body(
                    11,
                    weight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class SfSearchField extends StatefulWidget {
  const SfSearchField({
    super.key,
    required this.controller,
    required this.onChanged,
    this.margin = const EdgeInsets.fromLTRB(18, 0, 18, 12),
    this.shadow,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final EdgeInsetsGeometry margin;

  /// Replaces the warm card shadow (the Showcase field floats over its banner).
  final List<BoxShadow>? shadow;

  @override
  State<SfSearchField> createState() => _SfSearchFieldState();
}

class _SfSearchFieldState extends State<SfSearchField> {
  final _focusNode = FocusNode();
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
  }

  void _onFocusChange() => setState(() {});

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final focused = _focusNode.hasFocus;
    final borderColor = focused
        ? brand.brand400
        : _hovered
        ? Sf.cream300
        : Sf.cream200;
    return Padding(
      padding: widget.margin,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          decoration: BoxDecoration(
            color: Sf.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: borderColor),
            boxShadow: [
              ...(widget.shadow ?? Sf.warmShadow),
              if (focused)
                BoxShadow(
                  color: brand.brand500.withValues(alpha: 0.12),
                  blurRadius: 10,
                  offset: const Offset(0, 2),
                ),
            ],
          ),
          child: Row(
            children: [
              const Icon(Icons.search_rounded, size: 20, color: Sf.ink400),
              const SizedBox(width: 9),
              Expanded(
                child: TextField(
                  controller: widget.controller,
                  focusNode: _focusNode,
                  onChanged: widget.onChanged,
                  cursorColor: brand.brand500,
                  style: Sf.body(14.5, color: Sf.ink900),
                  // Every border off explicitly: the app theme sets enabled/
                  // focused borders + a fill, which drew a second box inside
                  // this field on the live storefront.
                  decoration: InputDecoration(
                    isDense: true,
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    hintText: 'Search the menu',
                    hintStyle: Sf.body(14.5, color: Sf.ink400),
                    contentPadding: const EdgeInsets.symmetric(vertical: 11),
                  ),
                ),
              ),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: widget.controller,
                builder: (_, value, __) => value.text.isEmpty
                    ? const SizedBox.shrink()
                    : InkWell(
                        borderRadius: BorderRadius.circular(Sf.radiusPill),
                        onTap: () {
                          widget.controller.clear();
                          widget.onChanged('');
                        },
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: Sf.ink400,
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SfChip extends StatelessWidget {
  const SfChip({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
    this.count,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  /// Optional item count shown after the label ("Jollof 3").
  final int? count;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    // Shadow outside the Material (ink is clipped to its rectangle).
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Sf.radiusPill),
        boxShadow: active
            ? [
                BoxShadow(
                  color: brand.brand500.withValues(alpha: .30),
                  blurRadius: 14,
                  offset: const Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: Material(
        color: active ? brand.brand500 : Sf.surface,
        borderRadius: BorderRadius.circular(Sf.radiusPill),
        child: InkWell(
          borderRadius: BorderRadius.circular(Sf.radiusPill),
          onTap: onTap,
          child: Ink(
            decoration: BoxDecoration(
              color: active ? brand.brand500 : Sf.surface,
              borderRadius: BorderRadius.circular(Sf.radiusPill),
              border: Border.all(color: active ? brand.brand500 : Sf.cream200),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
              child: Center(
                child: Text.rich(
                  TextSpan(
                    text: label,
                    children: [
                      if (count != null)
                        TextSpan(
                          text: '  $count',
                          style: Sf.body(
                            12,
                            weight: FontWeight.w500,
                            color: active
                                ? Colors.white.withValues(alpha: .8)
                                : Sf.ink400,
                          ),
                        ),
                    ],
                  ),
                  style: Sf.body(
                    13.5,
                    weight: FontWeight.w600,
                    color: active ? Colors.white : Sf.ink600,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The add affordance in a product card: opens the modifier sheet for products
/// with options, otherwise a quick `+` that grows into a `− qty +` stepper.
class SfAddControl extends ConsumerWidget {
  const SfAddControl({super.key, required this.product, required this.symbol});

  final MenuProduct product;
  final String symbol;

  /// Cart line signature for a no-modifier product (empty modifier set).
  String get _sig => '${product.id}#';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (product.hasModifiers) {
      return SfAddButton(
        onTap: () async {
          final result = await showItemSheet(
            context,
            product,
            symbol: symbol,
          );
          if (result != null) {
            ref
                .read(storeCartProvider.notifier)
                .add(
                  product,
                  modifiers: result.modifiers,
                  quantity: result.quantity,
                  notes: result.notes,
                );
          }
        },
      );
    }

    final qty = ref.watch(
      storeCartProvider.select(
        (s) => s.lines
            .where((l) => l.product.id == product.id)
            .fold<int>(0, (sum, l) => sum + l.quantity),
      ),
    );

    if (qty == 0) {
      return SfAddButton(
        onTap: () => ref.read(storeCartProvider.notifier).add(product),
      );
    }
    return SfStepper(
      quantity: qty,
      onIncrement: () =>
          ref.read(storeCartProvider.notifier).incrementSig(_sig),
      onDecrement: () =>
          ref.read(storeCartProvider.notifier).decrementSig(_sig),
    );
  }
}

class SfAddButton extends StatelessWidget {
  const SfAddButton({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    // Shadow outside the Material (ink is clipped to its rectangle).
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(11),
        boxShadow: [
          BoxShadow(
            color: brand.brand500.withValues(alpha: .34),
            blurRadius: 12,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Material(
        color: brand.brand500,
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
          onTap: onTap,
          child: const SizedBox(
            width: 34,
            height: 34,
            child: Icon(Icons.add_rounded, size: 21, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

class SfStepper extends StatelessWidget {
  const SfStepper({
    super.key,
    required this.quantity,
    required this.onIncrement,
    required this.onDecrement,
  });

  final int quantity;
  final VoidCallback onIncrement;
  final VoidCallback onDecrement;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Container(
      decoration: BoxDecoration(
        color: brand.brand50,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: const Color(0xFFF1D6B3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SfStepButton(icon: Icons.remove_rounded, onTap: onDecrement),
          SizedBox(
            width: 22,
            child: Text(
              '$quantity',
              textAlign: TextAlign.center,
              style: Sf.body(
                14,
                weight: FontWeight.w700,
                color: brand.brand700,
              ),
            ),
          ),
          _SfStepButton(icon: Icons.add_rounded, onTap: onIncrement),
        ],
      ),
    );
  }
}

class _SfStepButton extends StatelessWidget {
  const _SfStepButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: SizedBox(
        width: 30,
        height: 32,
        child: Icon(icon, size: 18, color: brand.brand700),
      ),
    );
  }
}

class SfCartBar extends StatelessWidget {
  const SfCartBar({
    super.key,
    required this.count,
    required this.subtotal,
    required this.symbol,
    required this.onTap,
  });

  final int count;
  final double subtotal;
  final String symbol;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: brand.gradient,
        borderRadius: BorderRadius.circular(18),
        boxShadow: brand.ctaShadow,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
            child: Row(
              children: [
                Container(
                  constraints: const BoxConstraints(minWidth: 22),
                  height: 22,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '$count',
                    style: Sf.body(
                      12.5,
                      weight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(width: 9),
                Text(
                  'View cart',
                  style: Sf.body(
                    14,
                    weight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                const Spacer(),
                SfPriceText(
                  subtotal,
                  symbol: symbol,
                  size: 15,
                  color: Colors.white,
                ),
                const SizedBox(width: 6),
                const Icon(
                  Icons.chevron_right_rounded,
                  size: 22,
                  color: Colors.white,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class SfMenuEmpty extends StatelessWidget {
  const SfMenuEmpty({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.search_off_rounded, size: 44, color: Sf.ink400),
            const SizedBox(height: 12),
            Text(
              'Nothing on the menu here yet',
              textAlign: TextAlign.center,
              style: Sf.body(14.5, color: Sf.ink600),
            ),
          ],
        ),
      ),
    );
  }
}

class SfMenuError extends StatelessWidget {
  const SfMenuError({super.key, required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 48, color: Sf.ink400),
            const SizedBox(height: 14),
            Text(
              "We couldn't load the menu",
              textAlign: TextAlign.center,
              style: Sf.display(18),
            ),
            const SizedBox(height: 6),
            Text(
              'Check your connection and try again.',
              textAlign: TextAlign.center,
              style: Sf.body(13.5, color: Sf.ink600),
            ),
            const SizedBox(height: 18),
            OutlinedButton.icon(
              onPressed: onRetry,
              icon: Icon(
                Icons.refresh_rounded,
                size: 18,
                color: brand.brand600,
              ),
              label: Text(
                'Try again',
                style: Sf.body(
                  14.5,
                  weight: FontWeight.w600,
                  color: brand.brand600,
                ),
              ),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Sf.cream300),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(Sf.radiusInput),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Browse-only (the shop takes orders by phone)
// ---------------------------------------------------------------------------

/// Dial [phone]. A no-op without a number — callers then show "Order in store".
Future<void> sfCallStore(String? phone) async {
  final digits = phone?.replaceAll(RegExp(r'[^0-9+]'), '') ?? '';
  if (digits.isEmpty) return;
  await launchUrl(Uri(scheme: 'tel', path: digits));
}

/// The line under the store name in the new layouts: what a customer can do
/// right now, in plain words.
String sfStatusLine(StoreBranding? b) {
  if (b == null) return 'Open';
  if (!b.takeOrders) return 'Open · Call to order';
  final types = b.offeredOrderTypes;
  final pickup =
      types.contains(StoreOrderType.pickup) ||
      types.contains(StoreOrderType.dineIn);
  final delivery = types.contains(StoreOrderType.delivery);
  if (pickup && delivery) return 'Open · Pickup & delivery';
  if (delivery) return 'Open · Delivery';
  return 'Open · Pickup';
}

/// Round call button for a browse-only store's header — the cart's place.
class SfCallButton extends StatelessWidget {
  const SfCallButton({super.key, required this.phone});

  final String? phone;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Call to order',
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(13),
          boxShadow: Sf.warmShadow,
        ),
        child: Material(
          color: Sf.surface,
          borderRadius: BorderRadius.circular(13),
          child: InkWell(
            borderRadius: BorderRadius.circular(13),
            onTap: () => sfCallStore(phone),
            child: Ink(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(13),
                border: Border.all(color: Sf.cream200),
              ),
              child: const Icon(Icons.call_rounded, size: 18, color: Sf.ink700),
            ),
          ),
        ),
      ),
    );
  }
}

/// The always-visible bar a browse-only store shows instead of the cart bar:
/// "Call to order · 024 555 0193", or "Order in store" with no phone on file.
class SfCallBar extends StatelessWidget {
  const SfCallBar({super.key, required this.phone});

  final String? phone;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final hasPhone = (phone ?? '').trim().isNotEmpty;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Sf.ink900,
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [
          BoxShadow(
            color: Color(0x4D2A2118),
            blurRadius: 26,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: hasPhone ? () => sfCallStore(phone) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            child: Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: brand.brand500,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    hasPhone ? Icons.call_rounded : Icons.storefront_rounded,
                    size: 18,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Text(
                    hasPhone ? 'Call to order' : 'Order in store',
                    style: Sf.body(
                      14.5,
                      weight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
                if (hasPhone)
                  Text(
                    phone!.trim(),
                    style: Sf.display(
                      15,
                      color: Colors.white.withValues(alpha: .92),
                      letterSpacing: 0,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Section accent colours
// ---------------------------------------------------------------------------

/// Accent rotation for menu tiles without a POS colour — muted, so any shop
/// brand colour still leads. Picked by hashing the id, so a tile keeps its
/// colour across visits.
const sfAccentRotation = <Color>[
  Color(0xFFB07A1E), // ochre
  Color(0xFFA8475A), // rose
  Color(0xFF3F6F7E), // teal
  Color(0xFF683FA1), // plum
  Color(0xFF4D7C0F), // olive
  Color(0xFF5E8567), // sage
  Color(0xFF1C5A30), // rust
  Color(0xFF4F6475), // slate
];

/// The tile colour for a menu: the shop's own POS colour when it set a usable
/// one, otherwise a stable pick from [sfAccentRotation].
Color sfAccentFor(String id, String? hex) {
  final h = (hex ?? '').replaceFirst('#', '');
  if (h.length == 6) {
    final v = int.tryParse(h, radix: 16);
    if (v != null) {
      final c = Color(0xFF000000 | v);
      // Too pale to read as a tint on white → fall back to the rotation.
      if (HSLColor.fromColor(c).lightness < .8) return c;
    }
  }
  var hash = 0;
  for (final unit in id.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return sfAccentRotation[hash % sfAccentRotation.length];
}

// ---------------------------------------------------------------------------
// Product card
// ---------------------------------------------------------------------------

/// A menu item as a card: photo on top, name, price and Add. Classic's grid,
/// and Menu sections when the shop picked "Cards" — size the grid with
/// [SfMenuGrid] so the photo stays 3:2 and the text block fits.
class SfProductCard extends ConsumerWidget {
  const SfProductCard({
    super.key,
    required this.product,
    required this.symbol,
    required this.imageHeight,
    this.canAdd = true,
  });

  final MenuProduct product;
  final String symbol;

  /// false on a browse-only store: the card shows the price, no Add.
  final bool canAdd;

  /// Photo height computed by [SfMenuGrid] so it scales 3:2 with tile width.
  final double imageHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SfMenuCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SfProductImage(
            url: product.image,
            seed: product.name,
            height: imageHeight,
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 11, 12, 13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      product.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Sf.body(
                        13.8,
                        weight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                  ),
                  const SizedBox(height: 7),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Flexible(
                        child: SfPriceText(
                          product.sellingPrice,
                          symbol: symbol,
                          size: 16,
                        ),
                      ),
                      if (canAdd) ...[
                        const SizedBox(width: 8),
                        SfAddControl(product: product, symbol: symbol),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
