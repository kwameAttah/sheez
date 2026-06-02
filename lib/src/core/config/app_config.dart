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

  /// Network timeout for API requests.
  static const Duration requestTimeout = Duration(seconds: 30);
}
