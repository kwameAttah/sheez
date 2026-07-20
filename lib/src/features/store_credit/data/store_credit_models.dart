import '../../../core/utils/json_utils.dart';

/// One entry in the customer store-credit ledger. Issued when an online order is
/// cancelled with the "store credit instead of refund" option; walks
/// OUTSTANDING → REDEEMED once staff mark it used/served.
class StoreCreditEntry {
  const StoreCreditEntry({
    required this.id,
    required this.customerId,
    required this.customerName,
    required this.customerPhone,
    required this.amount,
    required this.status,
    required this.reason,
    this.sourceOrderNumber,
    this.redeemedNote,
    this.redeemedAt,
    this.createdAt,
  });

  final String id;
  final String customerId;
  final String? customerName;
  final String? customerPhone;

  /// Major currency units (e.g. 45.0 = ₵45.00).
  final double amount;

  /// 'OUTSTANDING' | 'REDEEMED'.
  final String status;
  final String reason;

  /// The cancelled order that generated the credit.
  final String? sourceOrderNumber;

  /// Free-text note staff added when marking it used (where it was spent).
  final String? redeemedNote;
  final DateTime? redeemedAt;
  final DateTime? createdAt;

  bool get isOutstanding => status == 'OUTSTANDING';

  factory StoreCreditEntry.fromJson(Map<String, dynamic> j) => StoreCreditEntry(
        id: (j['id'] ?? '').toString(),
        customerId: (j['customerId'] ?? '').toString(),
        customerName: asStringOrNull(j['customerName']),
        customerPhone: asStringOrNull(j['customerPhone']),
        amount: asDouble(j['amount']),
        status: (j['status'] ?? 'OUTSTANDING').toString(),
        reason: (j['reason'] ?? '').toString(),
        sourceOrderNumber: asStringOrNull(j['sourceOrderNumber']),
        redeemedNote: asStringOrNull(j['redeemedNote']),
        redeemedAt: asDateOrNull(j['redeemedAt']),
        createdAt: asDateOrNull(j['createdAt']),
      );
}

/// Outstanding-credit totals for the admin header.
class StoreCreditSummary {
  const StoreCreditSummary({required this.outstanding, required this.outstandingCount});

  final double outstanding;
  final int outstandingCount;

  factory StoreCreditSummary.fromJson(Map<String, dynamic> j) => StoreCreditSummary(
        outstanding: asDouble(j['outstanding']),
        outstandingCount: asInt(j['outstandingCount']),
      );
}
