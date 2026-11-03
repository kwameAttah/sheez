import '../core/utils/json_utils.dart';

/// Finance accounting (double-entry ledger) — `/api/accounting/*`, behind the
/// `finance_accounting` platform feature. Every amount is integer pesewas
/// ("cents") exactly as the server stores it; never a double.

Map<String, String> _stringMap(dynamic v) => v is Map
    ? v.map((k, val) => MapEntry(k.toString(), val?.toString() ?? ''))
    : <String, String>{};

class LedgerAccount {
  const LedgerAccount({
    required this.code,
    required this.name,
    required this.type,
    required this.group,
    required this.isContra,
    required this.normalSide,
    required this.systemKey,
    required this.isActive,
    required this.hasPostings,
  });

  final String code;
  final String name;

  /// ASSET | LIABILITY | EQUITY | REVENUE | EXPENSE
  final String type;
  final String group;
  final bool isContra;

  /// DEBIT | CREDIT
  final String normalSide;
  final String? systemKey;
  final bool isActive;
  final bool hasPostings;

  String get label => '$code · $name';

  factory LedgerAccount.fromJson(Map<String, dynamic> j) => LedgerAccount(
    code: j['code']?.toString() ?? '',
    name: j['name']?.toString() ?? '',
    type: j['type']?.toString() ?? 'ASSET',
    group: j['group']?.toString() ?? '',
    isContra: asBool(j['isContra']),
    normalSide: j['normalSide']?.toString() ?? 'DEBIT',
    systemKey: asStringOrNull(j['systemKey']),
    isActive: asBool(j['isActive'], true),
    hasPostings: asBool(j['hasPostings']),
  );
}

class JournalLine {
  const JournalLine({
    required this.accountCode,
    required this.accountName,
    required this.debitCents,
    required this.creditCents,
    this.branchId,
    this.note,
  });

  final String accountCode;
  final String accountName;
  final int debitCents;
  final int creditCents;
  final String? branchId;
  final String? note;

  factory JournalLine.fromJson(Map<String, dynamic> j) => JournalLine(
    accountCode: j['accountCode']?.toString() ?? '',
    accountName: j['accountName']?.toString() ?? '',
    debitCents: asInt(j['debitCents']),
    creditCents: asInt(j['creditCents']),
    branchId: asStringOrNull(j['branchId']),
    note: asStringOrNull(j['note']),
  );
}

class Journal {
  const Journal({
    required this.id,
    required this.number,
    required this.date,
    required this.status,
    required this.source,
    required this.sourceRef,
    required this.memo,
    required this.reason,
    required this.lines,
    required this.totalCents,
    required this.createdById,
    required this.createdByName,
    required this.createdAt,
    required this.approvedByName,
    required this.selfApproved,
    required this.rejectedByName,
    required this.rejectionComment,
    required this.reversesNumber,
    required this.reversedByNumber,
    required this.latePostingFromDate,
    required this.meta,
  });

  final String id;
  final String number;

  /// Business date, YYYY-MM-DD.
  final String date;

  /// POSTED | PENDING_APPROVAL | REJECTED
  final String status;

  /// MANUAL | SALE | SALE_VOID | TILL_CLOSE | EXPENSE | INCOME | REVERSAL
  final String source;
  final String? sourceRef;
  final String memo;
  final String? reason;
  final List<JournalLine> lines;
  final int totalCents;
  final String createdById;
  final String createdByName;
  final DateTime? createdAt;
  final String? approvedByName;
  final bool selfApproved;
  final String? rejectedByName;
  final String? rejectionComment;
  final String? reversesNumber;
  final String? reversedByNumber;
  final String? latePostingFromDate;
  final Map<String, dynamic>? meta;

  bool get isPending => status == 'PENDING_APPROVAL';
  bool get isPosted => status == 'POSTED';
  bool get isManual => source == 'MANUAL';

