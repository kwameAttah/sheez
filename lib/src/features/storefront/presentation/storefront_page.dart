import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skeletonizer/skeletonizer.dart';

import '../application/storefront_providers.dart';
import '../data/storefront_models.dart';
import '../data/storefront_repository.dart';
import 'checkout_view.dart';
import 'confirmation_view.dart';
import 'feedback_view.dart';
import 'gift/gift_flow.dart';
import 'menu_view.dart';
import 'storefront_menu_stage.dart';
import 'storefront_theme.dart';
import 'tracking_view.dart';

/// Entry point for the public customer storefront at `/order/:slug`.
///
/// Owns the top-level view machine (welcome → menu → checkout → confirmation →
/// tracking, plus the gift and feedback sub-flows). No auth: the tenant is the
/// `:slug` in the URL. A `?track=` query deep-links straight to tracking.
class StorefrontPage extends ConsumerStatefulWidget {
  const StorefrontPage(
      {super.key, required this.slug, this.trackOrderNumber, this.payRef});

  final String slug;
  final String? trackOrderNumber;

  /// Paystack redirect return (`/order/:slug?payref=REF`). When set, the page
  /// verifies the payment and opens the order in tracking.
  final String? payRef;

  @override
  ConsumerState<StorefrontPage> createState() => _StorefrontPageState();
}

enum _View { welcome, menu, checkout, confirmation, tracking, gift, feedback, buckets }

class _StorefrontPageState extends ConsumerState<StorefrontPage> {
  late _View _view;
  PublicOrderResponse? _confirmedOrder;
  String? _pendingPaymentRef;
  String? _trackingNumber;
  bool _payRefHandled = false;
  bool _paidJustNow = false;
  bool _landingTracked = false;

