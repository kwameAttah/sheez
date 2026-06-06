import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:go_router/go_router.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_shadows.dart';
import '../../../core/theme/app_typography.dart';
import 'landing_data.dart';

/// The eight content sections of the public landing page, ported from the web
/// client's `LandingPage.tsx`. Reuses the shared design tokens
/// (`AppColors` / `AppTypography` / `AppShadows`) so the page matches the rest
/// of the app 1:1. Section widgets are public; layout helpers are private.

const double _maxContent = 1200;
const double _wide = 900; // hero/feature rows go two-column at/above this
const double _heavyImageShadowAlpha = 0.18;

bool _isWide(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= _wide;

// ─────────────────────────── shared helpers ───────────────────────────

/// Fade + slide-up the child the first time it scrolls into view (the Flutter
/// analogue of the web's Framer Motion `whileInView`).
class _Reveal extends StatefulWidget {
  const _Reveal({required this.child});

  final Widget child;

  @override
  State<_Reveal> createState() => _RevealState();
}

int _revealSeq = 0;

class _RevealState extends State<_Reveal> {
  late final Key _key = ValueKey('landing_reveal_${_revealSeq++}');
  bool _shown = false;

  @override
  Widget build(BuildContext context) {
    return VisibilityDetector(
      key: _key,
      onVisibilityChanged: (info) {
        if (!_shown && mounted && info.visibleFraction > 0.08) {
          setState(() => _shown = true);
        }
      },
      child: _shown
          ? widget.child
              .animate()
              .fadeIn(duration: 500.ms, curve: Curves.easeOut)
              .slideY(
                begin: 0.1,
                end: 0,
                duration: 600.ms,
                curve: Curves.easeOutCubic,
              )
          : Opacity(opacity: 0, child: widget.child),
    );
  }
}

/// A pill badge (hero "Built for Ghana", feature pills).
class _Pill extends StatelessWidget {
  const _Pill(this.label, {required this.tone, this.uppercase = false, this.dot = false});

  final String label;
  final LandingTone tone;
  final bool uppercase;
  final bool dot;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = tone == LandingTone.brand
        ? (AppColors.brand100, AppColors.brand700)
        : (AppColors.sage100, AppColors.sage700);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
            ),
            const SizedBox(width: 7),
          ],
          Text(
            uppercase ? label.toUpperCase() : label,
            style: TextStyle(
              color: fg,
              fontSize: uppercase ? 11 : 13,
              fontWeight: FontWeight.w600,
              letterSpacing: uppercase ? 0.8 : 0,
            ),
          ),
        ],
      ),
    );
  }
}

/// macOS-style browser chrome wrapping a screenshot.
class _BrowserFrame extends StatelessWidget {
  const _BrowserFrame({required this.asset, this.shadow});

  final String asset;
  final List<BoxShadow>? shadow;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: shadow ?? AppShadows.card,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: const BoxDecoration(
              color: AppColors.charcoal50,
              border: Border(bottom: BorderSide(color: AppColors.charcoal100)),
            ),
            child: Row(
              children: [
                _dot(const Color(0xFFFF5F57)),
                const SizedBox(width: 6),
                _dot(const Color(0xFFFEBC2E)),
                const SizedBox(width: 6),
                _dot(const Color(0xFF28C840)),
                Expanded(
                  child: Center(
                    child: Container(
                      height: 16,
                      constraints: const BoxConstraints(maxWidth: 200),
                      margin: const EdgeInsets.symmetric(horizontal: 24),
                      decoration: BoxDecoration(
                        color: AppColors.charcoal100.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 40),
              ],
            ),
          ),
          Image.asset(asset, width: double.infinity, fit: BoxFit.fitWidth),
        ],
      ),
    );
  }

  Widget _dot(Color c) =>
      Container(width: 10, height: 10, decoration: BoxDecoration(color: c, shape: BoxShape.circle));
}

/// Phone mockup with a notch (mobile/QR section).
class _PhoneFrame extends StatelessWidget {
  const _PhoneFrame({required this.asset});

