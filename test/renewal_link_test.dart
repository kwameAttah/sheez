import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/config/app_config.dart';
import 'package:foodbase_mobile/src/features/renew/data/renew_repository.dart';
import 'package:foodbase_mobile/src/features/renew/presentation/renew_page.dart';

/// The public renewal page (`/renew/:token`) is where the grace-period SMS
/// lands, and it is the only screen between a lapsed shop and a payment. The
/// person reading it is a shop owner on a phone who has just been told their
/// till is about to stop working — so what it SAYS is the feature.
///
/// Three situations need three different sentences, and collapsing them into
/// one generic "renew now" would throw away the only information that makes it
/// urgent. Plus the two cases where there must be no Pay button at all.
class _StubRepo implements RenewRepository {
  _StubRepo(this._status);
  final RenewStatus _status;

  @override
  Future<RenewStatus> status(String token) async => _status;

  @override
  Future<RenewInit> checkout(String token, {String? email}) async =>
      const RenewInit(
          authorizationUrl: 'https://checkout.paystack.com/x',
          reference: 'sub-renew-1',
          testMode: false);

  @override
  Future<RenewStatus> verify(String token, String reference) async => _status;
}

RenewStatus _status({
  required String mode,
  required bool inGrace,
  required bool blocked,
  required bool current,
  int? amountCents = 15000,
  DateTime? graceEndsAt,
  DateTime? expiresAt,
}) =>
    RenewStatus(
      storeName: 'Smoovie Bar & Grill',
      mode: mode,
      currency: 'GHS',
      amountCents: amountCents,
      termMonths: 1,
      expiresAt: expiresAt ?? DateTime.now().subtract(const Duration(days: 1)),
      graceEndsAt: graceEndsAt,
      daysLeft: -1,
      inGrace: inGrace,
      blocked: blocked,
      current: current,
      ownerEmail: 'owner@smoovie.test',
    );

Widget _harness(RenewStatus s) => ProviderScope(
      overrides: [
        renewRepositoryProvider.overrideWithValue(_StubRepo(s)),
      ],
      child: const MaterialApp(home: RenewPage(token: 'abcdefghijkl')),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a store in grace is told when access stops, and can pay',
      (t) async {
    await t.pumpWidget(_harness(_status(
      mode: 'TRIAL',
      inGrace: true,
      blocked: false,
      current: false,
      graceEndsAt: DateTime.now().add(const Duration(days: 9)),
    )));
    await t.pumpAndSettle();

    expect(find.text('Smoovie Bar & Grill'), findsOneWidget);
    // "trial", not "subscription" — a shop that never paid is not being told
    // its subscription lapsed.
    expect(find.textContaining('trial has ended'), findsOneWidget);
    // The date access stops is the whole point of the message.
    expect(find.textContaining('Access will be paused'), findsOneWidget);
    // The amount is on the button, so the owner knows the cost before tapping.
    expect(find.textContaining('Pay '), findsOneWidget);
    expect(find.textContaining('150'), findsWidgets);
  });

  testWidgets('the last day of grace reads as today, not as a date', (t) async {
    await t.pumpWidget(_harness(_status(
      mode: 'SUBSCRIPTION',
      inGrace: true,
      blocked: false,
      current: false,
      graceEndsAt: DateTime.now().add(const Duration(hours: 3)),
    )));
    await t.pumpAndSettle();
    expect(find.textContaining('paused today'), findsOneWidget);
    expect(find.textContaining('subscription has ended'), findsOneWidget);
  });

  testWidgets('a blocked store is told access is ALREADY paused', (t) async {
    await t.pumpWidget(_harness(_status(
      mode: 'TRIAL',
      inGrace: false,
      blocked: true,
      current: false,
    )));
    await t.pumpAndSettle();
    // Not "renew to keep access" — they have already lost it, and saying
    // otherwise is a lie the owner can check against their own till.
    expect(find.text('Access is paused'), findsOneWidget);
    expect(find.textContaining('comes straight back on'), findsOneWidget);
    expect(find.textContaining('Pay '), findsOneWidget);
  });

  testWidgets('a paid-up store gets no payment button at all', (t) async {
    await t.pumpWidget(_harness(_status(
      mode: 'SUBSCRIPTION',
      inGrace: false,
      blocked: false,
      current: true,
      expiresAt: DateTime.now().add(const Duration(days: 30)),
    )));
    await t.pumpAndSettle();

    // This is what the payer sees on the way back from Paystack, so it has to
    // be unambiguous — and must not invite a second payment.
    expect(find.text("You're all set"), findsOneWidget);
    expect(find.textContaining('Pay '), findsNothing);
    expect(find.text('Open goFoodBase'), findsOneWidget);
  });

  testWidgets('a store with no renewal price cannot open a dead checkout',
      (t) async {
    await t.pumpWidget(_harness(_status(
      mode: 'TRIAL',
      inGrace: true,
      blocked: false,
      current: false,
      amountCents: null,
      graceEndsAt: DateTime.now().add(const Duration(days: 5)),
    )));
    await t.pumpAndSettle();

    // The server would refuse the checkout with "no renewal price configured".
    // Showing a Pay button that 400s is worse than saying so.
    expect(find.textContaining('Pay '), findsNothing);
    expect(find.textContaining('confirm your renewal price'), findsOneWidget);
  });

  test('the renewal link always uses the platform host, never a custom domain',
      () {
    // A goFoodBase bill is not the tenant's storefront: branding it with the
    // shop's own domain would make our invoice look like their page — and the
    // bare gofoodbase.web.app is the retired shell with no /api rewrite.
    expect(AppConfig.renewUrl('abcdefghijkl'),
        'https://gofoodbasev2.web.app/renew/abcdefghijkl');
  });
}