  @override
  void initState() {
    super.initState();
    _trackingNumber = widget.trackOrderNumber;
    _view = _trackingNumber != null ? _View.tracking : _View.welcome;
    // Fire-and-forget page-view analytics.
    ref
        .read(storefrontRepositoryProvider)
        .trackEvent(widget.slug, 'PAGE_VIEW', ref.read(storeSessionIdProvider));
    // A store with its welcome screen off lands on the menu without a tap, so
    // the menu view _go() would have recorded is recorded here instead — once.
    ref.listenManual<AsyncValue<PublicFeatures>>(
      storeFeaturesProvider(widget.slug),
      (_, next) {
        if (_landingTracked || _view != _View.welcome) return;
        if (!(next.valueOrNull?.opensOnMenu ?? false)) return;
        _landingTracked = true;
        ref
            .read(storefrontRepositoryProvider)
            .trackEvent(widget.slug, 'MENU_VIEW', ref.read(storeSessionIdProvider));
      },
      fireImmediately: true,
    );
    // Returning from a Paystack web checkout (`?payref=`): verify + open tracking.
    final payRef = widget.payRef;
    if (payRef != null && payRef.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _handlePayRef(payRef));
    }
  }

  /// Verify a Paystack redirect return, fetch the order, and show the
  /// confirmation ("Payment successful!") with a Track button. Falls back to the
  /// pending "I've paid — verify" state if the payment isn't confirmed yet
  /// (webhook lag), or to the tracking view if the order can't be loaded.
  Future<void> _handlePayRef(String payRef) async {
    if (_payRefHandled) return;
    _payRefHandled = true;
    final repo = ref.read(storefrontRepositoryProvider);
    final orderNumber = _orderNumberFromRef(payRef);

    bool verified = false;
    try {
      final result = await repo.verifyPayment(widget.slug, payRef);
      verified = result.verified;
    } catch (_) {
      // The server webhook reconciles it regardless.
    }

    PublicOrderResponse? order;
    try {
      final t = await repo.trackOrder(widget.slug, orderNumber);
      order = PublicOrderResponse(
        orderId: '',
        orderNumber: t.orderNumber,
        status: t.status,
        orderType: t.orderType,
        total: t.total,
        items: t.items,
      );
    } catch (_) {
      // Couldn't load the order — fall back to the tracking view below.
    }

    if (!mounted) return;
    setState(() {
      if (order != null) {
        _confirmedOrder = order;
        _pendingPaymentRef = verified ? null : payRef;
        _paidJustNow = true;
        _view = _View.confirmation;
      } else {
        _trackingNumber = orderNumber;
        _view = _View.tracking;
      }
    });
  }

  /// Recover the order number from a payment reference. The server builds the
  /// reference as `ORD-${orderNumber.replace('#','')}-${timestamp}`, and order
  /// numbers are `#`+digits (`generateOrderNumber`), so strip the `ORD-` prefix
  /// and trailing `-{timestamp}` and re-add the `#` the server removed — tracking
  /// looks the order up by its exact `#`-prefixed number.
  static String _orderNumberFromRef(String reference) {
    final s = reference.startsWith('ORD-') ? reference.substring(4) : reference;
    final i = s.lastIndexOf('-');
    final core = i > 0 ? s.substring(0, i) : s;
    return core.startsWith('#') ? core : '#$core';
  }

  void _go(_View v) {
    if (v == _View.menu) {
      ref
          .read(storefrontRepositoryProvider)
          .trackEvent(widget.slug, 'MENU_VIEW', ref.read(storeSessionIdProvider));
    }
    setState(() => _view = v);
  }

  @override
  Widget build(BuildContext context) {
    // Resolve the tenant brand palette once and expose it to every storefront
    // view/widget via BrandScope. Falls back to the default green while
    // branding loads or when the tenant set no colour.
    final palette = ref.watch(brandPaletteProvider(widget.slug));
    return BrandScope(
      palette: palette,
      child: Scaffold(
        backgroundColor: Sf.cream50,
        body: SafeArea(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 240),
            switchInCurve: Curves.easeOut,
            child: KeyedSubtree(key: ValueKey(_view), child: _current()),
          ),
        ),
      ),
    );
  }

  // The shop's chosen design (Classic when it never chose).
  Widget _menu({required VoidCallback? onBack}) => StorefrontMenuStage(
        slug: widget.slug,
        onViewCart: () => _go(_View.checkout),
        onBack: onBack,
      );

  Widget _current() {
    // A store that switched its welcome screen off opens on — and comes home
    // to — its menu, with no back arrow: there is nowhere to go back to.
    final opensOnMenu =
        ref.watch(storeFeaturesProvider(widget.slug)).valueOrNull?.opensOnMenu ??
            false;
    switch (_view) {
      case _View.welcome:
        if (opensOnMenu) return _menu(onBack: null);
        return _WelcomeView(
          slug: widget.slug,
          onPlaceOrder: () => _go(_View.menu),
          onGift: () => _go(_View.gift),
          onFeedback: () => _go(_View.feedback),
          onBuckets: () => _go(_View.buckets),
        );
      case _View.menu:
        // Back arrow in the menu header → return to the welcome/landing screen
        // (mirrors the buckets section). Cart state persists across the hop.
        return _menu(onBack: opensOnMenu ? null : () => _go(_View.welcome));
      case _View.buckets:
        return MenuView(
          slug: widget.slug,
          bucketsOnly: true,
          onViewCart: () => _go(_View.checkout),
          onBack: () => _go(_View.welcome),
        );
      case _View.checkout:
        return CheckoutView(
          slug: widget.slug,
          onBack: () => _go(_View.menu),
          onConfirmed: (order, {String? pendingPaymentReference}) {
            setState(() {
              _confirmedOrder = order;
              _pendingPaymentRef = pendingPaymentReference;
              _view = _View.confirmation;
            });
          },
        );
      case _View.confirmation:
        return ConfirmationView(
          slug: widget.slug,
          order: _confirmedOrder!,
          pendingPaymentReference: _pendingPaymentRef,
          paidJustNow: _paidJustNow,
          onTrack: (orderNumber) {
            setState(() {
              _trackingNumber = orderNumber;
              _view = _View.tracking;
            });
          },
          onOrderAgain: () => _go(_View.menu),
        );
      case _View.tracking:
        return TrackingView(
          slug: widget.slug,
          orderNumber: _trackingNumber ?? '',
          onBack: () => setState(
              () => _view = _confirmedOrder != null ? _View.confirmation : _View.welcome),
        );
      case _View.gift:
        return GiftFlow(slug: widget.slug, onExit: () => _go(_View.welcome));
      case _View.feedback:
        return FeedbackView(slug: widget.slug, onDone: () => _go(_View.welcome));
    }
  }
}

// ---------------------------------------------------------------------------
// Welcome (kept, feature-gated)
// ---------------------------------------------------------------------------

/// Shimmer placeholder for the welcome screen, shown while branding + features
/// load. Mirrors the real layout (logo, name, status pill, 2×2 action grid) so
/// swapping to the real content produces no layout jump or card flash.
class _WelcomeSkeleton extends StatelessWidget {
  const _WelcomeSkeleton();

