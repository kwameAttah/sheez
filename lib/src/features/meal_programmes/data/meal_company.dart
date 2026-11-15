import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';

/// Steps 6 and 7 of Meal programmes: the company flow (menu, staff orders,
/// statements, the company's account) and the programme dashboard.
///
/// An order is not a charge. What a company owes is worked out on the server
/// from orders and meals handed over, under its contract rule, and frozen by a
/// statement.

String _s(dynamic v) => v is String ? v : '';
int _i(dynamic v) => v is num ? v.toInt() : 0;
Map<String, dynamic> _m(dynamic v) => v is Map<String, dynamic> ? v : const {};
List<Map<String, dynamic>> _maps(dynamic v) =>
    v is List ? v.whereType<Map<String, dynamic>>().toList() : const [];

class OrderLink {
  const OrderLink({required this.memberId, required this.name, required this.group, required this.url, this.phone});
  final String memberId;
  final String name;
  final String group;
  final String url;
  final String? phone;
  factory OrderLink.fromJson(Map<String, dynamic> j) => OrderLink(
        memberId: _s(j['memberId']),
        name: _s(j['name']),
        group: _s(j['group']),
        url: _s(j['url']),
        phone: j['phone'] as String?,
      );
}

class DishTotal {
  const DishTotal(this.dishName, this.count);
  final String dishName;
  final int count;
}

class DaySlotOrders {
  const DaySlotOrders({required this.name, this.ordered = 0, this.notOrdered = 0, this.collected = 0, this.totals = const []});
  final String name;
  final int ordered;
  final int notOrdered;
  final int collected;
  final List<DishTotal> totals;
}

class DayOrders {
  const DayOrders({required this.date, this.closed = false, this.closesAt, this.servesToday = true, this.slots = const []});
  final String date;
  final bool closed;
  final DateTime? closesAt;
  final bool servesToday;
  final List<DaySlotOrders> slots;

  factory DayOrders.fromJson(Map<String, dynamic> j) => DayOrders(
        date: _s(j['date']),
        closed: j['closed'] == true,
        closesAt: DateTime.tryParse(_s(j['closesAt']))?.toLocal(),
        servesToday: j['servesToday'] != false,
        slots: _maps(j['slots'])
            .map((s) => DaySlotOrders(
                  name: _s(s['name']),
                  ordered: _i(s['ordered']),
                  notOrdered: _i(s['notOrdered']),
                  collected: _i(s['collected']),
                  totals: _maps(s['totals']).map((t) => DishTotal(_s(t['dishName']), _i(t['count']))).toList(),
                ))
            .toList(),
      );
}

class ChargeLine {
  const ChargeLine({required this.kind, required this.memberName, required this.date, required this.slotName, this.dishName = '', this.quantity = 1, this.amountCents = 0});
  final String kind;
  final String memberName;
  final String date;
  final String slotName;
  final String dishName;
  final int quantity;
  final int amountCents;

  String get kindLabel => switch (kind) {
        'ORDERED_NOT_COLLECTED' => 'Ordered, not collected',
        'MINIMUM_SHORTFALL' => 'Up to the agreed minimum',
        _ => 'Collected',
      };

  factory ChargeLine.fromJson(Map<String, dynamic> j) => ChargeLine(
        kind: _s(j['kind']),
        memberName: _s(j['memberName']),
        date: _s(j['date']),
        slotName: _s(j['slotName']),
        dishName: _s(j['dishName']),
        quantity: _i(j['quantity']),
        amountCents: _i(j['amountCents']),
      );
}

class ChargePreview {
  const ChargePreview({this.ordered = 0, this.collected = 0, this.mealCount = 0, this.totalCents = 0, this.lines = const []});
  final int ordered;
  final int collected;
  final int mealCount;
  final int totalCents;
  final List<ChargeLine> lines;
  factory ChargePreview.fromJson(Map<String, dynamic> j) => ChargePreview(
        ordered: _i(j['ordered']),
        collected: _i(j['collected']),
        mealCount: _i(j['mealCount']),
        totalCents: _i(j['totalCents']),
        lines: _maps(j['lines']).map(ChargeLine.fromJson).toList(),
      );
}

class CompanyStatement {
  const CompanyStatement({
    required this.id,
    required this.number,
    required this.from,
    required this.to,
    this.issuedDate = '',
    this.status = 'ISSUED',
    this.mealCount = 0,
    this.totalCents = 0,
    this.creditedCents = 0,
    this.paidCents = 0,
    this.outstandingCents = 0,
    this.daysOld = 0,
    this.voidReason,
    this.lines = const [],
  });
  final String id;
  final String number;
  final String from;
  final String to;
  final String issuedDate;
  final String status;
  final int mealCount;
  final int totalCents;
  final int creditedCents;
  final int paidCents;
  final int outstandingCents;
  final int daysOld;
  final String? voidReason;
  final List<ChargeLine> lines;
  bool get isVoid => status == 'VOID';

