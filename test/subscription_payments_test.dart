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
///    proof attached is flagged, a Paystack one never is;
///  - the hirobase-branded PDF receipt: offered for a PAID row only, named by
///    the receipt number the server derived, and honest about whether the
///    customer was ever emailed one (downloading a copy is not sending one).

Map<String, dynamic> _row({
  String id = 'p1',
  String provider = 'PAYSTACK',
  String status = 'SUCCESS',
  String? channel,
  List<Map<String, dynamic>> evidence = const [],
  bool isTest = false,
  String receiptNumber = 'RCPT-1',
  String? receiptSentAt,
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
      'receiptNumber': receiptNumber,
      'receiptSentAt': receiptSentAt,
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

Widget _detailHarness(Map<String, dynamic> row) => ProviderScope(
      overrides: [
        subscriptionPaymentProvider.overrideWith(
            (ref, id) async => SubscriptionPaymentRecord.fromJson(row)),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: PaymentDetailSheet(paymentId: (row['id'] ?? 'p1').toString()),
        ),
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
            'uploadedBy': 'staff@sheez-app.web.app',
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

  group('SubscriptionReport', () {
    test('parses the contracted, realized, monthly and store blocks', () {
      final r = SubscriptionReport.fromJson({
        'generatedAt': '2026-09-15T12:00:00.000Z',
        'months': 12,
        'contracted': {
          'mrr': 520,
          'arr': 6240,
          'mrrAtRisk': 200,
          'lostMrr': 100,
          'trialPipeline': 120,
          'dueIn30Days': 920,
          'dueIn30DaysStores': 3,
          'payingStores': 3,
          'arpa': 173.33,
          'storeCount': 6,
          'lineCount': 7,
          'counts': {'subscribed': 5, 'trial': 1, 'inGrace': 1, 'blocked': 1, 'unconfigured': 1, 'unpriced': 0},
        },
        'realized': {
          'lifetime': 1200,
          'inWindow': 1100,
          'ytd': 1100,
          'thisMonth': 200,
          'last30Days': 200,
          'paymentCount': 3,
          'averagePayment': 400,
          'averageTermMonths': 2.7,
          'bySource': {
            'paystack': {'amount': 1000, 'payments': 2},
            'manual': {'amount': 200, 'payments': 1},
          },
          'byMethod': [
            {'method': 'mobile_money', 'amount': 900, 'payments': 1},
            {'method': 'cash', 'amount': 200, 'payments': 1},
          ],
        },
        'streams': {
          'subscriptions': {'lifetime': 1200, 'inWindow': 1100, 'ytd': 1100, 'thisMonth': 200, 'last30Days': 200, 'count': 3},
          'orderFees': {
            'platformFee': {'lifetime': 40, 'inWindow': 40, 'ytd': 40, 'thisMonth': 10, 'last30Days': 10, 'count': 4},
            'processingFee': {'lifetime': 6, 'inWindow': 6, 'ytd': 6, 'thisMonth': 2, 'last30Days': 2, 'count': 3},
            'total': {'lifetime': 46, 'inWindow': 46, 'ytd': 46, 'thisMonth': 12, 'last30Days': 12},
            'orderGross': {'lifetime': 2000, 'inWindow': 2000, 'ytd': 2000, 'thisMonth': 500, 'last30Days': 500, 'count': 4},
            'storesWithFees': 1,
          },
          'wallets': {
            'topUps': {'lifetime': 300, 'inWindow': 300, 'ytd': 300, 'thisMonth': 100, 'last30Days': 100, 'count': 2},
            'usage': {'lifetime': 120, 'inWindow': 120, 'ytd': 120, 'thisMonth': 30, 'last30Days': 30, 'count': 6},
            'balance': 180,
            'storesWithTopUps': 2,
          },
          'total': {'lifetime': 1546, 'inWindow': 1446, 'ytd': 1446, 'thisMonth': 312, 'last30Days': 312, 'count': 9},
        },
        'monthly': [
          {'month': '2026-08', 'collected': 0, 'recognized': 150, 'payments': 0, 'paystack': 0, 'manual': 0,
            'orderFees': 34, 'orderPlatformFee': 30, 'orderProcessingFee': 4, 'walletTopUps': 200, 'walletUsage': 90, 'total': 234},
          {'month': '2026-09', 'collected': 200, 'recognized': 350, 'payments': 1, 'paystack': 0, 'manual': 200,
            'orderFees': 12, 'orderPlatformFee': 10, 'orderProcessingFee': 2, 'walletTopUps': 100, 'walletUsage': 30, 'total': 312},
        ],
        'stores': [
          {
            'tenantId': 't1',
            'name': 'Grace Store',
            'state': 'In grace',
            'mode': 'SUBSCRIPTION',
            'lines': 1,
            'mrr': 200,
            'monthlyPrice': 200,
            'lifetimePaid': 200,
            'paidInWindow': 200,
            'payments': 1,
            'daysLeft': -3,
            'expiresAt': '2026-09-12T00:00:00.000Z',
            'lastPaidAt': '2026-09-03T09:00:00.000Z',
            'orderFeesInWindow': 46,
            'walletTopUpsInWindow': 300,
            'walletBalance': 180,
            'revenueInWindow': 546,
            'revenueLifetime': 546,
          },
        ],
      });
      // Every stream, summed, is the platform's revenue.
      expect(r.streams.total.thisMonth, 312);
      expect(r.streams.orderFees.inWindow, 46);
      expect(r.streams.orderPlatformFee.lifetime, 40);
      expect(r.streams.walletTopUps.count, 2);
      expect(r.streams.walletBalance, 180);
      expect(r.monthly.first.total, 234);
      expect(r.monthly.first.walletTopUps, 200);
      expect(r.stores.single.revenueInWindow, 546);
      expect(r.stores.single.orderFeesInWindow, 46);
      expect(r.contracted.mrr, 520);
      expect(r.contracted.arr, 6240);
      expect(r.contracted.mrrAtRisk, 200);
      expect(r.contracted.inGrace, 1);
      expect(r.realized.paystackPayments, 2);
      expect(r.realized.byMethod.first.method, 'mobile_money');
      expect(r.monthly.length, 2);
      // A month with no cash still recognizes its share of an earlier term.
      expect(r.monthly.first.collected, 0);
      expect(r.monthly.first.recognized, 150);
      expect(r.monthly.first.label, 'Aug 2026');
      expect(r.stores.single.state, 'In grace');
      expect(r.stores.single.daysLeft, -3);
    });

    test('an empty report parses to zeros, not a crash', () {
      final r = SubscriptionReport.fromJson(const {});
      expect(r.contracted.mrr, 0);
      expect(r.realized.lifetime, 0);
      expect(r.streams.total.lifetime, 0);
      expect(r.monthly, isEmpty);
      expect(r.stores, isEmpty);
    });

    // A server that predates the streams (or a month row without `total`)
    // still adds up: the month total falls back to the streams it does carry.
    test('a month without a server total derives one from its streams', () {
      final m = RevenueMonth.fromJson({
        'month': '2026-09',
        'collected': 200,
        'recognized': 200,
        'payments': 1,
        'paystack': 200,
        'manual': 0,
        'orderFees': 12,
        'walletTopUps': 100,
      });
      expect(m.total, 312);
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

  group('the receipt download', () {
    testWidgets('a paid payment offers the PDF, by its receipt number',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester
          .pumpWidget(_detailHarness(_row(receiptNumber: 'RCPT-ABC123')));
      await tester.pumpAndSettle();

      expect(find.text('Receipt'), findsOneWidget);
      expect(find.text('RCPT-ABC123'), findsOneWidget);
      expect(
          find.widgetWithText(OutlinedButton, 'Download PDF'), findsOneWidget);
    });

    // A receipt is proof that money arrived. An unpaid row gets no control at
    // all, rather than one that refuses once pressed.
    testWidgets('an unpaid payment offers nothing to download', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(_detailHarness(_row(status: 'PENDING')));
      await tester.pumpAndSettle();

      expect(find.text('Receipt'), findsNothing);
      expect(find.widgetWithText(OutlinedButton, 'Download PDF'), findsNothing);
    });

    // Downloading a copy is not sending one, so the card must never imply the
    // customer got an email they did not get.
    testWidgets('an un-emailed receipt says so, rather than staying silent',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(_detailHarness(_row()));
      await tester.pumpAndSettle();

      expect(find.textContaining('No receipt has been emailed'), findsOneWidget);
      // …and the download is still offered: that copy is the whole point when
      // the platform email sender is unconfigured.
      expect(
          find.widgetWithText(OutlinedButton, 'Download PDF'), findsOneWidget);
    });

    testWidgets('an emailed receipt names the address and the date',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(_detailHarness(
          _row(receiptSentAt: '2026-09-02T08:00:00.000Z')));
      await tester.pumpAndSettle();

      expect(find.textContaining('Emailed to ama@paylog.test'), findsOneWidget);
      expect(find.textContaining('No receipt has been emailed'), findsNothing);
    });
  });
}
