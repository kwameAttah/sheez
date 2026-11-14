import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/network/api_exception.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_payments.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/presentation/meal_payments_page.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/shell/presentation/nav_destinations.dart';
import 'package:foodbase_mobile/src/models/enums.dart';

// Meal programmes, step 4: the slips to check, the verify-and-split dialog,
// receipts, and refunds and transfers. The promise under test: a payment
// cannot be confirmed until it adds up to the pesewa, and approving is kept
// apart from asking.

Map<String, dynamic> _claimJson({String status = 'RECEIVED', bool wards = true}) => {
      'id': 'c1',
      'status': status,
      'source': 'WHATSAPP',
      'chatId': '233241234567',
      'hasAttachment': false,
      'senderPhone': '+233241234567',
      'note': 'For Ama and Kojo',
      'guardianName': wards ? 'Abena Owusu' : null,
      'receivedAt': '2026-11-10T09:00:00.000Z',
      'household': {
        'wards': wards
            ? [
                {'memberId': 'ama', 'name': 'Ama Owusu', 'group': 'Class 4', 'advanceCents': 0, 'arrearsCents': 1500},
                {'memberId': 'kojo', 'name': 'Kojo Owusu', 'group': 'Class 2', 'advanceCents': 4000, 'arrearsCents': 0},
              ]
            : [],
      },
    };

class _FakeRepo implements MealPaymentsRepository {
  Map<String, dynamic>? verified;
  String? rejectedWith;
  final decided = <String>[];
  String? reversed;
  String? failWith;

  @override
  Future<PayReceipt> verify(Map<String, dynamic> body) async {
    if (failWith != null) throw ApiException(failWith!, statusCode: 409, code: 'DUPLICATE_REFERENCE');
    verified = body;
    return const PayReceipt(id: 'r1', number: 'MPR-1', status: 'POSTED', amountCents: 10000);
  }