  final String asset;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.charcoal900,
        borderRadius: BorderRadius.circular(40),
        boxShadow: const [
          BoxShadow(color: Color(0x40000000), blurRadius: 40, offset: Offset(0, 22)),
        ],
      ),
      padding: const EdgeInsets.all(6),
      child: Stack(
        alignment: Alignment.topCenter,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(34),
            child: Image.asset(asset, fit: BoxFit.fitWidth, width: double.infinity),
          ),
          Container(
            width: 78,
            height: 20,
            decoration: const BoxDecoration(
              color: AppColors.charcoal900,
              borderRadius: BorderRadius.vertical(bottom: Radius.circular(14)),
            ),
          ),
        ],
      ),
    );
  }
}

/// Primary pill CTA (brand-filled, or white-on-dark when [light]).
class _PrimaryCta extends StatelessWidget {
  const _PrimaryCta({required this.label, required this.onTap, this.light = false});

  final String label;
  final VoidCallback onTap;
  final bool light;

  @override
  Widget build(BuildContext context) {
    final bg = light ? Colors.white : AppColors.brand500;
    final fg = light ? AppColors.brand700 : Colors.white;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        boxShadow: light ? AppShadows.card : AppShadows.warm,
      ),
      child: Material(
        color: bg,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(color: fg, fontWeight: FontWeight.w600, fontSize: 15),
                ),
                const SizedBox(width: 8),
                Icon(Icons.arrow_forward_rounded, color: fg, size: 18),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Outlined pill CTA.
class _SecondaryCta extends StatelessWidget {
  const _SecondaryCta({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const border = AppColors.charcoal200;
    const fg = AppColors.charcoal600;
    return Material(
      color: Colors.transparent,
      shape: StadiumBorder(side: BorderSide(color: border)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
          child: Text(
            label,
            style: TextStyle(color: fg, fontWeight: FontWeight.w600, fontSize: 15),
          ),
        ),
      ),
    );
  }
}

/// Centered eyebrow + title (+ optional subtitle) header used by most sections.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    this.eyebrow,
    required this.title,
    this.subtitle,
    this.dark = false,
  });

  final String? eyebrow;
  final String title;
  final String? subtitle;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final wide = _isWide(context);
    final eyebrowColor = dark ? AppColors.brand400 : AppColors.brand600;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (eyebrow != null) ...[
          Text(
            eyebrow!.toUpperCase(),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: eyebrowColor,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.5,
            ),
          ),
          const SizedBox(height: 14),
        ],
        Text(
          title,
          textAlign: TextAlign.center,
          style: AppTypography.display(
            size: wide ? 42 : 32,
            color: dark ? Colors.white : AppColors.charcoal950,
            height: 1.15,
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 16),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: Text(
              subtitle!,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppColors.charcoal400,
                fontSize: 17,
                height: 1.5,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Full-bleed solid-color section with vertically-padded, width-capped content.
class _Section extends StatelessWidget {
  const _Section({required this.child, this.color});

  final Widget child;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final wide = _isWide(context);
    return Container(
      width: double.infinity,
      color: color,
      padding: EdgeInsets.symmetric(vertical: wide ? 112 : 72),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _maxContent),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: child,
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────── 1. Hero ───────────────────────────

class LandingHero extends StatelessWidget {
  const LandingHero({
    super.key,
    required this.scrollController,
    required this.onGetStarted,
    required this.onSeeFeatures,
  });

  final ScrollController scrollController;
  final VoidCallback onGetStarted;
  final VoidCallback onSeeFeatures;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= _wide;

    final content = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _maxContent),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 120, 24, 72),
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(flex: 5, child: _text(context, wide)),
                    const SizedBox(width: 56),
                    Expanded(flex: 6, child: _image(context)),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _text(context, wide),
                    const SizedBox(height: 48),
                    _image(context),
                  ],
                ),
        ),
      ),
    );

    return ClipRect(
      child: Container(
        width: double.infinity,
        constraints: BoxConstraints(minHeight: wide ? size.height : 0),
        color: AppColors.cream50,
        child: Stack(
          children: [
            Positioned.fill(child: _blobs()),
            content,
          ],
        ),
      ),
    );
  }

  Widget _text(BuildContext context, bool wide) {
    final headlineSize = MediaQuery.sizeOf(context).width >= 1100
        ? 64.0
        : (wide ? 50.0 : 40.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const _Pill('Built for Ghana', tone: LandingTone.sage, dot: true),
        const SizedBox(height: 28),
        Text.rich(
          TextSpan(
            children: [
              const TextSpan(text: 'Run your food business, '),
              TextSpan(
                text: 'effortlessly',
                style: TextStyle(
                  color: AppColors.brand600,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ],
          ),
          style: AppTypography.display(
            size: headlineSize,
            color: AppColors.charcoal950,
            height: 1.08,
          ),
        ),
        const SizedBox(height: 20),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Text(
            'The heart of your food business',
            style: TextStyle(
              fontSize: wide ? 20 : 17,
              color: AppColors.charcoal400,
              height: 1.5,
            ),
          ),
        ),
        const SizedBox(height: 36),
        Wrap(
          spacing: 14,
          runSpacing: 12,
          children: [
            _PrimaryCta(label: 'Get Started Free', onTap: onGetStarted),
            _SecondaryCta(label: 'See Features', onTap: onSeeFeatures),
          ],
        ),
      ],
    )
        .animate()
        .fadeIn(duration: 600.ms, curve: Curves.easeOut)
        .slideY(begin: 0.12, end: 0, duration: 700.ms, curve: Curves.easeOutCubic);
  }

  Widget _image(BuildContext context) {
    final frame = _BrowserFrame(
      asset: '$kLandingAssets/pos.png',
      shadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: _heavyImageShadowAlpha),
          blurRadius: 80,
          spreadRadius: -15,
          offset: const Offset(0, 25),
        ),
      ],
    ).animate().fadeIn(duration: 800.ms, delay: 200.ms, curve: Curves.easeOut);

    // Subtle parallax: the mockup drifts slower than the page as it scrolls.
    return AnimatedBuilder(
      animation: scrollController,
      builder: (_, child) {
        final offset = scrollController.hasClients ? scrollController.offset : 0.0;
        final dy = (offset * 0.06).clamp(-40.0, 40.0);
        return Transform.translate(offset: Offset(0, dy), child: child);
      },
      child: frame,
    );
  }

  Widget _blobs() {
    return IgnorePointer(
      child: Stack(
        children: [
          Positioned(top: 40, right: 20, child: _blob(360, AppColors.brand200, 0.25)),
          Positioned(bottom: 20, left: 0, child: _blob(420, AppColors.sage200, 0.18)),
        ],
      ),
    );
  }

  Widget _blob(double d, Color c, double opacity) {
    return Container(
      width: d,
      height: d,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [c.withValues(alpha: opacity), c.withValues(alpha: 0)],
        ),
      ),
    );
  }
}

