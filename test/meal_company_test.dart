import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/core/network/api_exception.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_company.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/data/meal_programmes_models.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/presentation/company_pages.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/presentation/meal_dashboard_page.dart';
import 'package:foodbase_mobile/src/features/meal_programmes/presentation/meal_order_page.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/shell/presentation/nav_destinations.dart';

// Meal programmes, steps 6 and 7 in the app: an employee's own ordering page,
// the company's account, and the dashboard. The promises under test: a choice
// the server refused is never left on screen as if it stood; approving is kept
// apart from recording; and orders, meals, billing and money are shown as
// separate figures.

class _FakeRepo implements MealCompanyRepository {
  final chosen = <String>[];
  String? failWith;
  final calls = <String>[];

  @override
  Future<void> choose(String token, {required String date, required String slotId, String? dishId}) async {
    if (failWith != null) throw ApiException(failWith!, statusCode: 409, code: 'ORDERING_CLOSED');
    chosen.add('$date:$slotId:$dishId');
  }

  @override
  Future<void> addCredit(String statementId, int amountCents, String reason, {String? disputeId}) async =>
      calls.add('credit:$statementId:$amountCents:$disputeId');
  @override
  Future<void> rejectDispute(String id, String reason) async => calls.add('reject:$id:$reason');
  @override
  Future<void> reversePayment(String id, String reason) async => calls.add('reverse:$id:$reason');
  @override
  Future<void> recordPayment(String programmeId, Map<String, dynamic> body) async =>
      calls.add('pay:${body['amountCents']}:${body['method']}:${body['reference']}');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _orderPage = OrderPageData.fromJson({
  'name': 'Kofi Asante',
  'programmeName': 'Staff lunch',
  'institutionName': 'Volta Logistics',
  'days': [
    {
      'date': '2027-01-11',
      'closed': false,
      'closesAt': '2027-01-11T09:30:00.000Z',
      'dishes': [
        {'id': 'j', 'name': 'Jollof and chicken'},
        {'id': 'w', 'name': 'Waakye'},
      ],
      'slots': [
        {'slotId': 'l', 'name': 'Lunch', 'dishId': null},
      ],
    },
    {
      'date': '2027-01-08',
      'closed': true,
      'closesAt': '2027-01-08T09:30:00.000Z',
      'dishes': [
        {'id': 'j', 'name': 'Jollof and chicken'},
      ],
      'slots': [
        {'slotId': 'l', 'name': 'Lunch', 'dishId': 'j'},
      ],
    },
  ],
});

final _account = CompanyAccount.fromJson({
  'programmeName': 'Staff lunch',
  'institutionName': 'Volta Logistics',
  'billedCents': 900000,
  'creditedCents': 30000,
  'receivedCents': 500000,
  'outstandingCents': 370000,
  'onAccountCents': 0,
  'aged': {'current': 120000, 'days31to60': 250000, 'days61to90': 0, 'over90': 0},
  'statements': [
    {'id': 's2', 'number': 'MS-0002', 'from': '2027-02-01', 'to': '2027-02-28', 'status': 'ISSUED', 'mealCount': 300, 'totalCents': 900000, 'creditedCents': 30000, 'paidCents': 500000, 'outstandingCents': 370000},
    {'id': 's1', 'number': 'MS-0001', 'from': '2027-01-01', 'to': '2027-01-31', 'status': 'VOID', 'voidReason': 'Wrong period', 'totalCents': 100000},
  ],
  'payments': [
    {'id': 'p1', 'amountCents': 500000, 'method': 'BANK_TRANSFER', 'reference': 'TRF8812', 'receivedDate': '2027-03-02', 'status': 'RECORDED'},
  ],
  'disputes': [
    {'id': 'd1', 'statementId': 's2', 'statementNumber': 'MS-0002', 'amountCents': 3000, 'note': 'Kwame was on leave', 'status': 'OPEN'},
  ],
});

final _dash = MealDashboard.fromJson({
  'date': '2027-01-11',
  'from': '2027-01-01',
  'to': '2027-01-11',
  'guardians': {'receivedCents': 250000, 'receipts': 12, 'earnedCents': 180000, 'heldCents': 90000, 'owedCents': 20000, 'refundsHeldCents': 0},
  'companies': {'orderedMeals': 44, 'collectedMeals': 40, 'earnedCents': 120000, 'billedCents': 0, 'receivedCents': 0, 'outstandingCents': 0},
  'controls': {'slipsWaiting': 3, 'slipsNeedingReview': 1, 'refundsAwaitingApproval': 1, 'refundsAwaitingPayment': 0, 'transfersAwaitingApproval': 0, 'disputesOpen': 0},
  'programmes': [
    {
      'id': 'p1', 'name': 'Term 1', 'institutionName': 'Bright Future School', 'billedTo': 'GUARDIANS',
      'today': {'slots': [{'name': 'Lunch', 'eligible': 320, 'served': 200, 'paidAndAte': 180, 'unpaidAndAte': 20, 'paidAndAbsent': 90, 'noPaymentNoMeal': 30}]},
      'period': {'mealsServed': 720, 'earnedCents': 180000}, 'heldCents': 90000, 'owedCents': 20000,
    },
    {
      'id': 'p2', 'name': 'Staff lunch', 'institutionName': 'Volta Logistics', 'billedTo': 'COMPANY',
      'today': {'slots': [{'name': 'Lunch', 'eligible': 40, 'served': 12}]},
      'period': {'mealsServed': 40, 'earnedCents': 120000},
      'company': {'orderedMeals': 44, 'billedCents': 0, 'outstandingCents': 0},
    },
  ],
});

Future<void> _size(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _wrap(Widget child, _FakeRepo repo, {Set<String> keys = const {}}) => ProviderScope(
      overrides: [
        permissionsProvider.overrideWithValue(Permissions(isAdmin: false, keys: keys)),
        mealCompanyRepositoryProvider.overrideWithValue(repo),
        orderPageProvider('tok').overrideWith((ref) async => _orderPage),
        companyAccountProvider('p2').overrideWith((ref) async => _account),
        mealDashboardProvider.overrideWith((ref, k) async => _dash),
      ],
      child: MaterialApp(home: child),
    );

void main() {
  group("an employee's ordering page", () {
    for (final width in [360.0, 1024.0]) {
      testWidgets('shows their own name and the days at $width px', (tester) async {
        await _size(tester, width);
        await tester.pumpWidget(_wrap(const MealOrderPage(token: 'tok'), _FakeRepo()));
        await tester.pumpAndSettle();
        expect(find.text('Hello Kofi Asante'), findsOneWidget);
        expect(find.text('Jollof and chicken'), findsOneWidget);
        expect(find.text('Waakye'), findsOneWidget);
        expect(find.textContaining('GH'), findsNothing, reason: 'the ordering page carries no price');
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('a tap sends the choice', (tester) async {
      final repo = _FakeRepo();
      await tester.pumpWidget(_wrap(const MealOrderPage(token: 'tok'), repo));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('order-2027-01-11-w')));
      await tester.pumpAndSettle();
      expect(repo.chosen, ['2027-01-11:l:w']);
      expect(tester.widget<ChoiceChip>(find.byKey(const Key('order-2027-01-11-w'))).selected, isTrue);
      expect(find.text('No meal'), findsOneWidget);
    });

    testWidgets('a refused choice is not left on screen as if it stood', (tester) async {
      final repo = _FakeRepo()..failWith = 'Ordering for that day has closed';
      await tester.pumpWidget(_wrap(const MealOrderPage(token: 'tok'), repo));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('order-2027-01-11-w')));
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(find.byKey(const Key('order-2027-01-11-w'))).selected, isFalse);
      expect(find.byKey(const Key('order-error')), findsOneWidget);
      expect(find.text('Ordering for that day has closed'), findsOneWidget);
    });

    testWidgets('a closed day shows what was ordered and offers no choice', (tester) async {
      await tester.pumpWidget(_wrap(const MealOrderPage(token: 'tok'), _FakeRepo()));
      await tester.pumpAndSettle();
      expect(find.text('Ordering has closed'), findsOneWidget);
      expect(find.text('You ordered: Jollof and chicken'), findsOneWidget);
      expect(find.byKey(const Key('order-2027-01-08-j')), findsNothing);
    });
  });

