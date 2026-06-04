import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/application/auth_controller.dart';
import '../data/audit_repository.dart';

/// Wraps the routed content and emits a `NAVIGATION/VIEW` audit event whenever
/// the location changes. Fire-and-forget — never blocks navigation. Only runs
/// for authenticated users (the shell only renders when signed in).
class PageViewAuditor extends ConsumerStatefulWidget {
  const PageViewAuditor({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  @override
  ConsumerState<PageViewAuditor> createState() => _PageViewAuditorState();
}

class _PageViewAuditorState extends ConsumerState<PageViewAuditor> {
  String? _lastLogged;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _log(widget.location));
  }

  @override
  void didUpdateWidget(PageViewAuditor old) {
    super.didUpdateWidget(old);
    if (old.location != widget.location) _log(widget.location);
  }

  void _log(String location) {
    if (location == _lastLogged) return;
    final authed =
        ref.read(authControllerProvider).valueOrNull?.isAuthenticated ?? false;
    if (!authed) return;
    _lastLogged = location;
    // Don't await — page-view logging must never delay the UI.
    ref.read(auditRepositoryProvider).logClientEvent(
      action: 'VIEW',
      category: 'NAVIGATION',
      details: {'path': location},
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