  factory CompanyStatement.fromJson(Map<String, dynamic> j) => CompanyStatement(
        id: _s(j['id']),
        number: _s(j['number']),
        from: _s(j['from']),
        to: _s(j['to']),
        issuedDate: _s(j['issuedDate']),
        status: _s(j['status']).isEmpty ? 'ISSUED' : _s(j['status']),
        mealCount: _i(j['mealCount']),
        totalCents: _i(j['totalCents']),
        creditedCents: _i(j['creditedCents']),
        paidCents: _i(j['paidCents']),
        outstandingCents: _i(j['outstandingCents']),
        daysOld: _i(j['daysOld']),
        voidReason: j['voidReason'] as String?,
        lines: _maps(j['lines']).map(ChargeLine.fromJson).toList(),
      );
}

class CompanyPayment {
  const CompanyPayment({required this.id, required this.amountCents, this.method = '', this.reference = '', this.receivedDate = '', this.status = 'RECORDED', this.reversalReason});
  final String id;
  final int amountCents;
  final String method;
  final String reference;
  final String receivedDate;
  final String status;
  final String? reversalReason;
  bool get reversed => status == 'REVERSED';
  factory CompanyPayment.fromJson(Map<String, dynamic> j) => CompanyPayment(
        id: _s(j['id']),
        amountCents: _i(j['amountCents']),
        method: _s(j['method']),
        reference: _s(j['reference']),
        receivedDate: _s(j['receivedDate']),
        status: _s(j['status']).isEmpty ? 'RECORDED' : _s(j['status']),
        reversalReason: j['reversalReason'] as String?,
      );
}

class CompanyDispute {
  const CompanyDispute({required this.id, required this.statementId, this.statementNumber = '', this.amountCents = 0, this.note = '', this.status = 'OPEN', this.resolution});
  final String id;
  final String statementId;
  final String statementNumber;
  final int amountCents;
  final String note;
  final String status;
  final String? resolution;
  bool get open => status == 'OPEN';
  factory CompanyDispute.fromJson(Map<String, dynamic> j) => CompanyDispute(
        id: _s(j['id']),
        statementId: _s(j['statementId']),
        statementNumber: _s(j['statementNumber']),
        amountCents: _i(j['amountCents']),
        note: _s(j['note']),
        status: _s(j['status']).isEmpty ? 'OPEN' : _s(j['status']),
        resolution: j['resolution'] as String?,
      );
}

class CompanyAccount {
  const CompanyAccount({
    this.programmeName = '',
    this.institutionName = '',
    this.billedCents = 0,
    this.creditedCents = 0,
    this.receivedCents = 0,
    this.outstandingCents = 0,
    this.onAccountCents = 0,
    this.agedCurrent = 0,
    this.aged31to60 = 0,
    this.aged61to90 = 0,
    this.agedOver90 = 0,
    this.statements = const [],
    this.payments = const [],
    this.disputes = const [],
  });
  final String programmeName;
  final String institutionName;
  final int billedCents;
  final int creditedCents;
  final int receivedCents;
  final int outstandingCents;
  final int onAccountCents;
  final int agedCurrent;
  final int aged31to60;
  final int aged61to90;
  final int agedOver90;
  final List<CompanyStatement> statements;
  final List<CompanyPayment> payments;
  final List<CompanyDispute> disputes;

  factory CompanyAccount.fromJson(Map<String, dynamic> j) {
    final a = _m(j['aged']);
    return CompanyAccount(
      programmeName: _s(j['programmeName']),
      institutionName: _s(j['institutionName']),
      billedCents: _i(j['billedCents']),
      creditedCents: _i(j['creditedCents']),
      receivedCents: _i(j['receivedCents']),
      outstandingCents: _i(j['outstandingCents']),
      onAccountCents: _i(j['onAccountCents']),
      agedCurrent: _i(a['current']),
      aged31to60: _i(a['days31to60']),
      aged61to90: _i(a['days61to90']),
      agedOver90: _i(a['over90']),
      statements: _maps(j['statements']).map(CompanyStatement.fromJson).toList(),
      payments: _maps(j['payments']).map(CompanyPayment.fromJson).toList(),
      disputes: _maps(j['disputes']).map(CompanyDispute.fromJson).toList(),
    );
  }
}

// ── The employee's own ordering page ────────────────────────────────────────

class OrderSlot {
  const OrderSlot({required this.slotId, required this.name, this.dishId});
  final String slotId;
  final String name;
  final String? dishId;
}