  factory Journal.fromJson(Map<String, dynamic> j) => Journal(
    id: j['id']?.toString() ?? '',
    number: j['number']?.toString() ?? '',
    date: j['date']?.toString() ?? '',
    status: j['status']?.toString() ?? 'POSTED',
    source: j['source']?.toString() ?? 'MANUAL',
    sourceRef: asStringOrNull(j['sourceRef']),
    memo: j['memo']?.toString() ?? '',
    reason: asStringOrNull(j['reason']),
    lines: asMapList(j['lines']).map(JournalLine.fromJson).toList(),
    totalCents: asInt(j['totalCents']),
    createdById: j['createdById']?.toString() ?? '',
    createdByName: j['createdByName']?.toString() ?? '',
    createdAt: asDateOrNull(j['createdAt']),
    approvedByName: asStringOrNull(j['approvedByName']),
    selfApproved: asBool(j['selfApproved']),
    rejectedByName: asStringOrNull(j['rejectedByName']),
    rejectionComment: asStringOrNull(j['rejectionComment']),
    reversesNumber: asStringOrNull(j['reversesNumber']),
    reversedByNumber: asStringOrNull(j['reversedByNumber']),
    latePostingFromDate: asStringOrNull(j['latePostingFromDate']),
    meta: j['meta'] is Map<String, dynamic> ? j['meta'] as Map<String, dynamic> : null,
  );
}

class AccountingLimits {
  const AccountingLimits({
    required this.journalApprovalThresholdCents,
    required this.backdateDays,
    required this.tillToleranceCents,
  });

  final int journalApprovalThresholdCents;
  final int backdateDays;
  final int tillToleranceCents;

  factory AccountingLimits.fromJson(Map<String, dynamic> j) => AccountingLimits(
    journalApprovalThresholdCents: asInt(j['journalApprovalThresholdCents'], 100000),
    backdateDays: asInt(j['backdateDays'], 31),
    tillToleranceCents: asInt(j['tillToleranceCents'], 500),
  );
}

class AccountingSettings {
  const AccountingSettings({
    required this.initialized,
    required this.startDate,
    required this.limits,
    required this.receiptAccounts,
    required this.paymentAccounts,
    required this.categoryAccounts,
    required this.revenueAccounts,
    required this.lastRunAt,
    required this.lastRunSummary,
  });

  final bool initialized;
  final String? startDate;
  final AccountingLimits limits;
  final Map<String, String> receiptAccounts;
  final Map<String, String> paymentAccounts;
  final Map<String, String> categoryAccounts;
  final Map<String, String> revenueAccounts;
  final DateTime? lastRunAt;
  final Map<String, dynamic>? lastRunSummary;

  factory AccountingSettings.fromJson(Map<String, dynamic> j) {
    final sweep = j['sweep'] as Map<String, dynamic>? ?? const {};
    return AccountingSettings(
      initialized: asBool(j['initialized']),
      startDate: asStringOrNull(j['startDate']),
      limits: AccountingLimits.fromJson(j['limits'] as Map<String, dynamic>? ?? const {}),
      receiptAccounts: _stringMap(j['receiptAccounts']),
      paymentAccounts: _stringMap(j['paymentAccounts']),
      categoryAccounts: _stringMap(j['categoryAccounts']),
      revenueAccounts: _stringMap(j['revenueAccounts']),
      lastRunAt: asDateOrNull(sweep['lastRunAt']),
      lastRunSummary: sweep['lastRunSummary'] as Map<String, dynamic>?,
    );
  }
}

class AccountingStatus {
  const AccountingStatus({
    required this.initialized,
    required this.settings,
    required this.booksBalanced,
    required this.differenceCents,
    required this.pendingApprovals,
    required this.exceptions,
    required this.currentPeriod,
    required this.currentPeriodStatus,
  });

  final bool initialized;
  final AccountingSettings settings;
  final bool booksBalanced;
  final int differenceCents;
  final int pendingApprovals;
  final int exceptions;
  final String? currentPeriod;
  final String? currentPeriodStatus;

