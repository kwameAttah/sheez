import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart' as fb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/providers.dart';
import 'package:foodbase_mobile/src/features/auth/application/auth_controller.dart';

/// The app must never be pinned on the brand splash forever.
///
/// Reported 2026-09-09: the POS worked on the operator's laptop and hung on the
/// tablet's splash — in a normal tab as well as the installed PWA. The cause was
/// not the service worker: Flutter had already painted (the stuck screen was
/// `SplashPage`, a Dart widget). `AuthController.build()` awaited the FIRST
/// `authStateChanges()` emission with no bound, and on web that emission needs
/// Firebase Auth's own persistence (IndexedDB) plus its gstatic helper frame. A
/// browser that denies either emits NOTHING — not an error, nothing — so:
///
///   * `AuthController.build()` never completed,
///   * auth stayed `isLoading && !hasValue`,
///   * `app_router.dart` holds EVERY route on `/splash` in that state,
///   * `SplashPage._boot()` awaited the same future.
///
/// A permanent hang with no error and no retry. These tests pin the escape.
///
/// The load-bearing detail is that the timeout RESOLVES the state rather than
/// merely letting the splash navigate: a value-less state is exactly what sends
/// the router back to `/splash`, so bounding the wait in the page instead would
/// have produced a loop.
void main() {
  group('the first auth resolution is bounded', () {
    testWidgets('a stream that never emits still RESOLVES to signed-out',
        (tester) async {
      final container = ProviderContainer(overrides: [
        authStateChangesProvider.overrideWith((ref) => _never()),
      ]);
      addTearDown(container.dispose);

      AsyncValue<AuthState>? seen;
      container.listen(authControllerProvider, (_, next) => seen = next,
          fireImmediately: true);

      // Before the budget elapses we are deliberately still waiting: flashing
      // /login at a user whose session is mid-restore is the bug this await
      // exists to prevent, so it must NOT resolve early.
      await tester.pump(const Duration(seconds: 5));
      expect(container.read(authControllerProvider).hasValue, isFalse,
          reason: 'must still be restoring at 5s, not flashing /login');

      // Past the budget it resolves — and resolving is what frees the router.
      await tester.pump(AuthController.firstAuthEmissionTimeout);
      await tester.pump(const Duration(seconds: 1));

      final state = container.read(authControllerProvider);
      expect(state.hasValue, isTrue,
          reason: 'a value-less state is what pins the router on /splash');
      expect(state.value, AuthState.empty);
      expect(state.value!.isAuthenticated, isFalse);
      expect(seen?.hasValue, isTrue);
    });

    testWidgets('the router can leave /splash once it resolves',
        (tester) async {
      // The guard's own condition, verbatim from app_router.dart:145 — this is
      // the line that made the hang total, so it is asserted against the state
      // the timeout produces rather than described in a comment.
      final container = ProviderContainer(overrides: [
        authStateChangesProvider.overrideWith((ref) => _never()),
      ]);
      addTearDown(container.dispose);
      container.listen(authControllerProvider, (_, __) {},
          fireImmediately: true);

      bool heldOnSplash() {
        final auth = container.read(authControllerProvider);
        return auth.isLoading && !auth.hasValue;
      }

      await tester.pump(const Duration(seconds: 1));
      expect(heldOnSplash(), isTrue, reason: 'held while restoring');

      await tester.pump(AuthController.firstAuthEmissionTimeout);
      await tester.pump(const Duration(seconds: 1));
      expect(heldOnSplash(), isFalse,
          reason: 'the guard must be able to route to /login');
    });

    test('the budget is generous but finite', () {
      // The first emission is a LOCAL persistence read, not a network call, so
      // this is not a connection-speed budget. Finite is the whole point.
      expect(AuthController.firstAuthEmissionTimeout.inSeconds,
          greaterThanOrEqualTo(5));
      expect(AuthController.firstAuthEmissionTimeout.inSeconds,
          lessThanOrEqualTo(20));
    });
  });
}

/// Never emits, never closes.
Stream<fb.User?> _never() => StreamController<fb.User?>().stream;
