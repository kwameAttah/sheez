import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../auth/application/auth_controller.dart';

/// White brand splash shown on launch while the first auth resolution is in
/// flight. It owns leaving itself (the router guard never bounces `/splash`),
/// holding for a brief minimum so the brand mark doesn't merely flash.
class SplashPage extends ConsumerStatefulWidget {
  const SplashPage({super.key, this.from});

  /// Where to head once auth resolves — the route the user refreshed on,
  /// captured by the router guard. Falls back to /dashboard.
  final String? from;

  @override
  ConsumerState<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends ConsumerState<SplashPage> {
  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    await Future.wait([
      Future<void>.delayed(const Duration(milliseconds: 1500)),
      // Await the first auth resolution; swallow errors so a failed hydrate
      // still lets us leave the splash (the guard then routes to /login).
      ref
          .read(authControllerProvider.future)
          .then<AuthState?>((v) => v)
          .catchError((_) => null),
    ]);
    if (!mounted) return;
    // Head back to the page the user refreshed on (or /dashboard); the router's
    // redirect guard re-routes to /login or /change-password if the resolved
    // auth state requires it.
    final dest = widget.from;
    context.go(dest == null || dest.isEmpty ? '/dashboard' : dest);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Stack(
          children: [
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Image.asset(
                    'assets/go-foodbase-logo.png',
                    width: 240,
                    fit: BoxFit.contain,
                  ),
                  const SizedBox(height: 18),
                  Text(
                    'The heart of your food business',
                    style: AppTypography.display(size: 16)
                        .copyWith(color: AppColors.charcoal500),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
            const Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: EdgeInsets.only(bottom: 24),
                child: Text(
                  'powered by Hirobase',
                  style: TextStyle(
                    color: AppColors.charcoal400,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 0.2,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