  factory AccountingStatus.fromJson(Map<String, dynamic> j) => AccountingStatus(
    initialized: asBool(j['initialized']),
    settings: AccountingSettings.fromJson(j['settings'] as Map<String, dynamic>? ?? const {}),
    booksBalanced: asBool(j['booksBalanced'], true),
    differenceCents: asInt(j['differenceCents']),
    pendingApprovals: asInt(j['pendingApprovals']),
    exceptions: asInt(j['exceptions']),
    currentPeriod: asStringOrNull(j['currentPeriod']),
    currentPeriodStatus: asStringOrNull(j['currentPeriodStatus']),
  );
}

class LedgerException {
  const LedgerException({
    required this.key,
    required this.sourceType,
    required this.sourceRef,
    required this.message,
    required this.attempts,
    required this.lastSeenAt,
  });

  final String key;
  final String sourceType;
  final String? sourceRef;
  final String message;
  final int attempts;
  final DateTime? lastSeenAt;

  factory LedgerException.fromJson(Map<String, dynamic> j) => LedgerException(
    key: j['key']?.toString() ?? '',
    sourceType: j['sourceType']?.toString() ?? '',
    sourceRef: asStringOrNull(j['sourceRef']),
    message: j['message']?.toString() ?? '',
    attempts: asInt(j['attempts'], 1),
    lastSeenAt: asDateOrNull(j['lastSeenAt']),
  );
}

class LedgerPeriod {
  const LedgerPeriod({
    required this.period,
    required this.status,
    required this.closedByName,
    required this.lockedByName,
    required this.reopenedByName,
    required this.reopenReason,
    required this.pendingApprovals,
  });

  final String period;

  /// OPEN | CLOSED | LOCKED
  final String status;
  final String? closedByName;
  final String? lockedByName;
  final String? reopenedByName;
  final String? reopenReason;
  final int pendingApprovals;

  factory LedgerPeriod.fromJson(Map<String, dynamic> j) => LedgerPeriod(
    period: j['period']?.toString() ?? '',
    status: j['status']?.toString() ?? 'OPEN',
    closedByName: asStringOrNull(j['closedByName']),
    lockedByName: asStringOrNull(j['lockedByName']),
    reopenedByName: asStringOrNull(j['reopenedByName']),
    reopenReason: asStringOrNull(j['reopenReason']),
    pendingApprovals: asInt(j['pendingApprovals']),
  );
}

class TrialBalanceRow {
  const TrialBalanceRow({
    required this.code,
    required this.name,
    required this.type,
    required this.openingDebitCents,
    required this.openingCreditCents,
    required this.debitCents,
    required this.creditCents,
    required this.closingDebitCents,
    required this.closingCreditCents,
  });

  final String code;
  final String name;
  final String type;
  final int openingDebitCents;
  final int openingCreditCents;
  final int debitCents;
  final int creditCents;
  final int closingDebitCents;
  final int closingCreditCents;

  factory TrialBalanceRow.fromJson(Map<String, dynamic> j) => TrialBalanceRow(
    code: j['code']?.toString() ?? '',
    name: j['name']?.toString() ?? '',
    type: j['type']?.toString() ?? '',
    openingDebitCents: asInt(j['openingDebitCents']),
    openingCreditCents: asInt(j['openingCreditCents']),
    debitCents: asInt(j['debitCents']),
    creditCents: asInt(j['creditCents']),
    closingDebitCents: asInt(j['closingDebitCents']),
    closingCreditCents: asInt(j['closingCreditCents']),
  );
}

class TrialBalance {
  const TrialBalance({
    required this.from,
    required this.to,
    required this.rows,
    required this.totals,
    required this.balanced,
    required this.differenceCents,
    required this.pendingApprovals,
  });

  final String from;
  final String to;
  final List<TrialBalanceRow> rows;
  final TrialBalanceRow totals;
  final bool balanced;
  final int differenceCents;
  final int pendingApprovals;