  group("the company's account", () {
    for (final width in [360.0, 1024.0]) {
      testWidgets('lays out at $width px', (tester) async {
        await _size(tester, width);
        await tester.pumpWidget(_wrap(const CompanyAccountPage(programmeId: 'p2'), _FakeRepo(), keys: {'meal_programmes.finance', 'meal_programmes.approve'}));
        await tester.pumpAndSettle();
        expect(find.text('Still owed'), findsOneWidget);
        expect(find.text('GH₵ 3700.00'), findsOneWidget);
        expect(find.text('31 to 60 days'), findsOneWidget);
        expect(find.textContaining('MS-0002'), findsWidgets);
        // Further down the list, which is built as it scrolls on a phone.
        await tester.dragUntilVisible(find.text('Withdrawn'), find.byType(ListView), const Offset(0, -300));
        expect(find.text('Withdrawn'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('without the approve permission there is no credit note, withdraw or reverse', (tester) async {
      await _size(tester, 1024);
      await tester.pumpWidget(_wrap(const CompanyAccountPage(programmeId: 'p2'), _FakeRepo(), keys: {'meal_programmes.finance'}));
      await tester.pumpAndSettle();
      expect(find.text('Credit note'), findsNothing);
      expect(find.text('Withdraw'), findsNothing);
      expect(find.text('Reverse'), findsNothing);
      expect(find.text('Credit it'), findsNothing);
      expect(find.text('Company questions it'), findsOneWidget);
      expect(find.byKey(const Key('co-record-payment')), findsOneWidget);
    });

    testWidgets('crediting a question settles it against its statement', (tester) async {
      await _size(tester, 1024);
      final repo = _FakeRepo();
      await tester.pumpWidget(_wrap(const CompanyAccountPage(programmeId: 'p2'), repo, keys: {'meal_programmes.finance', 'meal_programmes.approve'}));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Credit it'));
      await tester.tap(find.text('Credit it'));
      await tester.pumpAndSettle();
      expect(repo.calls, ['credit:s2:3000:d1']);
    });

    testWidgets('a payment is recorded with its reference', (tester) async {
      await _size(tester, 1024);
      final repo = _FakeRepo();
      await tester.pumpWidget(_wrap(const CompanyAccountPage(programmeId: 'p2'), repo, keys: {'meal_programmes.finance'}));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('co-record-payment')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('co-pay-amount')), '1500');
      await tester.enterText(find.byKey(const Key('co-pay-reference')), 'TRF 9001');
      await tester.tap(find.byKey(const Key('co-pay-save')));
      await tester.pumpAndSettle();
      expect(repo.calls, ['pay:150000:BANK_TRANSFER:TRF 9001']);
    });

    testWidgets('someone without finance access sees none of it', (tester) async {
      await tester.pumpWidget(_wrap(const CompanyAccountPage(programmeId: 'p2'), _FakeRepo(), keys: {'meal_programmes.view'}));
      await tester.pumpAndSettle();
      expect(find.text('Still owed'), findsNothing);
      expect(find.textContaining('do not have access'), findsOneWidget);
    });
  });

  group('the dashboard', () {
    for (final width in [360.0, 1280.0]) {
      testWidgets('keeps orders, meals, billing and money apart at $width px', (tester) async {
        await _size(tester, width);
        await tester.pumpWidget(_wrap(const MealDashboardPage(), _FakeRepo(), keys: {'meal_programmes.finance'}));
        await tester.pumpAndSettle();
        expect(find.text('Money received'), findsNWidgets(2));
        expect(find.text('Revenue earned'), findsNWidgets(2));
        expect(find.text('Paid ahead, not yet eaten'), findsOneWidget);
        expect(find.text('Meals ordered'), findsOneWidget);
        expect(find.text('Meals collected'), findsOneWidget);
        expect(find.text('GH₵ 2500.00'), findsOneWidget);
        expect(find.text('GH₵ 1800.00'), findsOneWidget);
        expect(find.text('44'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('says what is waiting on someone', (tester) async {
      await _size(tester, 1280);
      await tester.pumpWidget(_wrap(const MealDashboardPage(), _FakeRepo(), keys: {'meal_programmes.finance'}));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dash-waiting')), findsOneWidget);
      expect(find.text('3 · Payment slips to check'), findsOneWidget);
      expect(find.text('1 · Refunds to approve'), findsOneWidget);
      expect(find.textContaining('Transfers to approve'), findsNothing);
    });

    testWidgets('is closed to someone without finance access', (tester) async {
      await tester.pumpWidget(_wrap(const MealDashboardPage(), _FakeRepo(), keys: {'meal_programmes.view'}));
      await tester.pumpAndSettle();
      expect(find.text('Revenue earned'), findsNothing);
    });
  });

  test('the cut-off reads as a sentence', () {
    MpProgramme p(String? time, int days) => MpProgramme(
        id: 'p', institutionId: 'i', institutionName: 'Volta', institutionType: 'COMPANY', name: 'Lunch', cutoffTime: time, cutoffDaysBefore: days);
    expect(mpCutoffText(p('09:30', 0)), 'Orders close at 09:30 on the day');
    expect(mpCutoffText(p('16:00', 1)), 'Orders close at 16:00 the day before');
    expect(mpCutoffText(p(null, 2)), 'Orders close at the start of the day, 2 days before');
  });

  test('the dashboard is hidden with the rest of the module', () {
    expect(kMealProgrammesPaths.contains('/meal-dashboard'), isTrue);
  });
}
