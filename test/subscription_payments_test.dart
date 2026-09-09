import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/widgets/status_chip.dart';
import 'package:foodbase_mobile/src/features/system/data/system_repository.dart';
import 'package:foodbase_mobile/src/features/system/presentation/subscription_payments_view.dart';

/// Console → Subscription → Payments. Two things this pins:
///  - the wire shape: a payment row carries the store, the method, the proof
///    and the subscription it extended, and survives the fields an old
///    (pre-channel, pre-evidence) row does not have;
///  - the one warning the ledger exists to surface: an OFFLINE payment with no
///    proof attached is flagged, a Paystack one never is.

Map<String, dynamic> _row({
  String id = 'p1',
  String provider = 'PAYSTACK',
  String status = 'SUCCESS',
  String? channel,
  List<Map<String, dynamic>> evidence = const [],
  bool isTest = false,
}) =>
    {
      'id': id,
      'tenantId': 't1',
      'tenantName': 'Paylog Test Store',
      'tenantSlug': 'paylog-test',
      'billingMode': 'CENTRAL',
      'branchId': 'main',
      'provider': provider,
      'channel': channel,
      'reference': 'sub-renew-1',
      'amount': 450,
      'currency': 'GHS',
      'status': status,
      'termMonths': 3,
      'description': 'Subscription renewal — 3 months',
      'isTest': isTest,
      'payerEmail': 'ama@paylog.test',
      'createdAt': '2026-09-01T10:00:00.000Z',
      'paidAt': '2026-09-01T10:05:00.000Z',
      'periodStart': '2026-09-20T00:00:00.000Z',
      'periodEnd': '2026-12-20T23:59:59.000Z',
      'evidence': evidence,
      'subscription': {
        'id': 's1',
        'found': true,
        'status': 'ACTIVE',
        'planName': 'Standard',
        'currentPeriodEnd': '2026-12-20T23:59:59.000Z',
        'mode': 'SUBSCRIPTION',
        'expiresAt': '2026-12-20T23:59:59.000Z',
        'configured': true,
        'daysLeft': 102,
        'warningActive': false,
        'inGrace': false,
        'blocked': false,
        'monthlyPrice': 150,
        'minMonths': 1,
      },
    };

SubscriptionPaymentsPage _page(List<Map<String, dynamic>> rows) =>
    SubscriptionPaymentsPage.fromJson({
      'rows': rows,
      'truncated': false,
      'totals': {
        'count': rows.length,
        'successCount': rows.length,
        'pendingCount': 0,
        'failedCount': 0,
        'manualCount': rows.where((r) => r['provider'] == 'MANUAL').length,
        'withEvidence':
            rows.where((r) => (r['evidence'] as List).isNotEmpty).length,
        'amountCollected': 450.0 * rows.length,
        'amountThisMonth': 450.0,
      },
      'stores': [
        {'id': 't1', 'name': 'Paylog Test Store'},
      ],
    });

Widget _harness(SubscriptionPaymentsPage page) => ProviderScope(
      overrides: [
        subscriptionPaymentsProvider.overrideWith((ref, f) async => page),
      ],
      child: const MaterialApp(
        home: Scaffold(body: SubscriptionPaymentsView()),
      ),
    );

