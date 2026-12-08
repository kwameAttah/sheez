import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/branches/data/branches_repository.dart';
import 'package:foodbase_mobile/src/features/system/data/system_repository.dart';
import 'package:foodbase_mobile/src/features/system/presentation/subscription_admin_view.dart';
import 'package:foodbase_mobile/src/models/branch.dart';
import 'package:foodbase_mobile/src/models/subscription.dart';

/// An extension ON CREDIT: staff gave a store more time to pay. It keeps
/// working, but it has not paid — so the banner must keep saying so, the pay
/// button must charge what clears the debt, and the console must show what is
/// owed. Pinned here:
///  - the banner names the outstanding payment (and beats an old custom warn
///    message), but only while the extension is actually running;
///  - an older server (no renewMonths / prices.renew) still prices correctly;
///  - the Stores list labels the line "On extension", and Blocked still wins;
///  - the console card shows what is owed, and the dialog cannot save without
///    a date.

Map<String, dynamic> _summary({
  bool warningActive = true,
  bool inGrace = true,
  bool blocked = false,
  String? warnMessage,
  Map<String, dynamic>? extension,
  Map<String, dynamic>? owing,
  int? renewMonths,
  double? renew,
}) =>
    {
      'status': 'ACTIVE',
      'mode': 'SUBSCRIPTION',
      'configured': true,
      'billingCycle': 'MONTHLY',
      'expiresAt': '2026-11-01T23:59:59.999Z',
      'graceEndsAt': '2026-12-15T23:59:59.999Z',
      'daysLeft': -13,
      'warnDays': 7,
      'graceDays': 7,
      'warnMessage': warnMessage,
      'warningActive': warningActive,
      'inGrace': inGrace,
      'blocked': blocked,
      'minMonths': 1,
      if (renewMonths != null) 'renewMonths': renewMonths,
      'prices': {
        'monthly': 250,
        'minTerm': 250,
        if (renew != null) 'renew': renew,
      },
      'extension': extension,
      'owing': owing,
      'canPay': true,
      'testMode': false,
      'payments': const [],
    };

const _runningExt = {
  'until': '2026-12-15T23:59:59.999Z',
  'owedFrom': '2026-11-01T23:59:59.999Z',
  'active': true,
  'note': 'Promised momo on the 15th',
  'grantedAt': '2026-11-14T09:00:00.000Z',
  'grantedBy': 'ama@sheez-app.web.app',
};