  factory TrialBalance.fromJson(Map<String, dynamic> j) {
    final t = j['totals'] as Map<String, dynamic>? ?? const {};
    return TrialBalance(
      from: j['from']?.toString() ?? '',
      to: j['to']?.toString() ?? '',
      rows: asMapList(j['rows']).map(TrialBalanceRow.fromJson).toList(),
      totals: TrialBalanceRow.fromJson({...t, 'code': '', 'name': 'Total'}),
      balanced: asBool(j['balanced']),
      differenceCents: asInt(j['differenceCents']),
      pendingApprovals: asInt(j['pendingApprovals']),
    );
  }
}

class LedgerEntry {
  const LedgerEntry({
    required this.journalId,
    required this.number,
    required this.date,
    required this.memo,
    required this.source,
    required this.debitCents,
    required this.creditCents,
    required this.balanceCents,
  });

  final String journalId;
  final String number;
  final String date;
  final String memo;
  final String source;
  final int debitCents;
  final int creditCents;
  final int balanceCents;

  factory LedgerEntry.fromJson(Map<String, dynamic> j) => LedgerEntry(
    journalId: j['journalId']?.toString() ?? '',
    number: j['number']?.toString() ?? '',
    date: j['date']?.toString() ?? '',
    memo: j['memo']?.toString() ?? '',
    source: j['source']?.toString() ?? '',
    debitCents: asInt(j['debitCents']),
    creditCents: asInt(j['creditCents']),
    balanceCents: asInt(j['balanceCents']),
  );
}

class GeneralLedger {
  const GeneralLedger({
    required this.account,
    required this.from,
    required this.to,
    required this.openingBalanceCents,
    required this.closingBalanceCents,
    required this.totalDebitCents,
    required this.totalCreditCents,
    required this.entries,
  });

  final LedgerAccount account;
  final String from;
  final String to;
  final int openingBalanceCents;
  final int closingBalanceCents;
  final int totalDebitCents;
  final int totalCreditCents;
  final List<LedgerEntry> entries;

  factory GeneralLedger.fromJson(Map<String, dynamic> j) => GeneralLedger(
    account: LedgerAccount.fromJson(j['account'] as Map<String, dynamic>? ?? const {}),
    from: j['from']?.toString() ?? '',
    to: j['to']?.toString() ?? '',
    openingBalanceCents: asInt(j['openingBalanceCents']),
    closingBalanceCents: asInt(j['closingBalanceCents']),
    totalDebitCents: asInt(j['totalDebitCents']),
    totalCreditCents: asInt(j['totalCreditCents']),
    entries: asMapList(j['entries']).map(LedgerEntry.fromJson).toList(),
  );
}

/// Plain-English names for journal sources (owner-facing).
String journalSourceLabel(String source) => switch (source) {
  'MANUAL' => 'Manual journal',
  'SALE' => 'Sale',
  'SALE_VOID' => 'Voided sale',
  'TILL_CLOSE' => 'Till close',
  'EXPENSE' => 'Expense',
  'INCOME' => 'Other income',
  'BILL' => 'Supplier bill',
  'BILL_PAYMENT' => 'Supplier payment',
  'STOCK' => 'Stock movement',
  'OPENING_STOCK' => 'Opening stock',
  'ONLINE_ORDER' => 'Online order',
  'ORDER_PAYMENT' => 'Order payment',
  'PAYOUT' => 'Payout',
  'PLATFORM_FEE' => 'Platform fee',
  'REVERSAL' => 'Correction',
  _ => source,
};

String accountTypeLabel(String type) => switch (type) {
  'ASSET' => 'Assets',
  'LIABILITY' => 'Liabilities',
  'EQUITY' => 'Equity',
  'REVENUE' => 'Revenue',
  'EXPENSE' => 'Expenses',
  _ => type,
};

