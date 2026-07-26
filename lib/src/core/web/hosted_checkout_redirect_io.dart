/// Non-web stub. Callers are `kIsWeb`-guarded (mobile uses the in-app WebView
/// checkout instead), so this can only be reached by a wiring mistake.
Future<void> redirectToHostedCheckout(String url) {
  throw UnsupportedError('Same-tab checkout redirect is web-only.');
}
