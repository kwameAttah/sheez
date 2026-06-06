import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_shadows.dart';
import 'landing_sections.dart';
import 'signup_dialog.dart';

/// Public marketing landing page served at `/`. A faithful Flutter port of the
/// web client's `client/src/features/landing/LandingPage.tsx`:
///   navbar (logo + Sign In → /login) · hero · features · mobile/QR · benefits ·
///   business types · CTA · footer, plus the "Get Started Free" lead-capture
///   dialog ([showSignupDialog]).
///
/// On web this renders when a visitor hits `/`; the router redirect sends
/// logged-in users to `/dashboard` instead (see app_router.dart).
class LandingPage extends StatefulWidget {
  const LandingPage({super.key});

  @override
  State<LandingPage> createState() => _LandingPageState();
}

const double _navMaxContent = 1200;

class _LandingPageState extends State<LandingPage> {
  final _scroll = ScrollController();
  final _featuresKey = GlobalKey();
  bool _scrolled = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  void _onScroll() {
    final scrolled = _scroll.offset > 20;
    if (scrolled != _scrolled) setState(() => _scrolled = scrolled);
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _scrollToFeatures() {
    final ctx = _featuresKey.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 600),
      curve: Curves.easeInOutCubic,
    );
  }

  void _getStarted() => showSignupDialog(context);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.cream50,
      body: Stack(
        children: [
          Positioned.fill(
            child: SingleChildScrollView(
              controller: _scroll,
              child: Column(
                children: [
                  LandingHero(
                    scrollController: _scroll,
                    onGetStarted: _getStarted,
                    onSeeFeatures: _scrollToFeatures,
                  ),
                  LandingFeatures(key: _featuresKey),
                  const LandingMobile(),
                  const LandingBenefits(),
                  const LandingBusinesses(),
                  LandingCta(onGetStarted: _getStarted),
                  const LandingFooter(),
                ],
              ),
            ),
          ),
          _LandingNavbar(
            scrolled: _scrolled,
            onStartFree: _getStarted,
            onSignIn: () => context.go('/login'),
          ),
        ],
      ),
    );
  }
}

/// Fixed top navigation: brand logo + a "Sign In" pill that routes to `/login`.
/// Translucent over the hero, gaining a cream background + hairline border once
/// the page is scrolled.
class _LandingNavbar extends StatelessWidget {
  const _LandingNavbar({
    required this.scrolled,
    required this.onStartFree,
    required this.onSignIn,
  });

  final bool scrolled;
  final VoidCallback onStartFree;
  final VoidCallback onSignIn;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        decoration: BoxDecoration(
          color: scrolled
              ? AppColors.cream50.withValues(alpha: 0.92)
              : Colors.transparent,
          border: scrolled
              ? Border(bottom: BorderSide(color: Colors.black.withValues(alpha: 0.05)))
              : null,
        ),
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _navMaxContent),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Image.asset(
                      'assets/go-foodbase-logo.png',
                      height: 34,
                      fit: BoxFit.contain,
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Discreet — signing in is for already-registered users.
                        _NavSignInLink(onTap: onSignIn),
                        const SizedBox(width: 14),
                        _StartFreeButton(onTap: onStartFree),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Discreet text link → /login, for users who already have an account.
class _NavSignInLink extends StatelessWidget {
  const _NavSignInLink({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Text(
            'Sign in',
            style: TextStyle(
              color: AppColors.charcoal500,
              fontWeight: FontWeight.w500,
              fontSize: 14,
            ),
          ),
        ),
      ),
    );
  }
}

/// Primary navbar CTA → opens the sign-up lead form.
class _StartFreeButton extends StatelessWidget {
  const _StartFreeButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        boxShadow: AppShadows.warm,
      ),
      child: Material(
        color: AppColors.brand500,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            child: Text(
              'Start for free',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: 14,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
