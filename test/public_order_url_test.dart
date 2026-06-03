// The QR code + shareable link both encode this URL, so it must match the
// web client's public ordering route exactly: {origin}/order/{slug}.

import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/config/app_config.dart';

void main() {
  test('publicOrderUrl builds the public storefront route from a slug', () {
    final url = AppConfig.publicOrderUrl('my-restaurant');
    expect(url, '${AppConfig.publicSiteBaseUrl}/order/my-restaurant');
    expect(url, endsWith('/order/my-restaurant'));
    expect(url, startsWith('https://'));
  });
}