void main() {
  group('SubscriptionPaymentRecord', () {
    test('parses a full row, evidence and the subscription link', () {
      final r = SubscriptionPaymentRecord.fromJson(_row(
        provider: 'MANUAL',
        channel: 'MOBILE_MONEY',
        evidence: [
          {
            'id': 'e1',
            'url': 'https://storage.example/proof.jpg',
            'name': 'proof.jpg',
            'mimeType': 'image/jpeg',
            'sizeBytes': 12345,
            'uploadedAt': '2026-09-01T10:10:00.000Z',
            'uploadedBy': 'staff@gofoodbase.com',
          },
          {
            'id': 'e2',
            'url': 'https://storage.example/slip.pdf',
            'name': 'slip.pdf',
            'mimeType': 'application/pdf',
            'sizeBytes': 99,
          },
        ],
      ));
      expect(r.tenantName, 'Paylog Test Store');
      expect(r.amount, 450);
      expect(r.isManual, isTrue);
      expect(r.channelLabel, 'Mobile money');
      expect(r.termMonths, 3);
      expect(r.evidence.length, 2);
      expect(r.evidence.first.isImage, isTrue);
      expect(r.evidence.last.isPdf, isTrue);
      expect(r.subscription.found, isTrue);
      expect(r.subscription.planName, 'Standard');
      expect(r.subscription.stateLabel, 'Active');
      expect(r.subscription.daysLeft, 102);
      expect(r.periodEnd, isNotNull);
    });

    // A row written before channel/evidence/subscription joins existed must
    // still render — Firestore's old docs carry none of those fields.
    test('tolerates a legacy row with none of the new fields', () {
      final r = SubscriptionPaymentRecord.fromJson({
        'id': 'old',
        'tenantId': 't1',
        'reference': 'sub-renew-old',
        'amount': 300,
        'status': 'SUCCESS',
      });
      expect(r.provider, 'PAYSTACK');
      expect(r.channel, isNull);
      expect(r.channelLabel, 'Not recorded');
      expect(r.evidence, isEmpty);
      expect(r.subscription.found, isFalse);
      expect(r.subscription.stateLabel, 'Unconfigured');
      expect(r.tenantName, 't1');
    });

    test('the subscription state label follows enforcement order', () {
      PaymentSubscriptionLink link({
        bool configured = true,
        bool blocked = false,
        bool inGrace = false,
        bool warning = false,
      }) =>
          PaymentSubscriptionLink(
            found: true,
            configured: configured,
            blocked: blocked,
            inGrace: inGrace,
            warningActive: warning,
          );
      expect(link(configured: false, blocked: true).stateLabel, 'Unconfigured');
      expect(link(blocked: true, inGrace: true).stateLabel, 'Blocked');
      expect(link(inGrace: true, warning: true).stateLabel, 'In grace');
      expect(link(warning: true).stateLabel, 'Renewal due');
      expect(link().stateLabel, 'Active');
    });
  });

  group('paymentChannelLabel', () {
    test('names both Paystack channels and offline methods', () {
      expect(paymentChannelLabel('mobile_money'), 'Mobile money');
      expect(paymentChannelLabel('card'), 'Card');
      expect(paymentChannelLabel('BANK_TRANSFER'), 'Bank transfer');
      expect(paymentChannelLabel('CASH'), 'Cash');
      expect(paymentChannelLabel(null), 'Not recorded');
      expect(paymentChannelLabel(null, provider: 'MANUAL'), 'Offline');
      // An unknown code still reads as words, never as a raw enum.
      expect(paymentChannelLabel('apple_pay'), 'Apple pay');
    });
  });

  group('the ledger view', () {
    testWidgets('lists every payment with its store, method and amount',
        (tester) async {
      await tester.pumpWidget(_harness(_page([
        _row(id: 'a', channel: 'card'),
        _row(id: 'b', provider: 'MANUAL', channel: 'CASH'),
      ])));
      await tester.pumpAndSettle();

      expect(find.text('Paylog Test Store'), findsNWidgets(2));
      expect(find.textContaining('Card'), findsOneWidget);
      expect(find.textContaining('Cash'), findsOneWidget);
      expect(find.textContaining('₵450.00'), findsWidgets);
      // Two status chips read "Paid" (the filter bar's "Paid" segment is not one).
      expect(find.widgetWithText(StatusChip, 'Paid'), findsNWidgets(2));
    });

    // The whole reason the ledger exists: an offline payment with nothing
    // behind it must be visible as such. A Paystack payment needs no proof —
    // the gateway IS the record — so it is never flagged.
    testWidgets('flags an offline payment with no proof, never a Paystack one',
        (tester) async {
      await tester.pumpWidget(_harness(_page([
        _row(id: 'paystack', channel: 'card'),
        _row(id: 'manual-bare', provider: 'MANUAL', channel: 'CASH'),
        _row(id: 'manual-proved', provider: 'MANUAL', channel: 'CASH', evidence: [
          {
            'id': 'e1',
            'url': 'https://storage.example/proof.jpg',
            'name': 'proof.jpg',
            'mimeType': 'image/jpeg',
            'sizeBytes': 1,
          },
        ]),
      ])));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
      expect(find.byIcon(Icons.attach_file_rounded), findsOneWidget);
    });

    testWidgets('says so when nothing has been paid yet', (tester) async {
      await tester.pumpWidget(_harness(_page(const [])));
      await tester.pumpAndSettle();
      expect(find.textContaining('No subscription payments yet'), findsOneWidget);
    });
  });
}