// ─────────────────────────── 2. Features ───────────────────────────

class LandingFeatures extends StatelessWidget {
  const LandingFeatures({super.key});

  @override
  Widget build(BuildContext context) {
    final wide = _isWide(context);
    return _Section(
      color: Colors.white,
      child: Column(
        children: [
          const _SectionHeader(
            eyebrow: 'Features',
            title: 'Everything your kitchen needs',
          ),
          SizedBox(height: wide ? 80 : 56),
          for (int i = 0; i < kLandingFeatures.length; i++) ...[
            if (i > 0) SizedBox(height: wide ? 104 : 72),
            _Reveal(child: _FeatureRow(feature: kLandingFeatures[i], reverse: i.isOdd)),
          ],
        ],
      ),
    );
  }
}

class _FeatureRow extends StatelessWidget {
  const _FeatureRow({required this.feature, required this.reverse});

  final LandingFeature feature;
  final bool reverse;

  @override
  Widget build(BuildContext context) {
    final wide = _isWide(context);
    final image = _BrowserFrame(asset: feature.image, shadow: AppShadows.card);
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _Pill(feature.pill, tone: feature.pillTone, uppercase: true),
        const SizedBox(height: 16),
        Text(
          feature.title,
          style: AppTypography.display(size: wide ? 34 : 27, color: AppColors.charcoal950),
        ),
        const SizedBox(height: 14),
        Text(
          feature.description,
          style: const TextStyle(fontSize: 17, color: AppColors.charcoal400, height: 1.5),
        ),
        const SizedBox(height: 22),
        for (final bullet in feature.bullets)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  margin: const EdgeInsets.only(top: 1),
                  width: 20,
                  height: 20,
                  decoration: const BoxDecoration(color: AppColors.sage100, shape: BoxShape.circle),
                  child: const Icon(Icons.check_rounded, size: 13, color: AppColors.sage600),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    bullet,
                    style: const TextStyle(color: AppColors.charcoal600, fontSize: 15, height: 1.4),
                  ),
                ),
              ],
            ),
          ),
      ],
    );

    if (!wide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [image, const SizedBox(height: 28), text],
      );
    }

    final imageBox = Expanded(flex: 58, child: image);
    final textBox = Expanded(flex: 42, child: text);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: reverse
          ? [textBox, const SizedBox(width: 56), imageBox]
          : [imageBox, const SizedBox(width: 56), textBox],
    );
  }
}

