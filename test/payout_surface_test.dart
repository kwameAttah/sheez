import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/auth/application/auth_controller.dart';
import 'package:foodbase_mobile/src/features/payouts/data/payout_repository.dart';
import 'package:foodbase_mobile/src/features/payouts/presentation/payout_settings_page.dart';
import 'package:foodbase_mobile/src/models/enums.dart';
import 'package:foodbase_mobile/src/models/user.dart';

/// The payouts UI splits by SURFACE, not by role.
///
/// `/settings/payouts` is the SHOP's page — pending balance, payout account, payout
/// history — and it stays that way for everyone, including a SYSTEM_ADMIN. The
/// platform's levers (Paystack probe, enable switch, cadence, fee, minimum, Save)
/// live only on the System console tab.
///
/// This was reported twice: an admin opening the shop's own page got the full control
/// panel, because the old code keyed the split off `role == systemAdmin` alone.
class _StubAuth extends AuthController {
  _StubAuth(this._role);
  final UserRole _role;

  @override
  Future<AuthState> build() async => AuthState(
        user: User(
          id: 'u1',
          email: 'admin@smoovie.test',
          name: 'Smoovie Admin',
          role: _role,
          isActive: true,
        ),
      );
}

final _status = PayoutStatus.fromJson({
  'config': {
    'enabled': true,
    'schedule': {'cadence': 'EVERY_N_HOURS', 'everyHours': 6, 'hourOfDay': 0},
    'platformFeePercent': 3,
    'minPayoutCents': 1000,
    'momo': {
      'network': 'MTN',
      'phone': '0553617445',
      'accountName': 'Vanessa Ackom-Mensah',
      'recipientCode': 'RCP_x',
    },
  },
  'balance': {'pendingCents': 1470, 'lifetimePaidCents': 0},
  'collectsCentrally': true,
});

Widget _harness(Widget child, UserRole role) => ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(() => _StubAuth(role)),
        payoutStatusProvider.overrideWith((_) async => _status),
        payoutHistoryProvider.overrideWith((_) async => <PayoutEntry>[]),
      ],
      child: MaterialApp(home: child),
    );

/// Every control that must never appear on the shop's page.
const _platformOnly = [
  'Can this account pay out?',
  'Check transfers',
  'Retry payout now',
  'Enable automatic payouts',
  'How often to pay out',
  'Platform fee kept (%)',
  'Minimum payout (GH₵)',
  'Save changes',
  'Paid out (lifetime)',
];

void main() {
  group('/settings/payouts is the shop\'s page — for everyone', () {
    for (final role in [UserRole.systemAdmin, UserRole.owner, UserRole.admin]) {
      testWidgets('shows only balance, account and history for $role', (t) async {
        await t.pumpWidget(_harness(const PayoutSettingsPage(), role));
        await t.pumpAndSettle();

        // The three things the shop needs.
        expect(find.text('Pending balance'), findsOneWidget);
        expect(find.text('GH₵14.70'), findsOneWidget);
        expect(find.text('Payout account'), findsOneWidget);
        expect(find.text('Payout history'), findsOneWidget);

        // And nothing else. This is the assertion that was failing in production:
        // a SYSTEM_ADMIN saw the whole control panel here.
        for (final label in _platformOnly) {
          expect(
            find.text(label),
            findsNothing,
            reason: '"$label" is a platform control and must not render on '
                '/settings/payouts (role: $role)',
          );
        }
      });
    }
  });

  group('System console keeps the levers', () {
    testWidgets('a SYSTEM_ADMIN gets the platform controls there', (t) async {
      await t.pumpWidget(
        _harness(
          const Scaffold(body: PayoutSettingsView(showPlatformControls: true)),
          UserRole.systemAdmin,
        ),
      );
      await t.pumpAndSettle();

      expect(find.text('Can this account pay out?'), findsOneWidget);
      expect(find.text('Enable automatic payouts'), findsOneWidget);
      expect(find.text('Save changes'), findsOneWidget);
      expect(find.text('Paid out (lifetime)'), findsOneWidget);
    });

    // Belt and braces: the flag alone must not be enough. If a non-admin ever
    // reached that surface, the levers still must not render — the role check is
    // the second half of the AND.
    testWidgets('the flag alone does not expose levers to a non-admin', (t) async {
      await t.pumpWidget(
        _harness(
          const Scaffold(body: PayoutSettingsView(showPlatformControls: true)),
          UserRole.owner,
        ),
      );
      await t.pumpAndSettle();

      expect(find.text('Can this account pay out?'), findsNothing);
      expect(find.text('Save changes'), findsNothing);
    });
  });
}
