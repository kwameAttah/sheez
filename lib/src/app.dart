import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/config/app_config.dart';
import 'core/theme/app_theme.dart';
import 'core/web/orientation_lock.dart';
import 'features/system_update/system_update.dart';
import 'routing/app_router.dart';

/// Global messenger so the post-reload "update landed" confirmation can be shown
/// from outside any Scaffold (an app update applies via a full page reload).
final scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

class FoodbaseApp extends ConsumerWidget {
  const FoodbaseApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(goRouterProvider);
    return MaterialApp.router(
      // White-label: on a tenant's custom domain the browser tab carries the
      // tenant's host, not the shared brand (index.html applies the same rule
      // pre-boot, so the title never flashes "goFoodBase").
      title: AppConfig.isCustomHost ? Uri.base.host : 'goFoodBase',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: scaffoldMessengerKey,
      theme: AppTheme.light,
      routerConfig: router,
      builder: (context, child) =>
          _OrientationGuard(child: child ?? const SizedBox.shrink()),
    );
  }
}

/// Locks the PWA orientation by device class: tablets default to portrait,
/// phones to landscape. Runs where [MediaQuery] is available so device class is
/// known, and re-applies only when that class actually changes.
class _OrientationGuard extends StatefulWidget {
  const _OrientationGuard({required this.child});

  final Widget child;

  @override
  State<_OrientationGuard> createState() => _OrientationGuardState();
}

class _OrientationGuardState extends State<_OrientationGuard> {
  bool? _lastIsTablet;

  @override
  void initState() {
    super.initState();
    // One-shot: if we just reloaded to apply an app update, confirm the result
    // so it isn't silent. takeUpdatePending() returns the version we left FROM
    // (null on a normal launch); same version ⇒ we were already current.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final from = takeUpdatePending();
      if (from == null) return;
      final now = AppConfig.appVersion;
      scaffoldMessengerKey.currentState?.showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(from == now
            ? "You're on the latest version (v$now)."
            : 'Updated to v$now ✓'),
      ));
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // shortestSide >= 600 is the standard Flutter tablet cutoff. shortestSide
    // (not width) is used so the class is stable across rotation.
    final isTablet = MediaQuery.sizeOf(context).shortestSide >= 600;
    if (isTablet != _lastIsTablet) {
      _lastIsTablet = isTablet;
      applyOrientationLock(isTablet: isTablet);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