void main() {
  group('SubscriptionSummary with an extension', () {
    test('the banner says the payment is outstanding, with the date', () {
      final s = SubscriptionSummary.fromJson(_summary(
        extension: _runningExt,
        owing: {'since': '2026-11-01T23:59:59.999Z', 'months': 1, 'amount': 250},
        renewMonths: 1,
        renew: 250,
      ));
      expect(s.onExtension, isTrue);
      expect(s.needsAttention, isTrue);
      expect(s.bannerMessage,
          'Payment outstanding — your access has been extended to 15 Dec. '
          'Pay now to keep it.');
      expect(s.owing!.months, 1);
      expect(s.owing!.amount, 250);
      expect(s.extension!.note, 'Promised momo on the 15th');
    });

    test('an old custom warn message cannot hide "you have not paid"', () {
      final s = SubscriptionSummary.fromJson(_summary(
        warnMessage: 'Renew soon to keep selling!',
        extension: _runningExt,
      ));
      expect(s.bannerMessage, startsWith('Payment outstanding'));
    });

    test('an extension that has run out reads as paused, not extended', () {
      final s = SubscriptionSummary.fromJson(_summary(
        inGrace: false,
        warningActive: false,
        blocked: true,
        extension: {..._runningExt, 'active': false},
      ));
      expect(s.onExtension, isFalse);
      expect(s.bannerMessage,
          'Access is paused — renew your subscription to continue.');
    });

    test('granted before expiry: the ordinary "ends soon" warning, nothing owed', () {
      final s = SubscriptionSummary.fromJson(_summary(
        inGrace: false,
        extension: _runningExt,
      ));
      expect(s.onExtension, isTrue);
      expect(s.owing, isNull);
      expect(s.bannerMessage, startsWith('Your subscription ends soon'));
    });

    test('the pay button charges what clears the debt', () {
      final s = SubscriptionSummary.fromJson(_summary(
        extension: _runningExt,
        owing: {'since': '2026-10-01T23:59:59.999Z', 'months': 2, 'amount': 500},
        renewMonths: 2,
        renew: 500,
      ));
      expect(s.renewMonths, 2);
      expect(s.renewPrice, 500);
    });

    test('an older server (no renewMonths/renew) falls back to the minimum term', () {
      final s = SubscriptionSummary.fromJson(_summary(inGrace: false));
      expect(s.renewMonths, 1);
      expect(s.renewPrice, 250);
      expect(s.extension, isNull);
      expect(s.onExtension, isFalse);
    });

    test("the store's own payload (no note) still parses", () {
      final s = SubscriptionSummary.fromJson(_summary(extension: {
        'until': '2026-12-15T23:59:59.999Z',
        'owedFrom': '2026-11-01T23:59:59.999Z',
        'active': true,
      }));
      expect(s.extension!.note, isNull);
      expect(s.extension!.grantedBy, isNull);
      expect(s.onExtension, isTrue);
    });
  });

  group('Stores list', () {
    Map<String, dynamic> tenant(Map<String, dynamic> billing) => {
          'id': 't1',
          'slug': 'crispy',
          'name': 'Crispy crust',
          'status': 'ACTIVE',
          'ownerEmail': 'o@x.test',
          'billing': {'configured': true, ...billing},
        };

    test('a line on extension reads "On extension", with what it owes', () {
      final t = SystemTenant.fromJson(tenant({
        'inGrace': true,
        'warningActive': true,
        'onExtension': true,
        'extensionUntil': '2026-12-15T23:59:59.999Z',
        'owedFrom': '2026-11-01T23:59:59.999Z',
        'owedCents': 25000,
      }));
      expect(t.billingStateLabel, 'On extension');
      expect(t.billingOwed, 250);
      expect(t.billingExtensionUntil, isNotNull);
    });

    test('Blocked still wins over a stale extension flag', () {
      final t = SystemTenant.fromJson(
          tenant({'blocked': true, 'onExtension': true}));
      expect(t.billingStateLabel, 'Blocked');
    });

    test('record-payment form defaults to the months that clear the debt', () {
      final withDebt = PaymentBillingTargets.fromJson({
        'tenantId': 't1',
        'tenantName': 'Crispy crust',
        'perBranch': false,
        'monthlyPrice': 250,
        'minMonths': 1,
        'suggestedMonths': 2,
      });
      expect(withDebt.suggestedMonths, 2);
      final oldServer = PaymentBillingTargets.fromJson({
        'tenantId': 't1',
        'tenantName': 'Crispy crust',
        'perBranch': false,
        'minMonths': 3,
      });
      expect(oldServer.suggestedMonths, 3);
    });
  });

  group('Console editor', () {
    Future<void> pumpEditor(WidgetTester tester, Map<String, dynamic> json) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          branchingConfigProvider.overrideWith(
              (ref) async => BranchingConfig.fromJson(const {})),
          systemSubscriptionProvider.overrideWith(
              (ref, branchId) async => SubscriptionSummary.fromJson(json)),
        ],
        child: const MaterialApp(home: Scaffold(body: SubscriptionAdminView())),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('no extension: explains it and offers "Give extension"',
        (tester) async {
      await pumpEditor(tester, _summary());
      expect(find.text('More time to pay'), findsOneWidget);
      expect(find.text('Give extension'), findsOneWidget);
      expect(find.text('End extension'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('running extension: what is owed, the note, and the controls',
        (tester) async {
      await pumpEditor(
        tester,
        _summary(
          extension: _runningExt,
          owing: {'since': '2026-11-01T23:59:59.999Z', 'months': 1, 'amount': 250},
        ),
      );
      expect(find.text('On extension'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);
      expect(find.text('15 Dec 2026'), findsOneWidget); // keeps working until
      expect(find.text('1 Nov 2026'), findsWidgets); // paid up to / unpaid since
      expect(find.textContaining('250.00 · 1 month'), findsOneWidget);
      expect(find.text('Promised momo on the 15th'), findsOneWidget);
      expect(find.textContaining('ama@sheez-app.web.app'), findsOneWidget);
      expect(find.text('Change date'), findsOneWidget);
      expect(find.text('End extension'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('narrow screen: the card lays out without overflow',
        (tester) async {
      tester.view.physicalSize = const Size(360, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          branchingConfigProvider.overrideWith(
              (ref) async => BranchingConfig.fromJson(const {})),
          systemSubscriptionProvider.overrideWith((ref, branchId) async =>
              SubscriptionSummary.fromJson(_summary(
                extension: _runningExt,
                owing: {
                  'since': '2026-11-01T23:59:59.999Z',
                  'months': 1,
                  'amount': 250
                },
              ))),
        ],
        child: const MaterialApp(home: Scaffold(body: SubscriptionAdminView())),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('End extension'), findsOneWidget);
    });
  });

  group('ExtensionDialog', () {
    Future<({DateTime until, String? note})?> open(
      WidgetTester tester, {
      DateTime? initialUntil,
    }) async {
      ({DateTime until, String? note})? result;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showDialog<({DateTime until, String? note})>(
                context: context,
                builder: (_) => ExtensionDialog(
                  paidUpTo: DateTime.utc(2020, 1, 1),
                  initialUntil: initialUntil,
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('cannot save without a date', (tester) async {
      await open(tester);
      final save = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Save extension'));
      expect(save.onPressed, isNull);
    });

    testWidgets('returns the date and the note', (tester) async {
      final future = DateTime.now().add(const Duration(days: 20));
      ({DateTime until, String? note})? got;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              got = await showDialog<({DateTime until, String? note})>(
                context: context,
                builder: (_) => ExtensionDialog(
                  paidUpTo: DateTime.utc(2020, 1, 1),
                  initialUntil: DateTime.utc(future.year, future.month, future.day),
                  changing: true,
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Change the extension'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '  Pays Friday  ');
      await tester.tap(find.text('Save extension'));
      await tester.pumpAndSettle();
      expect(got, isNotNull);
      expect(got!.note, 'Pays Friday');
      expect(
          [got!.until.year, got!.until.month, got!.until.day],
          [future.year, future.month, future.day]);
    });
  });
}
