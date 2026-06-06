import 'package:flutter_web_plugins/url_strategy.dart';

/// Use clean path-based URLs (`/`, `/login`, `/dashboard`) instead of the
/// default hash URLs (`/#/login`). Must be called before `runApp`.
void configureUrlStrategy() => usePathUrlStrategy();