// ─────────────────────────── 3. Mobile / QR ───────────────────────────

class LandingMobile extends StatelessWidget {
  const LandingMobile({super.key});

  @override
  Widget build(BuildContext context) {
    final wide = _isWide(context);
    return _Section(
      color: AppColors.charcoal950,
      child: Column(
        children: [
          const _SectionHeader(
            eyebrow: 'Mobile',
            title: 'Your customers order from their phones',
            subtitle:
                'Customers scan a QR code to browse your menu, place orders, and leave feedback — all from their phone.',
            dark: true,
          ),
          SizedBox(height: wide ? 56 : 40),
          _Reveal(child: _phones(wide)),
        ],
      ),
    );
  }

  Widget _phones(bool wide) {
    final items = <Widget>[
      for (final phone in kLandingPhones)
        SizedBox(
          width: wide ? 240 : 210,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _PhoneFrame(asset: phone.image),
              const SizedBox(height: 16),
              Text(
                phone.caption,
                style: const TextStyle(
                  color: AppColors.charcoal300,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
    ];

    if (wide) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (int i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: 40),
            items[i],
          ],
        ],
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (int i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: 20),
            items[i],
          ],
        ],
      ),
    );
  }
}

// ─────────────────────────── 4. Benefits ───────────────────────────

class LandingBenefits extends StatelessWidget {
  const LandingBenefits({super.key});