/// Parse a typed amount ("1,250.5", "₵ 20") to integer pesewas without going
/// through a double. Returns null for empty / invalid / more than 2 decimals.
int? parseCents(String input) {
  final cleaned = input.replaceAll(RegExp(r'[^0-9.]'), '');
  if (cleaned.isEmpty) return null;
  final parts = cleaned.split('.');
  if (parts.length > 2) return null;
  final whole = int.tryParse(parts[0].isEmpty ? '0' : parts[0]);
  if (whole == null) return null;
  if (parts.length == 1) return whole * 100;
  final frac = parts[1];
  if (frac.length > 2) return null;
  return whole * 100 + int.parse(frac.padRight(2, '0'));
}

/// `123456` → `"1,234.56"`; negatives in brackets, as statements show them.
String formatCents(int cents, {bool brackets = true}) {
  final neg = cents < 0;
  final abs = cents.abs();
  final whole = (abs ~/ 100).toString().replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => ',',
  );
  final s = '$whole.${(abs % 100).toString().padLeft(2, '0')}';
  if (!neg) return s;
  return brackets ? '($s)' : '-$s';
}

// ── Supplier bills (Phase 2) — `/api/vendor-invoices`, `/api/vendors` ──
// The wire format is decimal cedis; converted to pesewas once, here.

int _toCents(dynamic v) => (asDouble(v) * 100).round();

class BillSupplier {
  const BillSupplier({required this.id, required this.name, this.paymentTermDays});
  final String id;
  final String name;
  final int? paymentTermDays;

  factory BillSupplier.fromJson(Map<String, dynamic> j) => BillSupplier(
    id: j['id']?.toString() ?? '',
    name: j['name']?.toString() ?? '',
    paymentTermDays: asIntOrNull(j['paymentTermDays']),
  );
}

class BillLine {
  const BillLine({
    required this.description,
    required this.quantity,
    required this.unitPriceCents,
    required this.amountCents,
    this.categoryName,
  });
  final String description;
  final double quantity;
  final int unitPriceCents;
  final int amountCents;
  final String? categoryName;

  factory BillLine.fromJson(Map<String, dynamic> j) => BillLine(
    description: j['description']?.toString() ?? '',
    quantity: asDouble(j['quantity']),
    unitPriceCents: _toCents(j['unitPrice']),
    amountCents: _toCents(j['amount']),
    categoryName: (j['category'] as Map<String, dynamic>?)?['name']?.toString(),
  );
}

class BillPayment {
  const BillPayment({
    required this.amountCents,
    required this.method,
    required this.date,
    this.reference,
    this.paidBy,
  });
  final int amountCents;
  final String method;
  final DateTime date;
  final String? reference;
  final String? paidBy;

  factory BillPayment.fromJson(Map<String, dynamic> j) => BillPayment(
    amountCents: _toCents(j['amount']),
    method: j['paymentMethod']?.toString() ?? 'CASH',
    date: asDate(j['paymentDate']),
    reference: asStringOrNull(j['reference']),
    paidBy: (j['paidBy'] as Map<String, dynamic>?)?['name']?.toString(),
  );
}

class SupplierBill {
  const SupplierBill({
    required this.id,
    required this.supplierName,
    required this.invoiceNumber,
    required this.invoiceDate,
    required this.dueDate,
    required this.subtotalCents,
    required this.taxCents,
    required this.totalCents,
    required this.paidCents,
    required this.balanceCents,
    required this.status,
    required this.lines,
    required this.payments,
    this.notes,
  });

  final String id;
  final String supplierName;
  final String invoiceNumber;
  final DateTime invoiceDate;
  final DateTime dueDate;
  final int subtotalCents;
  final int taxCents;
  final int totalCents;
  final int paidCents;
  final int balanceCents;

  /// PENDING | PARTIALLY_PAID | PAID | CANCELLED
  final String status;
  final List<BillLine> lines;
  final List<BillPayment> payments;
  final String? notes;

