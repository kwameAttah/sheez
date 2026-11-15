// Full-screen ("immersive") screens: the POS and Chat open with the side menu
// hidden; the slim strip's menu button brings it back for that screen only.
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/shell/presentation/app_shell.dart';

void main() {
  group('which screens are full-screen', () {
    test('POS and Chat are; everything else is not', () {
      expect(immersiveRouteFor('/pos'), '/pos');
      expect(immersiveRouteFor('/whatsapp'), '/whatsapp');
      expect(immersiveRouteFor('/whatsapp/abc123'), '/whatsapp');
      expect(immersiveRouteFor('/whatsapp?chat=x'), '/whatsapp');
      expect(immersiveRouteFor('/dashboard'), isNull);
      expect(immersiveRouteFor('/meal-payments'), isNull);
      expect(immersiveRouteFor('/settings/pos'), isNull);
    });

    test('the POS keeps its old prefix match', () {
      expect(immersiveRouteFor('/pos/orders'), '/pos');
    });
  });

  group('tablet and desktop (a side menu exists)', () {
    test('Chat opens with the side menu hidden', () {
      expect(isImmersive('/whatsapp', null, phone: false), isTrue);
    });

    test('revealing the menu on Chat shows it on Chat', () {
      expect(isImmersive('/whatsapp', '/whatsapp', phone: false), isFalse);
    });

    test('a menu revealed on the POS does not carry over to Chat', () {
      expect(isImmersive('/whatsapp', '/pos', phone: false), isTrue);
    });

    test('the POS is unchanged: hidden by default, shown once revealed', () {
      expect(isImmersive('/pos', null, phone: false), isTrue);
      expect(isImmersive('/pos', '/pos', phone: false), isFalse);
    });

    test('ordinary pages always show the menu', () {
      expect(isImmersive('/dashboard', null, phone: false), isFalse);
    });
  });

  group('phone (no side menu)', () {
    test('Chat keeps the normal phone layout', () {
      expect(isImmersive('/whatsapp', null, phone: true), isFalse);
    });

    test('the POS is still full-screen on a phone', () {
      expect(isImmersive('/pos', null, phone: true), isTrue);
    });
  });
}
