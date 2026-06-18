import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:web/web.dart' as web;

import '../data/storefront_models.dart';

/// Remembers the customer's last-used order type — a non-PII preference, so it
/// is safe to persist even though contact details are never stored. First-time
/// visitors fall through to Pickup (no address needed); returning visitors keep
/// whatever they chose last time.
///
/// Web-first: uses the browser's `localStorage` (the storefront is reached on
/// the web). On other platforms it keeps an in-memory value for the session.
class OrderTypePref {
  const OrderTypePref._();

  static const _key = 'fb_store_order_type';
  static String? _memory;

  static StoreOrderType load() {
    var raw = _memory;
    if (kIsWeb) {
      try {
        raw = web.window.localStorage.getItem(_key) ?? raw;
      } catch (_) {
        // Storage blocked (private mode etc.) — fall back to memory/default.
      }
    }
    return StoreOrderType.fromWire(raw); // null/unknown -> pickup
  }

  static void save(StoreOrderType type) {
    _memory = type.wire;
    if (kIsWeb) {
      try {
        web.window.localStorage.setItem(_key, type.wire);
      } catch (_) {
        // Ignore; the in-memory value still applies for this session.
      }
    }
  }
}