class OrderDay {
  const OrderDay({required this.date, this.closed = false, this.closesAt, this.dishes = const [], this.slots = const []});
  final String date;
  final bool closed;
  final DateTime? closesAt;
  final List<({String id, String name})> dishes;
  final List<OrderSlot> slots;
}

class OrderPageData {
  const OrderPageData({required this.name, this.programmeName = '', this.institutionName = '', this.days = const []});
  final String name;
  final String programmeName;
  final String institutionName;
  final List<OrderDay> days;

  factory OrderPageData.fromJson(Map<String, dynamic> j) => OrderPageData(
        name: _s(j['name']),
        programmeName: _s(j['programmeName']),
        institutionName: _s(j['institutionName']),
        days: _maps(j['days'])
            .map((d) => OrderDay(
                  date: _s(d['date']),
                  closed: d['closed'] == true,
                  closesAt: DateTime.tryParse(_s(d['closesAt']))?.toLocal(),
                  dishes: _maps(d['dishes']).map((x) => (id: _s(x['id']), name: _s(x['name']))).toList(),
                  slots: _maps(d['slots'])
                      .map((x) => OrderSlot(slotId: _s(x['slotId']), name: _s(x['name']), dishId: x['dishId'] as String?))
                      .toList(),
                ))
            .toList(),
      );
}

// ── The dashboard ───────────────────────────────────────────────────────────

class DashSlot {
  const DashSlot({required this.name, this.eligible = 0, this.served = 0, this.paidAndAte = 0, this.unpaidAndAte = 0, this.paidAndAbsent = 0, this.noPaymentNoMeal = 0});
  final String name;
  final int eligible;
  final int served;
  final int paidAndAte;
  final int unpaidAndAte;
  final int paidAndAbsent;
  final int noPaymentNoMeal;
}

class DashProgramme {
  const DashProgramme({
    required this.id,
    required this.name,
    this.institutionName = '',
    this.company = false,
    this.slots = const [],
    this.mealsServed = 0,
    this.earnedCents = 0,
    this.heldCents = 0,
    this.owedCents = 0,
    this.orderedMeals = 0,
    this.billedCents = 0,
    this.outstandingCents = 0,
  });
  final String id;
  final String name;
  final String institutionName;
  final bool company;
  final List<DashSlot> slots;
  final int mealsServed;
  final int earnedCents;
  final int heldCents;
  final int owedCents;
  final int orderedMeals;
  final int billedCents;
  final int outstandingCents;
}

class MealDashboard {
  const MealDashboard({
    required this.date,
    required this.from,
    required this.to,
    this.programmes = const [],
    this.guardians = const {},
    this.companies = const {},
    this.controls = const {},
  });
  final String date;
  final String from;
  final String to;
  final List<DashProgramme> programmes;
  final Map<String, int> guardians;
  final Map<String, int> companies;
  final Map<String, int> controls;

  int g(String k) => guardians[k] ?? 0;
  int c(String k) => companies[k] ?? 0;
  int w(String k) => controls[k] ?? 0;
  int get waiting => controls.values.fold(0, (a, b) => a + b) - w('slipsNeedingReview');

  static Map<String, int> _ints(dynamic v) =>
      {for (final e in _m(v).entries) if (e.value is num) e.key: (e.value as num).toInt()};

  factory MealDashboard.fromJson(Map<String, dynamic> j) => MealDashboard(
        date: _s(j['date']),
        from: _s(j['from']),
        to: _s(j['to']),
        guardians: _ints(j['guardians']),
        companies: _ints(j['companies']),
        controls: _ints(j['controls']),
        programmes: _maps(j['programmes']).map((p) {
          final period = _m(p['period']);
          final co = _m(p['company']);
          return DashProgramme(
            id: _s(p['id']),
            name: _s(p['name']),
            institutionName: _s(p['institutionName']),
            company: _s(p['billedTo']) == 'COMPANY',
            mealsServed: _i(period['mealsServed']),
            earnedCents: _i(period['earnedCents']),
            heldCents: _i(p['heldCents']),
            owedCents: _i(p['owedCents']),
            orderedMeals: _i(co['orderedMeals']),
            billedCents: _i(co['billedCents']),
            outstandingCents: _i(co['outstandingCents']),
            slots: _maps(_m(p['today'])['slots'])
                .map((s) => DashSlot(
                      name: _s(s['name']),
                      eligible: _i(s['eligible']),
                      served: _i(s['served']),
                      paidAndAte: _i(s['paidAndAte']),
                      unpaidAndAte: _i(s['unpaidAndAte']),
                      paidAndAbsent: _i(s['paidAndAbsent']),
                      noPaymentNoMeal: _i(s['noPaymentNoMeal']),
                    ))
                .toList(),
          );
        }).toList(),
      );
}

class MealCompanyRepository {
  MealCompanyRepository(this._api);
  final ApiClient _api;
  static const _b = '/meal-programmes';