  @override
  Widget build(BuildContext context) {
    Widget bone({double? w, double h = 140, double r = 20}) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: Sf.surface,
            borderRadius: BorderRadius.circular(r),
          ),
        );

    Widget cardRow() => SizedBox(
          height: 140,
          child: Row(
            children: [
              Expanded(child: bone()),
              const SizedBox(width: 13),
              Expanded(child: bone()),
            ],
          ),
        );

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Skeletonizer(
            enabled: true,
            effect: const ShimmerEffect(
              baseColor: Sf.cream200,
              highlightColor: Sf.cream50,
              duration: Duration(milliseconds: 1100),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                bone(w: 92, h: 92, r: 26),
                const SizedBox(height: 18),
                bone(w: 190, h: 26, r: 9),
                const SizedBox(height: 12),
                bone(w: 130, h: 32, r: Sf.radiusPill),
                const SizedBox(height: 34),
                cardRow(),
                const SizedBox(height: 13),
                cardRow(),
                const SizedBox(height: 30),
                bone(w: 120, h: 14, r: 7),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WelcomeView extends ConsumerWidget {
  const _WelcomeView({
    required this.slug,
    required this.onPlaceOrder,
    required this.onGift,
    required this.onFeedback,
    required this.onBuckets,
  });

  final String slug;
  final VoidCallback onPlaceOrder;
  final VoidCallback onGift;
  final VoidCallback onFeedback;
  final VoidCallback onBuckets;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final brandingAsync = ref.watch(storeBrandingProvider(slug));
    final featuresAsync = ref.watch(storeFeaturesProvider(slug));

    // Shimmer skeleton while branding/features load, so the welcome never
    // flashes a lone default card that then reflows once the data arrives.
    if (brandingAsync.isLoading || featuresAsync.isLoading) {
      return const _WelcomeSkeleton();
    }

    final branding = brandingAsync.valueOrNull;
    final features = featuresAsync.valueOrNull;
    final brand = BrandScope.of(context);

    final showOrder = features?.ordering ?? true;
    // A browse-only store still shows its menu; the card just says so.
    final browseOnly = branding != null && !branding.takeOrders;
    final showGift = features?.giftPackages ?? false;
    final showFeedback = features?.feedback ?? false;
    final showBuckets = features?.buckets ?? false;
    final noneAvailable =
        !showOrder && !showGift && !showFeedback && !showBuckets;

    // Tenant-set background image behind the welcome screen only — every other
    // view (menu/checkout/…) keeps its own flat opaque background.
    return SfBackdrop(
      imageUrl: branding?.storefrontBackgroundUrl,
      child: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _logo(branding, brand),
            const SizedBox(height: 18),
            Text(branding?.name ?? 'Welcome',
                textAlign: TextAlign.center, style: Sf.display(30)),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(
                color: Sf.sage50,
                borderRadius: BorderRadius.circular(Sf.radiusPill),
                border: Border.all(color: const Color(0xFFD8E6DA)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                        color: Sf.sage500, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 8),
                  Text(browseOnly ? 'Open · Call to order' : 'Open for orders',
                      style: Sf.body(13, weight: FontWeight.w600, color: Sf.sage700)),
                ],
              ),
            ),
            const SizedBox(height: 34),
            if (noneAvailable)
              Text(
                "This store isn't taking online orders right now. Please check back later.",
                textAlign: TextAlign.center,
                style: Sf.body(14.5, color: Sf.ink600, height: 1.5),
              )
            else
              _actionGrid(
                brand,
                showOrder: showOrder,
                browseOnly: browseOnly,
                showGift: showGift,
                showFeedback: showFeedback,
                showBuckets: showBuckets,
              ),
            const SizedBox(height: 30),
            _poweredBy(brand),
          ],
          ),
        ),
      ),
      ),
    );
  }

  /// Action cards in a 2-column grid. A lone card spans the full width so the
  /// primary CTA never sits as a half-width orphan.
  Widget _actionGrid(
    BrandPalette brand, {
    required bool showOrder,
    bool browseOnly = false,
    required bool showGift,
    required bool showFeedback,
    required bool showBuckets,
  }) {
    const cardHeight = 140.0;
    final cards = <Widget>[
      if (showOrder)
        _actionCard(
          icon: browseOnly ? Icons.menu_book_rounded : Icons.shopping_bag_outlined,
          title: browseOnly ? 'See the menu' : 'Place an order',
          subtitle: browseOnly ? 'Call us to order' : 'Browse the menu',
          onTap: onPlaceOrder,
          gradient: brand.gradient,
          shadow: brand.ctaShadow,
        ),
      if (showBuckets)
        _actionCard(
          icon: Icons.soup_kitchen_rounded,
          tint: Sf.olive50,
          iconColor: Sf.olive700,
          title: 'Soups & Stews',
          subtitle: 'Party-size buckets',
          onTap: onBuckets,
        ),
      if (showGift)
        _actionCard(
          icon: Icons.card_giftcard_rounded,
          tint: Sf.plum50,
          iconColor: Sf.plum600,
          title: 'Gifts',
          subtitle: 'Send a treat',
          onTap: onGift,
        ),
      if (showFeedback)
        _actionCard(
          icon: Icons.chat_bubble_outline_rounded,
          tint: Sf.sage50,
          iconColor: Sf.sage700,
          title: 'Feedback',
          subtitle: 'Tell us more',
          onTap: onFeedback,
        ),
    ];

    if (cards.length == 1) {
      return SizedBox(
        width: double.infinity,
        height: cardHeight,
        child: cards.first,
      );
    }

    return Column(
      children: [
        for (var i = 0; i < cards.length; i += 2) ...[
          if (i > 0) const SizedBox(height: 13),
          SizedBox(
            height: cardHeight,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: cards[i]),
                const SizedBox(width: 13),
                Expanded(
                  child: i + 1 < cards.length
                      ? cards[i + 1]
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  /// Storefront footer — platform attribution. Mirrors the legacy web
  /// storefront's "Powered by sheez" line, with the wordmark in the
  /// tenant's brand colour.
  Widget _poweredBy(BrandPalette brand) {
    return Text.rich(
      TextSpan(
        text: 'Powered by ',
        style: Sf.body(12, color: Sf.ink400),
        children: [
          TextSpan(
            text: 'Sheez',
            style: Sf.body(12, weight: FontWeight.w700, color: brand.brand500),
          ),
        ],
      ),
      textAlign: TextAlign.center,
    );
  }

  Widget _logo(StoreBranding? branding, BrandPalette brand) {
    if (branding?.logo != null && branding!.logo!.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(26),
        child: Image.network(branding.logo!, width: 92, height: 92, fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => _bundledLogo()),
      );
    }
    return _bundledLogo();
  }

  /// The bundled Sheez logo, for a store with no logo or one that fails to
  /// load. (This deployment serves a single store.)
  Widget _bundledLogo() {
    return Container(
      width: 92,
      height: 92,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(26),
        boxShadow: Sf.warmShadow,
      ),
      child: Image.asset('assets/sheez-logo.png', fit: BoxFit.contain),
    );
  }

  // ignore: unused_element
  Widget _monogram(StoreBranding? branding, BrandPalette brand) {
    final name = branding?.name ?? 'Store';
    final parts = name.trim().split(RegExp(r'\s+'));
    final initials = (parts.length >= 2
            ? '${parts[0][0]}${parts[1][0]}'
            : (name.length >= 2 ? name.substring(0, 2) : name))
        .toUpperCase();
    return Container(
      width: 92,
      height: 92,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        gradient: brand.gradient,
        borderRadius: BorderRadius.circular(26),
        boxShadow: brand.ctaShadow,
      ),
      child: Text(initials,
          style: Sf.display(30, color: Colors.white, letterSpacing: 0)),
    );
  }

  /// One action card. With [gradient] set it renders as the primary
  /// brand-gradient variant; otherwise a white surface card with a tinted
  /// icon box.
  Widget _actionCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Gradient? gradient,
    List<BoxShadow>? shadow,
    Color? tint,
    Color? iconColor,
  }) {
    final primary = gradient != null;
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: primary ? null : Sf.surface,
          gradient: gradient,
          borderRadius: BorderRadius.circular(20),
          border: primary ? null : Border.all(color: Sf.cream200),
          boxShadow: primary ? shadow : Sf.warmShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: primary ? Colors.white.withValues(alpha: .22) : tint,
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(icon,
                  color: primary ? Colors.white : iconColor, size: 21),
            ),
            const Spacer(),
            Text(title,
                style: Sf.display(16,
                    color: primary ? Colors.white : Sf.ink900)),
            const SizedBox(height: 2),
            Text(subtitle,
                style: Sf.body(12,
                    color: primary
                        ? Colors.white.withValues(alpha: .9)
                        : Sf.ink400)),
          ],
        ),
      ),
    );
  }
}