  @override
  Future<void> rejectClaim(String id, String reason) async => rejectedWith = reason;
  @override
  Future<void> decideRefund(String id, {required bool approve}) async => decided.add('refund:$id:$approve');
  @override
  Future<void> decideTransfer(String id, {required bool approve}) async => decided.add('transfer:$id:$approve');
  @override
  Future<void> reverseReceipt(String id, String reason) async => reversed = '$id:$reason';
  @override
  Future<Uint8List> claimAttachment(String id) async => Uint8List(0);
  @override
  Future<List<PayWard>> searchMembers(String q) async =>
      const [PayWard(memberId: 'efua', name: 'Efua Mensah', group: 'Class 4', programmeName: 'Term 1')];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _page(_FakeRepo repo, {required Set<String> keys}) => ProviderScope(
      overrides: [
        permissionsProvider.overrideWithValue(Permissions(isAdmin: false, keys: keys)),
        mealPaymentsRepositoryProvider.overrideWithValue(repo),
        payClaimsProvider(true).overrideWith((ref) async => [
              PayClaim.fromJson(_claimJson()),
              PayClaim.fromJson({..._claimJson(status: 'NEEDS_REVIEW', wards: false), 'id': 'c2', 'senderPhone': '+233555000111', 'note': 'paid'}),
            ]),
        payClaimsProvider(false).overrideWith((ref) async => <PayClaim>[]),
        payReceiptsProvider.overrideWith((ref) async => [
              PayReceipt.fromJson({
                'id': 'r1',
                'number': 'MPR-20261109-ABCDE',
                'status': 'POSTED',
                'amountCents': 10000,
                'method': 'MOBILE_MONEY',
                'reference': 'TXN-0012',
                'paidOn': '2026-11-09',
                'verifiedBy': 'Esi',
                'allocations': [
                  {'memberName': 'Ama Owusu', 'amountCents': 6000},
                  {'memberName': 'Kojo Owusu', 'amountCents': 4000},
                ],
              }),
            ]),
        payAdjustmentsProvider.overrideWith((ref) async => (
              transfers: [const PayTransfer(id: 't1', fromName: 'Kojo Owusu', toName: 'Ama Owusu', amountCents: 2000, status: 'REQUESTED', reason: 'Parent asked', requestedBy: 'Esi')],
              refunds: [
                const PayRefund(id: 'f1', memberName: 'Kojo Owusu', amountCents: 2000, status: 'REQUESTED', reason: 'Leaving', requestedBy: 'Esi'),
                const PayRefund(id: 'f2', memberName: 'Efua Mensah', amountCents: 3000, status: 'APPROVED', reason: 'Overpaid', requestedBy: 'Esi', approvedBy: 'Mrs Sheez'),
              ],
            )),
      ],
      child: const MaterialApp(home: MealPaymentsPage()),
    );

Widget _dialog(_FakeRepo repo, {bool wards = true, String? claimId = 'c1'}) => ProviderScope(
      overrides: [
        mealPaymentsRepositoryProvider.overrideWithValue(repo),
        payClaimProvider('c1').overrideWith((ref) async => PayClaim.fromJson(_claimJson(wards: wards, status: wards ? 'RECEIVED' : 'NEEDS_REVIEW'))),
      ],
      child: MaterialApp(home: Scaffold(body: VerifyPaymentDialog(claimId: claimId, today: DateTime(2026, 11, 10)))),
    );

Future<void> _size(WidgetTester t, double w, double h) async {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

bool _enabled(WidgetTester t, Key k) => t.widget<FilledButton>(find.byKey(k)).onPressed != null;

const _finance = {'meal_programmes.finance'};

void main() {
  testWidgets('no access: says so', (t) async {
    await _size(t, 1280, 800);
    await t.pumpWidget(_page(_FakeRepo(), keys: {'meal_programmes.view'}));
    await t.pumpAndSettle();
    expect(find.text('You do not have access to meal payments'), findsOneWidget);
  });

  for (final width in [360.0, 1280.0]) {
    testWidgets('the slips to check, at ${width.toInt()} px', (t) async {
      await _size(t, width, 800);
      await t.pumpWidget(_page(_FakeRepo(), keys: _finance));
      await t.pumpAndSettle();
      expect(find.text('Abena Owusu'), findsOneWidget);
      expect(find.text('For Ama and Kojo'), findsOneWidget);
      expect(find.text('To check'), findsOneWidget);
      expect(find.text('Needs matching'), findsOneWidget);
      expect(find.text('+233555000111'), findsOneWidget, reason: 'an unknown sender shows by number');
      expect(t.takeException(), isNull);
    });
  }

  group('checking a payment', () {
    for (final width in [360.0, 1024.0]) {
      testWidgets('cannot be confirmed until it adds up, at ${width.toInt()} px', (t) async {
        await _size(t, width, 900);
        final repo = _FakeRepo();
        await t.pumpWidget(_dialog(repo));
        await t.pumpAndSettle();

        expect(find.text('From Abena Owusu'), findsOneWidget);
        expect(find.textContaining('owes GH₵ 15.00'), findsOneWidget);
        expect(find.textContaining('credit GH₵ 40.00'), findsOneWidget);
        expect(find.text('Enter the amount received first.'), findsOneWidget);
        expect(_enabled(t, const Key('pay-confirm')), isFalse);

        await t.enterText(find.byKey(const Key('pay-amount')), '100');
        await t.enterText(find.byKey(const Key('pay-reference')), 'TXN-0012');
        await t.ensureVisible(find.byKey(const Key('pay-alloc-ama')));
        await t.enterText(find.byKey(const Key('pay-alloc-ama')), '60');
        await t.pumpAndSettle();
        expect(find.text('GH₵ 40.00 still to share out.'), findsOneWidget);
        expect(_enabled(t, const Key('pay-confirm')), isFalse, reason: 'GHS 40 is unaccounted for');

        await t.enterText(find.byKey(const Key('pay-alloc-kojo')), '50');
        await t.pumpAndSettle();
        expect(find.text('GH₵ 10.00 more than was received.'), findsOneWidget);
        expect(_enabled(t, const Key('pay-confirm')), isFalse);

        await t.enterText(find.byKey(const Key('pay-alloc-kojo')), '40');
        await t.pumpAndSettle();
        expect(find.text('All GH₵ 100.00 is shared out.'), findsOneWidget);
        expect(_enabled(t, const Key('pay-confirm')), isTrue);
        expect(t.takeException(), isNull);

        await t.tap(find.byKey(const Key('pay-confirm')));
        await t.pumpAndSettle();
        expect(repo.verified!['claimId'], 'c1');
        expect(repo.verified!['amountCents'], 10000);
        expect(repo.verified!['method'], 'MOBILE_MONEY');
        expect(repo.verified!['paidOn'], '2026-11-10');
        expect(repo.verified!['allocations'], [
          {'memberId': 'ama', 'amountCents': 6000},
          {'memberId': 'kojo', 'amountCents': 4000},
        ]);
      });
    }

    testWidgets('a MoMo payment needs its reference', (t) async {
      await _size(t, 1024, 900);
      await t.pumpWidget(_dialog(_FakeRepo()));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('pay-amount')), '15');
      await t.enterText(find.byKey(const Key('pay-alloc-ama')), '15');
      await t.pumpAndSettle();
      expect(_enabled(t, const Key('pay-confirm')), isFalse);
      await t.enterText(find.byKey(const Key('pay-reference')), 'TXN-9');
      await t.pumpAndSettle();
      expect(_enabled(t, const Key('pay-confirm')), isTrue);
    });

    testWidgets('a refusal from the server is shown, and the dialog stays', (t) async {
      await _size(t, 1024, 900);
      final repo = _FakeRepo()..failWith = 'Reference TXN-0012 was already recorded on 2026-11-09';
      await t.pumpWidget(_dialog(repo));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('pay-amount')), '15');
      await t.enterText(find.byKey(const Key('pay-reference')), 'TXN-0012');
      await t.enterText(find.byKey(const Key('pay-alloc-ama')), '15');
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('pay-confirm')));
      await t.pumpAndSettle();
      expect(find.textContaining('was already recorded'), findsOneWidget);
      expect(find.text('Check this payment'), findsOneWidget);
    });

    testWidgets('an unmatched slip: find the child, then allocate', (t) async {
      await _size(t, 1024, 900);
      final repo = _FakeRepo();
      await t.pumpWidget(_dialog(repo, wards: false));
      await t.pumpAndSettle();
      expect(find.text('This number is not on any list'), findsOneWidget);
      expect(find.text('No child is linked to this sender. Find the child below.'), findsOneWidget);
      await t.enterText(find.byKey(const Key('pay-search')), 'efua');
      await t.tap(find.text('Find'));
      await t.pumpAndSettle();
      await t.tap(find.text('Add'));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('pay-amount')), '25');
      await t.enterText(find.byKey(const Key('pay-reference')), 'BNK-77881');
      await t.enterText(find.byKey(const Key('pay-alloc-efua')), '25');
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('pay-confirm')));
      await t.pumpAndSettle();
      expect(repo.verified!['allocations'], [
        {'memberId': 'efua', 'amountCents': 2500},
      ]);
    });

    testWidgets('rejecting needs a reason', (t) async {
      await _size(t, 1024, 900);
      final repo = _FakeRepo();
      await t.pumpWidget(_dialog(repo));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('pay-reject')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('reason-confirm')));
      await t.pumpAndSettle();
      expect(repo.rejectedWith, isNull, reason: 'no reason, no rejection');
      await t.enterText(find.byKey(const Key('reason-field')), 'Not on the MoMo statement');
      await t.tap(find.byKey(const Key('reason-confirm')));
      await t.pumpAndSettle();
      expect(repo.rejectedWith, 'Not on the MoMo statement');
    });

    testWidgets('a payment with no slip starts as cash and needs no reference', (t) async {
      await _size(t, 1024, 900);
      final repo = _FakeRepo();
      await t.pumpWidget(_dialog(repo, claimId: null));
      await t.pumpAndSettle();
      expect(find.text('Record a payment'), findsOneWidget);
      expect(find.byKey(const Key('pay-reject')), findsNothing);
      await t.enterText(find.byKey(const Key('pay-search')), 'efua');
      await t.tap(find.text('Find'));
      await t.pumpAndSettle();
      await t.tap(find.text('Add'));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('pay-amount')), '25');
      await t.enterText(find.byKey(const Key('pay-alloc-efua')), '25');
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('pay-confirm')));
      await t.pumpAndSettle();
      expect(repo.verified!['method'], 'CASH');
      expect(repo.verified!.containsKey('claimId'), isFalse);
    });
  });

  group('receipts, refunds and transfers', () {
    testWidgets('a receipt shows its split; only an approver can reverse it', (t) async {
      await _size(t, 1280, 900);
      final repo = _FakeRepo();
      await t.pumpWidget(_page(repo, keys: _finance));
      await t.pumpAndSettle();
      await t.tap(find.text('Receipts'));
      await t.pumpAndSettle();
      expect(find.text('GH₵ 100.00 · MPR-20261109-ABCDE'), findsOneWidget);
      expect(find.text('Ama Owusu: GH₵ 60.00'), findsOneWidget);
      expect(find.byKey(const Key('pay-reverse-r1')), findsNothing);

      await t.pumpWidget(_page(repo, keys: {..._finance, 'meal_programmes.approve'}));
      await t.pumpAndSettle();
      await t.tap(find.text('Receipts'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('pay-reverse-r1')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('reason-field')), 'MoMo reversed');
      await t.tap(find.byKey(const Key('reason-confirm')));
      await t.pumpAndSettle();
      expect(repo.reversed, 'r1:MoMo reversed');
    });

    for (final width in [360.0, 1280.0]) {
      testWidgets('asking and approving are kept apart, at ${width.toInt()} px', (t) async {
        await _size(t, width, 900);
        final repo = _FakeRepo();
        await t.pumpWidget(_page(repo, keys: _finance));
        await t.pumpAndSettle();
        await t.ensureVisible(find.text('Refunds and transfers'));
        await t.tap(find.text('Refunds and transfers'));
        await t.pumpAndSettle();
        expect(find.text('GH₵ 20.00 to Kojo Owusu'), findsOneWidget);
        expect(find.text('Approved, not yet paid'), findsOneWidget);
        expect(find.text('Approved is not paid. The money is set aside until it is paid out.'), findsOneWidget);
        expect(find.byKey(const Key('pay-refund-approve-f1')), findsNothing, reason: 'finance alone cannot approve');
        expect(find.byKey(const Key('pay-transfer-approve-t1')), findsNothing);
        expect(find.byKey(const Key('pay-refund-pay-f2')), findsOneWidget, reason: 'finance pays out what was approved');
        expect(t.takeException(), isNull);

        await t.pumpWidget(_page(repo, keys: {..._finance, 'meal_programmes.approve'}));
        await t.pumpAndSettle();
        await t.ensureVisible(find.text('Refunds and transfers'));
        await t.tap(find.text('Refunds and transfers'));
        await t.pumpAndSettle();
        await t.dragUntilVisible(find.byKey(const Key('pay-refund-approve-f1')), find.byType(ListView), const Offset(0, -150));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const Key('pay-refund-approve-f1')));
        await t.pumpAndSettle();
        await t.dragUntilVisible(find.byKey(const Key('pay-transfer-approve-t1')), find.byType(ListView), const Offset(0, -150));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const Key('pay-transfer-approve-t1')));
        await t.pumpAndSettle();
        expect(repo.decided, ['refund:f1:true', 'transfer:t1:true']);
      });
    }
  });

  test('the split is checked in whole pesewas', () {
    expect(payUnallocated(10000, [6000, 4000]), 0);
    expect(payUnallocated(10000, [6000]), 4000);
    expect(payUnallocated(10000, [6000, 5000]), -1000);
  });

  test('"Meal payments" shows for the finance permission alone, and only with the feature', () {
    bool shown(String path, Set<String> keys, Set<String> hidden) =>
        allDestinationsFor(UserRole.manager, keys, hiddenPaths: hidden).any((d) => d.path == path);
    expect(shown('/meal-payments', _finance, const {}), isTrue);
    expect(shown('/meal-programmes', _finance, const {}), isFalse);
    expect(shown('/meal-payments', _finance, kMealProgrammesPaths), isFalse, reason: 'feature off');
  });
}