  CompanyAccount _account(dynamic d) => CompanyAccount.fromJson(d as Map<String, dynamic>);

  Future<List<OrderLink>> orderLinks(String programmeId) => _api.get<List<OrderLink>>(
        '$_b/programmes/$programmeId/order-links',
        parse: (d) => _maps(d).map(OrderLink.fromJson).toList(),
      );

  Future<DayOrders> dayOrders(String programmeId, String date) => _api.get<DayOrders>(
        '$_b/programmes/$programmeId/orders',
        query: {'date': date},
        parse: (d) => DayOrders.fromJson(d as Map<String, dynamic>),
      );

  Future<ChargePreview> charges(String programmeId, String from, String to) => _api.get<ChargePreview>(
        '$_b/programmes/$programmeId/charges',
        query: {'from': from, 'to': to},
        parse: (d) => ChargePreview.fromJson(d as Map<String, dynamic>),
      );

  Future<CompanyAccount> account(String programmeId) =>
      _api.get<CompanyAccount>('$_b/programmes/$programmeId/account', parse: _account);

  Future<void> issueStatement(String programmeId, String from, String to) =>
      _api.post<void>('$_b/programmes/$programmeId/statements', body: {'from': from, 'to': to}, parse: (_) {});

  Future<CompanyStatement> statement(String id) => _api.get<CompanyStatement>(
        '$_b/statements/$id',
        parse: (d) => CompanyStatement.fromJson(d as Map<String, dynamic>),
      );

  Future<void> voidStatement(String id, String reason) =>
      _api.post<void>('$_b/statements/$id/void', body: {'reason': reason}, parse: (_) {});

  Future<void> addCredit(String statementId, int amountCents, String reason, {String? disputeId}) => _api.post<void>(
        '$_b/statements/$statementId/credits',
        body: {'amountCents': amountCents, 'reason': reason, if (disputeId != null) 'disputeId': disputeId},
        parse: (_) {},
      );

  Future<void> raiseDispute(String statementId, int amountCents, String note) => _api.post<void>(
        '$_b/statements/$statementId/disputes',
        body: {'amountCents': amountCents, 'note': note},
        parse: (_) {},
      );

  Future<void> rejectDispute(String id, String reason) =>
      _api.post<void>('$_b/disputes/$id/reject', body: {'reason': reason}, parse: (_) {});

  Future<void> recordPayment(String programmeId, Map<String, dynamic> body) =>
      _api.post<void>('$_b/programmes/$programmeId/company-payments', body: body, parse: (_) {});

  Future<void> reversePayment(String id, String reason) =>
      _api.post<void>('$_b/company-payments/$id/reverse', body: {'reason': reason}, parse: (_) {});

  Future<MealDashboard> dashboard({String? from, String? to}) => _api.get<MealDashboard>(
        '$_b/dashboard',
        query: {if (from != null) 'from': from, if (to != null) 'to': to},
        parse: (d) => MealDashboard.fromJson(d as Map<String, dynamic>),
      );

  // The employee's own page: no sign-in, the link is the key.
  Future<OrderPageData> openOrderLink(String token) => _api.get<OrderPageData>(
        '/meal-order/$token',
        parse: (d) => OrderPageData.fromJson(d as Map<String, dynamic>),
      );

  Future<void> choose(String token, {required String date, required String slotId, String? dishId}) => _api.post<void>(
        '/meal-order/$token',
        body: {'date': date, 'slotId': slotId, 'dishId': dishId},
        parse: (_) {},
      );
}

final mealCompanyRepositoryProvider =
    Provider<MealCompanyRepository>((ref) => MealCompanyRepository(ref.watch(apiClientProvider)));

final orderLinksProvider = FutureProvider.autoDispose.family<List<OrderLink>, String>(
  (ref, id) => ref.watch(mealCompanyRepositoryProvider).orderLinks(id),
);
final dayOrdersProvider = FutureProvider.autoDispose.family<DayOrders, ({String programmeId, String date})>(
  (ref, k) => ref.watch(mealCompanyRepositoryProvider).dayOrders(k.programmeId, k.date),
);
final companyAccountProvider = FutureProvider.autoDispose.family<CompanyAccount, String>(
  (ref, id) => ref.watch(mealCompanyRepositoryProvider).account(id),
);
final mealDashboardProvider = FutureProvider.autoDispose.family<MealDashboard, ({String from, String to})>(
  (ref, k) => ref.watch(mealCompanyRepositoryProvider).dashboard(from: k.from, to: k.to),
);
final orderPageProvider = FutureProvider.autoDispose.family<OrderPageData, String>(
  (ref, token) => ref.watch(mealCompanyRepositoryProvider).openOrderLink(token),
);
