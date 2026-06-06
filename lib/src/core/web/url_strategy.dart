/// Cross-platform entry point for configuring the web URL strategy.
///
/// On web this switches go_router from the default hash URLs (`/#/login`) to
/// clean path URLs (`/login`), so the public landing page is served at the real
/// root `/`. Firebase Hosting already rewrites every path to `/index.html`
/// (see `firebase.json`, site `gofoodbasev2`), which is what path URLs require.
///
/// On mobile/desktop there is no browser URL, so the implementation is a no-op.
library;

export 'url_strategy_io.dart' if (dart.library.js_interop) 'url_strategy_web.dart';
