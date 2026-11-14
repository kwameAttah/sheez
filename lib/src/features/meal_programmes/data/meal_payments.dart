import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';

/// Step 4 of Meal programmes: payment claims, verified receipts, statements,
/// and credit transfers and refunds.
///
/// A claim is a slip someone sent. It is not money: only a receipt the
/// accountant verifies against the statement changes a child's balance.

String _s(dynamic v) => v is String ? v : '';
int _i(dynamic v) => v is num ? v.toInt() : 0;
List<Map<String, dynamic>> _maps(dynamic v) =>
    v is List ? v.whereType<Map<String, dynamic>>().toList() : const [];
DateTime? _d(dynamic v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;

/// A child a payment may be for, with how they stand.
class PayWard {
  const PayWard({
    required this.memberId,
    required this.name,
    required this.group,
    this.programmeName = '',
    this.advanceCents = 0,
    this.arrearsCents = 0,
    this.refundHeldCents = 0,
  });
  final String memberId;
  final String name;
  final String group;
  final String programmeName;
  final int advanceCents;
  final int arrearsCents;
  final int refundHeldCents;

  factory PayWard.fromJson(Map<String, dynamic> j) => PayWard(
        memberId: _s(j['memberId']),
        name: _s(j['name']),
        group: _s(j['group']),
        programmeName: _s(j['programmeName']),
        advanceCents: _i(j['advanceCents']),
        arrearsCents: _i(j['arrearsCents']),
        refundHeldCents: _i(j['refundHeldCents']),
      );
}

class PayClaim {
  const PayClaim({
    required this.id,
    required this.status,
    this.chatId,
    this.hasAttachment = false,
    this.senderPhone,
    this.senderName,
    this.note = '',
    this.guardianName,
    this.receivedAt,
    this.reason,
    this.decidedBy,
    this.wards = const [],
  });
  final String id;

  /// RECEIVED, NEEDS_REVIEW, VERIFIED or REJECTED.
  final String status;
  final String? chatId;
  final bool hasAttachment;
  final String? senderPhone;
  final String? senderName;
  final String note;
  final String? guardianName;
  final DateTime? receivedAt;
  final String? reason;
  final String? decidedBy;

  /// The sender's children as they stand now. Only on a single-claim read.
  final List<PayWard> wards;

  bool get isOpen => status == 'RECEIVED' || status == 'NEEDS_REVIEW';
  bool get needsMatching => status == 'NEEDS_REVIEW';
  String get from => guardianName ?? senderName ?? senderPhone ?? 'Unknown sender';

  factory PayClaim.fromJson(Map<String, dynamic> j) {
    final h = j['household'] is Map<String, dynamic> ? j['household'] as Map<String, dynamic> : const <String, dynamic>{};
    return PayClaim(
      id: _s(j['id']),
      status: _s(j['status']),
      chatId: j['chatId'] as String?,
      hasAttachment: j['hasAttachment'] == true,
      senderPhone: j['senderPhone'] as String?,
      senderName: j['senderName'] as String?,
      note: _s(j['note']),
      guardianName: j['guardianName'] as String?,
      receivedAt: _d(j['receivedAt']),
      reason: j['reason'] as String?,
      decidedBy: j['decidedBy'] as String?,
      wards: _maps(h['wards']).map(PayWard.fromJson).toList(),
    );
  }
}

class PayReceipt {
  const PayReceipt({
    required this.id,
    required this.number,
    required this.status,
    required this.amountCents,
    this.method = '',
    this.reference = '',
    this.paidOn = '',
    this.payerName = '',
    this.verifiedBy = '',
    this.reversalReason,
    this.lines = const [],
  });
  final String id;
  final String number;
  final String status;
  final int amountCents;
  final String method;
  final String reference;
  final String paidOn;
  final String payerName;
  final String verifiedBy;
  final String? reversalReason;

  /// "Ama Owusu GH₵ 60.00" per child.
  final List<({String name, int amountCents})> lines;

  bool get isReversed => status == 'REVERSED';

  factory PayReceipt.fromJson(Map<String, dynamic> j) => PayReceipt(
        id: _s(j['id']),
        number: _s(j['number']),
        status: _s(j['status']),
        amountCents: _i(j['amountCents']),
        method: _s(j['method']),
        reference: _s(j['reference']),
        paidOn: _s(j['paidOn']),
        payerName: _s(j['payerName']),
        verifiedBy: _s(j['verifiedBy']),
        reversalReason: j['reversalReason'] as String?,
        lines: _maps(j['allocations']).map((a) => (name: _s(a['memberName']), amountCents: _i(a['amountCents']))).toList(),
      );
}

class PayTransfer {
  const PayTransfer({required this.id, required this.fromName, required this.toName, required this.amountCents, required this.status, this.reason = '', this.requestedBy = '', this.decidedBy});
  final String id;
  final String fromName;
  final String toName;
  final int amountCents;
  final String status;
  final String reason;
  final String requestedBy;
  final String? decidedBy;

  factory PayTransfer.fromJson(Map<String, dynamic> j) => PayTransfer(
        id: _s(j['id']),
        fromName: _s(j['fromName']),
        toName: _s(j['toName']),
        amountCents: _i(j['amountCents']),
        status: _s(j['status']),
        reason: _s(j['reason']),
        requestedBy: _s(j['requestedBy']),
        decidedBy: j['decidedBy'] as String?,
      );
}

class PayRefund {
  const PayRefund({required this.id, required this.memberName, required this.amountCents, required this.status, this.reason = '', this.payTo = '', this.requestedBy = '', this.approvedBy, this.disbursementReference});
  final String id;
  final String memberName;
  final int amountCents;

  /// REQUESTED, APPROVED, REJECTED, CANCELLED, DISBURSED or RECONCILED.
  final String status;
  final String reason;
  final String payTo;
  final String requestedBy;
  final String? approvedBy;
  final String? disbursementReference;

  factory PayRefund.fromJson(Map<String, dynamic> j) => PayRefund(
        id: _s(j['id']),
        memberName: _s(j['memberName']),
        amountCents: _i(j['amountCents']),
        status: _s(j['status']),
        reason: _s(j['reason']),
        payTo: _s(j['payTo']),
        requestedBy: _s(j['requestedBy']),
        approvedBy: j['approvedBy'] as String?,
        disbursementReference: j['disbursementReference'] as String?,
      );
}

/// One line of a guardian's statement.
class StatementLine {
  const StatementLine({required this.type, required this.date, required this.amountCents, this.slotName, this.reason});
  final String type;
  final String date;
  final int amountCents;
  final String? slotName;
  final String? reason;

  String get label => switch (type) {
        'MEAL_SERVED' => 'Meal collected${slotName == null ? '' : ' ($slotName)'}',
        'MEAL_REVERSED' => 'Meal undone',
        'PAYMENT_VERIFIED' => 'Payment received',
        'PAYMENT_REVERSED' => 'Payment reversed',
        'OPENING_BALANCE' => 'Opening balance',
        'ADVANCE_TRANSFER_OUT' => 'Credit moved out',
        'ADVANCE_TRANSFER_IN' => 'Credit moved in',
        'REFUND_APPROVED' => 'Refund approved, set aside',
        'REFUND_CANCELLED' => 'Refund cancelled',
        'REFUND_DISBURSED' => 'Refund paid out',
        _ => type,
      };
}

class GuardianStatement {
  const GuardianStatement({this.guardianName, this.wards = const []});
  final String? guardianName;
  final List<({PayWard ward, int mealsCollected, int paidCents, List<StatementLine> lines})> wards;

  factory GuardianStatement.fromJson(Map<String, dynamic> j) => GuardianStatement(
        guardianName: j['guardianName'] as String?,
        wards: _maps(j['wards'])
            .map((w) => (
                  ward: PayWard.fromJson(w),
                  mealsCollected: _i(w['mealsCollected']),
                  paidCents: _i(w['paidCents']),
                  lines: _maps(w['movements'])
                      .map((m) => StatementLine(
                            type: _s(m['type']),
                            date: _s(m['date']),
                            amountCents: _i(m['amountCents']),
                            slotName: m['slotName'] as String?,
                            reason: m['reason'] as String?,
                          ))
                      .toList(),
                ))
            .toList(),
      );
}

const kPayMethods = <String, String>{
  'MOBILE_MONEY': 'Mobile money',
  'BANK_TRANSFER': 'Bank transfer',
  'CASH': 'Cash',
  'CHEQUE': 'Cheque',
  'OTHER': 'Other',
};

class MealPaymentsRepository {
  MealPaymentsRepository(this._api);
  final ApiClient _api;
  static const _b = '/meal-programmes';

  Future<List<PayClaim>> claims({required bool open}) => _api.get<List<PayClaim>>(
        '$_b/claims',
        query: {'status': open ? 'OPEN' : 'DONE'},
        parse: (d) => _maps((d as Map<String, dynamic>)['items']).map(PayClaim.fromJson).toList(),
      );

  Future<PayClaim> claim(String id) =>
      _api.get<PayClaim>('$_b/claims/$id', parse: (d) => PayClaim.fromJson(d as Map<String, dynamic>));

  Future<Uint8List> claimAttachment(String id) => _api.getBytes('$_b/claims/$id/attachment');

  Future<void> rejectClaim(String id, String reason) =>
      _api.post<void>('$_b/claims/$id/reject', body: {'reason': reason}, parse: (_) {});

  Future<void> claimFromMessage(String chatId, String messageId) => _api.post<void>(
        '$_b/claims/from-message',
        body: {'chatId': chatId, 'messageId': messageId},
        parse: (_) {},
      );

  Future<List<PayWard>> household(String phone) => _api.get<List<PayWard>>(
        '$_b/household',
        query: {'phone': phone},
        parse: (d) => _maps((d as Map<String, dynamic>)['wards']).map(PayWard.fromJson).toList(),
      );

  Future<List<PayWard>> searchMembers(String q) => _api.get<List<PayWard>>(
        '$_b/member-search',
        query: {'q': q},
        parse: (d) => _maps(d).map(PayWard.fromJson).toList(),
      );

  Future<PayReceipt> verify(Map<String, dynamic> body) =>
      _api.post<PayReceipt>('$_b/receipts', body: body, parse: (d) => PayReceipt.fromJson(d as Map<String, dynamic>));

  Future<List<PayReceipt>> receipts() =>
      _api.get<List<PayReceipt>>('$_b/receipts', parse: (d) => _maps(d).map(PayReceipt.fromJson).toList());

  Future<void> reverseReceipt(String id, String reason) =>
      _api.post<void>('$_b/receipts/$id/reverse', body: {'reason': reason}, parse: (_) {});

  Future<GuardianStatement> statement(String phone) => _api.get<GuardianStatement>(
        '$_b/guardian-statement',
        query: {'phone': phone},
        parse: (d) => GuardianStatement.fromJson(d as Map<String, dynamic>),
      );

  Future<({List<PayTransfer> transfers, List<PayRefund> refunds})> adjustments() => _api.get(
        '$_b/adjustments',
        parse: (d) {
          final m = d as Map<String, dynamic>;
          return (
            transfers: _maps(m['transfers']).map(PayTransfer.fromJson).toList(),
            refunds: _maps(m['refunds']).map(PayRefund.fromJson).toList(),
          );
        },
      );

  Future<void> requestTransfer(Map<String, dynamic> body) => _api.post<void>('$_b/transfers', body: body, parse: (_) {});
  Future<void> decideTransfer(String id, {required bool approve}) =>
      _api.post<void>('$_b/transfers/$id/decide', body: {'approve': approve}, parse: (_) {});
  Future<void> requestRefund(Map<String, dynamic> body) => _api.post<void>('$_b/refunds', body: body, parse: (_) {});
  Future<void> decideRefund(String id, {required bool approve}) =>
      _api.post<void>('$_b/refunds/$id/decide', body: {'approve': approve}, parse: (_) {});
  Future<void> cancelRefund(String id, String reason) =>
      _api.post<void>('$_b/refunds/$id/cancel', body: {'reason': reason}, parse: (_) {});
  Future<void> disburseRefund(String id, Map<String, dynamic> body) =>
      _api.post<void>('$_b/refunds/$id/disburse', body: body, parse: (_) {});
  Future<void> reconcileRefund(String id) => _api.post<void>('$_b/refunds/$id/reconcile', parse: (_) {});
}

final mealPaymentsRepositoryProvider = Provider<MealPaymentsRepository>(
  (ref) => MealPaymentsRepository(ref.watch(apiClientProvider)),
);

/// `true` = open claims, `false` = decided ones.
final payClaimsProvider = FutureProvider.autoDispose.family<List<PayClaim>, bool>(
  (ref, open) => ref.watch(mealPaymentsRepositoryProvider).claims(open: open),
);
final payClaimProvider = FutureProvider.autoDispose.family<PayClaim, String>(
  (ref, id) => ref.watch(mealPaymentsRepositoryProvider).claim(id),
);
final payClaimAttachmentProvider = FutureProvider.autoDispose.family<Uint8List, String>(
  (ref, id) => ref.watch(mealPaymentsRepositoryProvider).claimAttachment(id),
);
final payReceiptsProvider = FutureProvider.autoDispose<List<PayReceipt>>(
  (ref) => ref.watch(mealPaymentsRepositoryProvider).receipts(),
);
final payAdjustmentsProvider = FutureProvider.autoDispose(
  (ref) => ref.watch(mealPaymentsRepositoryProvider).adjustments(),
);
final guardianStatementProvider = FutureProvider.autoDispose.family<GuardianStatement, String>(
  (ref, phone) => ref.watch(mealPaymentsRepositoryProvider).statement(phone),
);

/// What is left to allocate, in pesewas. Negative means too much was entered.
int payUnallocated(int amountCents, Iterable<int> allocations) =>
    amountCents - allocations.fold<int>(0, (s, a) => s + a);