  bool get isOpen => balanceCents > 0 && status != 'CANCELLED';
  bool isOverdue(DateTime now) =>
      isOpen && dueDate.isBefore(DateTime(now.year, now.month, now.day));

  factory SupplierBill.fromJson(Map<String, dynamic> j) => SupplierBill(
    id: j['id']?.toString() ?? '',
    supplierName: (j['vendor'] as Map<String, dynamic>?)?['name']?.toString() ?? '',
    invoiceNumber: j['invoiceNumber']?.toString() ?? '',
    invoiceDate: asDate(j['invoiceDate']),
    dueDate: asDate(j['dueDate']),
    subtotalCents: _toCents(j['subtotal']),
    taxCents: _toCents(j['taxAmount']),
    totalCents: _toCents(j['totalAmount']),
    paidCents: _toCents(j['amountPaid']),
    balanceCents: _toCents(j['balanceDue']),
    status: j['status']?.toString() ?? 'PENDING',
    lines: asMapList(j['items']).map(BillLine.fromJson).toList(),
    payments: asMapList(j['payments']).map(BillPayment.fromJson).toList(),
    notes: asStringOrNull(j['notes']),
  );
}

class SupplierAging {
  const SupplierAging({
    required this.currentCents,
    required this.over30Cents,
    required this.over60Cents,
    required this.over90Cents,
    required this.totalCents,
    required this.openBills,
  });
  final int currentCents;
  final int over30Cents;
  final int over60Cents;
  final int over90Cents;
  final int totalCents;
  final int openBills;

  int get overdueCents => totalCents - currentCents;

  factory SupplierAging.fromJson(Map<String, dynamic> j) {
    int amt(String k) => _toCents((j[k] as Map<String, dynamic>?)?['amount']);
    return SupplierAging(
      currentCents: amt('current'),
      over30Cents: amt('over30'),
      over60Cents: amt('over60'),
      over90Cents: amt('over90'),
      totalCents: amt('total'),
      openBills: asInt((j['total'] as Map<String, dynamic>?)?['count']),
    );
  }
}

// ── Stock in the books (Phase 2b) — `/api/accounting/stock` ──

class StockValueRow {
  const StockValueRow({
    required this.productId,
    required this.name,
    required this.qty,
    required this.valueCents,
    this.averageCostCents,
    this.catalogCostCents,
    this.tillQty,
  });
  final String productId;
  final String name;
  final num qty;
  final int valueCents;
  final int? averageCostCents;
  final int? catalogCostCents;
  final num? tillQty;

  /// The books and the till disagree on how many there are.
  bool get drifted => tillQty != null && tillQty != qty;

  factory StockValueRow.fromJson(Map<String, dynamic> j) => StockValueRow(
    productId: j['productId']?.toString() ?? '',
    name: j['name']?.toString() ?? '',
    qty: (j['qty'] as num?) ?? 0,
    valueCents: asInt(j['valueCents']),
    averageCostCents: asIntOrNull(j['averageCostCents']),
    catalogCostCents: asIntOrNull(j['catalogCostCents']),
    tillQty: j['tillQty'] as num?,
  );
}

class StockValueReport {
  const StockValueReport({
    required this.perpetual,
    required this.startedAt,
    required this.rows,
    required this.totalValueCents,
    required this.inventoryAccountCents,
  });
  final bool perpetual;
  final DateTime? startedAt;
  final List<StockValueRow> rows;
  final int totalValueCents;
  final int inventoryAccountCents;

  factory StockValueReport.fromJson(Map<String, dynamic> j) => StockValueReport(
    perpetual: j['inventoryMode'] == 'PERPETUAL',
    startedAt: asDateOrNull(j['inventoryStartAt']),
    rows: asMapList(j['rows']).map(StockValueRow.fromJson).toList(),
    totalValueCents: asInt(j['totalValueCents']),
    inventoryAccountCents: asInt(j['inventoryAccountCents']),
  );
}
