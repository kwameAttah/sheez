/// Runtime configuration.
///
/// Unlike the web client (which uses a relative `/api` base because it is served
/// from the same origin as the API), a native app needs an absolute origin.
/// Override at build/run time:
///
/// ```sh
/// flutter run --dart-define=API_BASE_URL=https://your-domain/api
/// ```
class AppConfig {
  const AppConfig._();

  /// Base URL for the Express REST API. Must include the `/api` suffix.
  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'https://gofoodbase.web.app/api',
  );

  /// Origin of the public web storefront (the site that serves `/order/:slug`,
  /// which customers reach by scanning a store's QR code). This is the same
  /// origin that hosts this app (`gofoodbasev2.web.app`); the storefront is
  /// co-hosted under the `/order` subpath. Override when the public site lives
  /// on a different origin (e.g. a custom domain):
  ///
  /// ```sh
  /// flutter run --dart-define=PUBLIC_SITE_BASE_URL=https://your-domain
  /// ```
  static const String publicSiteBaseUrl = String.fromEnvironment(
    'PUBLIC_SITE_BASE_URL',
    defaultValue: 'https://gofoodbasev2.web.app',
  );

  /// The public ordering URL a customer lands on after scanning [slug]'s QR.
  static String publicOrderUrl(String slug) => '$publicSiteBaseUrl/order/$slug';

  /// Network timeout for API requests.
  static const Duration requestTimeout = Duration(seconds: 30);
}