  @override
  Widget build(BuildContext context) {
    return _Section(
      color: AppColors.cream50,
      child: Column(
        children: [
          const _SectionHeader(eyebrow: 'Why goFoodBase', title: 'Built different'),
          const SizedBox(height: 48),
          LayoutBuilder(
            builder: (context, c) {
              final cols = c.maxWidth >= 880 ? 3 : (c.maxWidth >= 560 ? 2 : 1);
              const gap = 20.0;
              final itemW = (c.maxWidth - gap * (cols - 1)) / cols;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final b in kLandingBenefits)
                    SizedBox(width: itemW, child: _BenefitCard(benefit: b)),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _BenefitCard extends StatefulWidget {
  const _BenefitCard({required this.benefit});

  final LandingBenefit benefit;

  @override
  State<_BenefitCard> createState() => _BenefitCardState();
}

class _BenefitCardState extends State<_BenefitCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final b = widget.benefit;
    final (tileBg, iconColor) = b.tone == LandingTone.brand
        ? (AppColors.brand100, AppColors.brand600)
        : (AppColors.sage100, AppColors.sage600);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
        transform: _hover ? Matrix4.translationValues(0, -4, 0) : Matrix4.identity(),
        padding: const EdgeInsets.all(26),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppColors.cream200),
          boxShadow: _hover ? AppShadows.warm : AppShadows.card,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(color: tileBg, borderRadius: BorderRadius.circular(12)),
              child: Icon(b.icon, size: 22, color: iconColor),
            ),
            const SizedBox(height: 20),
            Text(b.title, style: AppTypography.display(size: 20, color: AppColors.charcoal950)),
            const SizedBox(height: 8),
            Text(
              b.description,
              style: const TextStyle(color: AppColors.charcoal400, fontSize: 14, height: 1.5),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────── 5. Business types ───────────────────────────

class LandingBusinesses extends StatelessWidget {
  const LandingBusinesses({super.key});

  @override
  Widget build(BuildContext context) {
    return _Section(
      color: Colors.white,
      child: Column(
        children: [
          const _SectionHeader(
            title: 'Built for every food business',
            subtitle: 'From street food to sit-down dining, goFoodBase fits your kitchen.',
          ),
          const SizedBox(height: 48),
          LayoutBuilder(
            builder: (context, c) {
              final cols = c.maxWidth >= 880 ? 3 : 2;
              const gap = 16.0;
              final itemW = (c.maxWidth - gap * (cols - 1)) / cols;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final biz in kLandingBusinesses)
                    SizedBox(width: itemW, child: _BusinessCard(business: biz)),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _BusinessCard extends StatefulWidget {
  const _BusinessCard({required this.business});

  final LandingBusiness business;

  @override
  State<_BusinessCard> createState() => _BusinessCardState();
}

class _BusinessCardState extends State<_BusinessCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final biz = widget.business;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
        decoration: BoxDecoration(
          color: _hover ? AppColors.brand50.withValues(alpha: 0.4) : Colors.transparent,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: _hover ? AppColors.brand200 : AppColors.cream200),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: AppColors.cream100,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(biz.icon, size: 22, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 16),
            Text(
              biz.title,
              textAlign: TextAlign.center,
              style: AppTypography.display(size: 18, color: AppColors.charcoal950),
            ),
            const SizedBox(height: 4),
            Text(
              biz.description,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.charcoal400, fontSize: 13.5, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────── 6. CTA ───────────────────────────

class LandingCta extends StatelessWidget {
  const LandingCta({super.key, required this.onGetStarted});

  final VoidCallback onGetStarted;

  @override
  Widget build(BuildContext context) {
    final wide = _isWide(context);
    return ClipRect(
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.symmetric(vertical: wide ? 104 : 72),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [AppColors.brand700, AppColors.brand600, AppColors.brand500],
          ),
        ),
        child: Stack(
          children: [
            Positioned(top: -70, right: -50, child: _circle(280)),
            Positioned(bottom: -60, left: -50, child: _circle(220)),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: _Reveal(
                    child: Column(
                      children: [
                        Text(
                          'Start running your food business today',
                          textAlign: TextAlign.center,
                          style: AppTypography.display(
                            size: wide ? 42 : 32,
                            color: Colors.white,
                            height: 1.15,
                          ),
                        ),
                        const SizedBox(height: 18),
                        const Text(
                          'Free plan. No credit card. Set up in 2 minutes.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: AppColors.brand100, fontSize: 17),
                        ),
                        const SizedBox(height: 36),
                        _PrimaryCta(
                          label: 'Get Started Free',
                          onTap: onGetStarted,
                          light: true,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _circle(double d) => Container(
        width: d,
        height: d,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.06),
          shape: BoxShape.circle,
        ),
      );
}

// ─────────────────────────── 7. Footer ───────────────────────────

class LandingFooter extends StatelessWidget {
  const LandingFooter({super.key});

  @override
  Widget build(BuildContext context) {
    final year = DateTime.now().year;
    return Container(
      width: double.infinity,
      color: AppColors.charcoal950,
      padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 24),
      child: Column(
        children: [
          Text('goFoodBase', style: AppTypography.display(size: 20, color: Colors.white)),
          const SizedBox(height: 16),
          // Discreet sign-in for already-registered users (kept out of the navbar).
          Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => context.go('/login'),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                child: Text(
                  'Sign in',
                  style: TextStyle(
                    color: AppColors.charcoal300,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            '© $year goFoodBase. All rights reserved.',
            style: const TextStyle(color: AppColors.charcoal600, fontSize: 12),
          ),
          const SizedBox(height: 6),
          const Text(
            'Powered by Hirobase',
            style: TextStyle(color: AppColors.charcoal500, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
