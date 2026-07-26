import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Navigates the current tab to the hosted checkout at [url].
///
/// The returned future completes ONLY if this exact page instance comes back to
/// life — the customer pressed back / swiped back from the checkout and the
/// browser revived the page from its back/forward cache. Callers treat that as
/// a cancelled payment (the created order is kept and pay-again is offered).
///
/// On the normal path the future simply never completes: the page unloads, the
/// customer pays (or cancels) on Paystack, and Paystack redirects the tab to
/// the server's `?payref=` callback, which boots a fresh app instance that
/// verifies the reference. When the browser declines to cache the page, back
/// lands on that fresh boot too — either way no code here is left running.
Future<void> redirectToHostedCheckout(String url) {
  final completer = Completer<void>();
  late final JSFunction onPageShow;
  onPageShow = ((web.Event e) {
    // `persisted` is true only for a back/forward-cache revival — the initial
    // load's pageshow (persisted: false) predates this listener anyway.
    if ((e as web.PageTransitionEvent).persisted && !completer.isCompleted) {
      web.window.removeEventListener('pageshow', onPageShow);
      completer.complete();
    }
  }).toJS;
  // Listen before navigating so a lightning-fast back can't slip past.
  web.window.addEventListener('pageshow', onPageShow);
  web.window.location.assign(url);
  return completer.future;
}
