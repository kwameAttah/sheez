import 'package:flutter/foundation.dart' show kIsWeb;

/// Runtime configuration.
///
/// Override at build/run time:
///
/// ```sh
/// flutter run --dart-define=API_BASE_URL=https://your-domain/api
/// ```
class AppConfig {
  const AppConfig._();

  /// Base URL for the Express REST API. Must include the `/api` suffix.
  ///
  /// On **web**, the app is served from the same Firebase Hosting origin that
  /// proxies `/api/**` to Cloud Run (see `firebase.json` rewrites), so we use a
  /// **relative, same-origin** base. The browser resolves `/api/...` against the
  /// page's own origin, so the build works unchanged on every host it's deployed
  /// to (`sheez-app.web.app`, `sheez-app.web.app`, custom domains) and never
  /// triggers a cross-origin CORS preflight.
  ///
  /// Hard-coding an absolute origin here is what broke login: a build served
  /// from `sheez-app.web.app` was calling `https://sheez-app.web.app/api`,
  /// a different origin, so the preflight was rejected.
  ///
  /// On **native** (Android/iOS) there is no document origin, so an absolute URL
  /// is required (and CORS does not apply). Override either via `API_BASE_URL`.
  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: kIsWeb ? '/api' : 'https://sheez-app.web.app/api',
  );

  /// Origin of the public web storefront (the site that serves `/order/:slug`,
  /// which customers reach by scanning a store's QR code). This is the same
  /// origin that hosts this app (`sheez-app.web.app`); the storefront is
  /// co-hosted under the `/order` subpath. Override when the public site lives
  /// on a different origin (e.g. a custom domain):
  ///
  /// ```sh
  /// flutter run --dart-define=PUBLIC_SITE_BASE_URL=https://your-domain
  /// ```
  static const String publicSiteBaseUrl = String.fromEnvironment(
    'PUBLIC_SITE_BASE_URL',
    defaultValue: 'https://sheez-app.web.app',
  );

  /// The store whose public storefront is served at the bare root (`/`). This
  /// deployment is a single-store site, so the base URL opens that store's
  /// ordering page directly instead of a marketing landing page.
  static const String defaultStoreSlug = String.fromEnvironment(
    'DEFAULT_STORE_SLUG',
    defaultValue: 'sheez',
  );

  /// The store's slogan, shown under its name on the storefront, splash and
  /// sign-in screens.
  static const String slogan = String.fromEnvironment(
    'STORE_SLOGAN',
    defaultValue: 'Delicious Delicacies',
  );

  /// Where the SheezScan Android app (face check-in for meal programmes) is
  /// downloaded from. Replace the file at this address to ship a new build.
  static const String scannerApkUrl = String.fromEnvironment(
    'SCANNER_APK_URL',
    defaultValue:
        'https://storage.googleapis.com/sheez-app.firebasestorage.app/downloads/sheezscan.apk',
  );

  /// The base origin customer-facing links are built on. Prefers the tenant's
  /// active custom domain ([customHost], e.g. `app.acme.com`) so shared links
  /// stay on the tenant's branded host; otherwise the shared public site.
  static String _publicBase(String? customHost) =>
      (customHost != null && customHost.isNotEmpty)
          ? 'https://$customHost'
          : publicSiteBaseUrl;

  /// The public ordering URL a customer lands on after scanning [slug]'s QR.
  /// Pass the tenant's active [customHost] (from `StoreSettings.customDomainHost`)
  /// to brand the link with the tenant's own domain.
  static String publicOrderUrl(String slug, {String? customHost}) =>
      '${_publicBase(customHost)}/order/$slug';

  /// The link-only pre-ordering URL (`/p/:slug/:token`) — shared with selected
  /// customers and used as the Paystack return callback for a private order.
  static String preOrderUrl(String slug, String token, {String? customHost}) =>
      '${_publicBase(customHost)}/p/$slug/$token';

  /// A prospective shop's store-application link (`/apply/:token`). Always on
  /// the shared Sheez host — a lead has no tenant, so there is no custom
  /// domain to brand it with, and the page is deliberately Sheez's.
  static String applyUrl(String token) => '$publicSiteBaseUrl/apply/$token';

  /// The public renewal link (`/renew/:token`) sent by SMS when a store's
  /// trial/subscription has lapsed. Always the shared platform host — this is a
  /// Sheez bill, not the tenant's own storefront, so a custom domain must
  /// never brand it.
  static String renewUrl(String token) => '$publicSiteBaseUrl/renew/$token';

  /// Hosts that serve the shared multi-tenant app (not a tenant's own domain).
  static const Set<String> _firstPartyHosts = {
    'sheez-app.web.app',
    'sheez-app.firebaseapp.com',
    'localhost',
    '127.0.0.1',
  };

  /// True when the web app is served from a tenant's custom domain
  /// (white-label, e.g. `app.acme.com`). On a custom host the shared Sheez
  /// landing page must never render — the router sends the bare root to /login
  /// instead. Firebase preview channels (`*.web.app` / `*.firebaseapp.com`)
  /// count as first-party; always false on native (no document origin).
  static bool get isCustomHost {
    if (!kIsWeb) return false;
    final host = Uri.base.host.toLowerCase();
    if (host.isEmpty) return false;
    if (_firstPartyHosts.contains(host)) return false;
    if (host.endsWith('.web.app') || host.endsWith('.firebaseapp.com')) {
      return false;
    }
    return true;
  }

  /// Network timeout for API requests.
  static const Duration requestTimeout = Duration(seconds: 30);

  /// The running app version, baked in at build time. Drives the staged
  /// "Update now" prompt: the app reports this to `GET /api/app/update-status`,
  /// which compares it against the latest released version for the tenant.
  ///
  /// Set it from the build pipeline (keep it in sync with pubspec `version`):
  ///
  /// ```sh
  /// flutter build web --dart-define=APP_VERSION=1.2.0
  /// ```
  ///
  /// Compiled into `main.dart.js`, so it always equals the version of the code
  /// actually executing — unlike `version.json`, which the service worker now
  /// serves cache-first. Defaults to `0.0.0` (dev builds): the server treats
  /// that as "older than any real release", so a dev build never nags to update
  /// unless a release is explicitly published and the tenant is on the channel.
  static const String appVersion = String.fromEnvironment(
    'APP_VERSION',
    defaultValue: '0.0.0',
  );
}
