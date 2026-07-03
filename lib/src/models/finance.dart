import '../core/utils/json_utils.dart';
import 'enums.dart';

class FinanceCategory {
  const FinanceCategory({
    required this.id,
    required this.name,
    required this.type,
    required this.isActive,
    this.parentCategory,
    this.description,
    this.sortOrder = 0,
    this.transactionCount = 0,
  });

  final String id;
  final String name;
  final TransactionType type;
  final bool isActive;

  /// Server-side `ExpenseCategory` enum key (e.g. `FOOD_PURCHASES`) used to
  /// group expense categories — NOT a reference to another category document.
  final String? parentCategory;
  final String? description;
  final int sortOrder;

  /// How many transactions reference this category (from `_count.transactions`;
  /// drives the delete-vs-deactivate messaging).
  final int transactionCount;

  factory FinanceCategory.fromJson(Map<String, dynamic> json) => FinanceCategory(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        type: TransactionType.fromWire(json['type'] as String?),
        isActive: asBool(json['isActive'], true),
        parentCategory: asStringOrNull(json['parentCategory']),
        description: asStringOrNull(json['description']),
        sortOrder: asInt(json['sortOrder']),
        transactionCount:
            asInt((json['_count'] as Map<String, dynamic>?)?['transactions']),
      );
}

class FinanceTransaction {
  const FinanceTransaction({
    required this.id,
    required this.transactionNumber,
    required this.type,
    required this.amount,
    required this.description,
    required this.transactionDate,
    required this.paymentMethod,
    required this.isPaid,
    this.categoryId,
    this.categoryName,
    this.notes,
    this.vendor,
    this.invoiceNumber,
  });

  final String id;
  final String transactionNumber;
  final TransactionType type;
  final double amount;
  final String description;
  final DateTime transactionDate;
  final PaymentMethod paymentMethod;
  final bool isPaid;
  final String? categoryId;
  final String? categoryName;
  final String? notes;

  /// Free-text vendor name — the server stores a plain string, not a vendor
  /// document reference.
  final String? vendor;
  final String? invoiceNumber;

  factory FinanceTransaction.fromJson(Map<String, dynamic> json) {
    final category = json['category'] as Map<String, dynamic>?;
    return FinanceTransaction(
      id: json['id'].toString(),
      transactionNumber: (json['transactionNumber'] ?? '').toString(),
      type: TransactionType.fromWire(json['type'] as String?),
      amount: asDouble(json['amount']),
      description: (json['description'] ?? '').toString(),
      transactionDate: asDate(json['transactionDate']),
      paymentMethod: PaymentMethod.fromWire(json['paymentMethod'] as String?),
      isPaid: asBool(json['isPaid'], true),
      categoryId: asStringOrNull(json['categoryId']) ?? category?['id']?.toString(),
      categoryName: category?['name']?.toString(),
      notes: asStringOrNull(json['notes']),
      vendor: asStringOrNull(json['vendor']),
      invoiceNumber: asStringOrNull(json['invoiceNumber']),
    );
  }
}

/// One category's slice of [TransactionSummary.byCategory].
class CategorySummary {
  const CategorySummary({
    required this.categoryId,
    required this.categoryName,
    required this.type,
    required this.total,
    required this.count,
  });

  final String categoryId;
  final String categoryName;
  final TransactionType type;
  final double total;
  final int count;

  factory CategorySummary.fromJson(Map<String, dynamic> json) => CategorySummary(
        categoryId: (json['categoryId'] ?? '').toString(),
        categoryName: (json['categoryName'] ?? '').toString(),
        type: TransactionType.fromWire(json['type'] as String?),
        total: asDouble(json['total']),
        count: asInt(json['count']),
      );
}

class TransactionSummary {
  const TransactionSummary({
    required this.totalIncome,
    required this.incomeCount,
    required this.totalExpenses,
    required this.expensesCount,
    required this.netAmount,
    this.byCategory = const [],
  });

  final double totalIncome;
  final int incomeCount;

  /// NOTE: the server key is plural (`totalExpenses`).
  final double totalExpenses;
  final int expensesCount;
  final double netAmount;
  final List<CategorySummary> byCategory;

  factory TransactionSummary.fromJson(Map<String, dynamic> json) =>
      TransactionSummary(
        totalIncome: asDouble(json['totalIncome']),
        incomeCount: asInt(json['incomeCount']),
        totalExpenses: asDouble(json['totalExpenses']),
        expensesCount: asInt(json['expensesCount']),
        netAmount: asDouble(json['netAmount']),
        byCategory:
            asMapList(json['byCategory']).map(CategorySummary.fromJson).toList(),
      );
}

class DailyCashRecord {
  const DailyCashRecord({
    required this.id,
    required this.recordDate,
    required this.openingCash,
    required this.posSales,
    required this.deliverySales,
    required this.totalIncome,
    required this.totalExpenses,
    required this.expectedCash,
    required this.status,
    this.actualCash,
    this.variance,
    this.notes,
    this.reconciledByName,
    this.reconciledAt,
  });

  final String id;
  final DateTime recordDate;
  final double openingCash;

  /// Cash POS sales for the day (completed, non-voided, CASH).
  final double posSales;

  /// Cash delivery-order sales (excluding orders already settled into a sale).
  final double deliverySales;

  /// Cash in: [posSales] + [deliverySales].
  final double totalIncome;

  /// Cash out: paid CASH expense transactions for the day.
  final double totalExpenses;
  final double expectedCash;
  final ReconciliationStatus status;
  final double? actualCash;
  final double? variance;
  final String? notes;
  final String? reconciledByName;
  final DateTime? reconciledAt;

  factory DailyCashRecord.fromJson(Map<String, dynamic> json) => DailyCashRecord(
        id: json['id'].toString(),
        recordDate: asDate(json['recordDate']),
        openingCash: asDouble(json['openingCash']),
        posSales: asDouble(json['posSales']),
        deliverySales: asDouble(json['deliverySales']),
        totalIncome: asDouble(json['totalIncome']),
        totalExpenses: asDouble(json['totalExpenses']),
        expectedCash: asDouble(json['expectedCash']),
        status: ReconciliationStatus.fromWire(json['status'] as String?),
        actualCash: asDoubleOrNull(json['actualCash']),
        variance: asDoubleOrNull(json['variance']),
        notes: asStringOrNull(json['notes']),
        reconciledByName:
            (json['reconciledBy'] as Map<String, dynamic>?)?['name']?.toString(),
        reconciledAt: asDateOrNull(json['reconciledAt']),
      );
}

/// One category budget (this app always creates calendar-month periods).
class Budget {
  const Budget({
    required this.id,
    required this.categoryId,
    required this.categoryName,
    required this.budgetAmount,
    required this.actualAmount,
    required this.variance,
    required this.variancePercent,
    required this.periodStart,
    required this.periodEnd,
    this.notes,
  });

  final String id;
  final String categoryId;
  final String categoryName;
  final double budgetAmount;
  final double actualAmount;

  /// Budget minus actual (negative when overspent).
  final double variance;
  final double variancePercent;
  final DateTime periodStart;
  final DateTime periodEnd;
  final String? notes;

  /// The server sends no UNDER/OVER status — derive it client-side.
  bool get isOver => actualAmount > budgetAmount;

  factory Budget.fromJson(Map<String, dynamic> json) => Budget(
        id: json['id'].toString(),
        categoryId: (json['categoryId'] ?? '').toString(),
        categoryName:
            (json['category'] as Map<String, dynamic>?)?['name']?.toString() ?? '',
        budgetAmount: asDouble(json['budgetAmount']),
        actualAmount: asDouble(json['actualAmount']),
        variance: asDouble(json['variance']),
        variancePercent: asDouble(json['variancePercent']),
        periodStart: asDate(json['periodStart']),
        periodEnd: asDate(json['periodEnd']),
        notes: asStringOrNull(json['notes']),
      );
}

/// `GET /budgets/vs-actual` response — the server returns `{ budgets, totals }`.
class BudgetVsActualResult {
  const BudgetVsActualResult({
    required this.budgets,
    required this.totalBudget,
    required this.totalActual,
    required this.totalVariance,
  });

  final List<Budget> budgets;
  final double totalBudget;
  final double totalActual;
  final double totalVariance;

  factory BudgetVsActualResult.fromJson(Map<String, dynamic> json) {
    final totals = json['totals'] as Map<String, dynamic>? ?? const {};
    return BudgetVsActualResult(
      budgets: asMapList(json['budgets']).map(Budget.fromJson).toList(),
      totalBudget: asDouble(totals['totalBudget']),
      totalActual: asDouble(totals['totalActual']),
      totalVariance: asDouble(totals['variance']),
    );
  }
}

class Vendor {
  const Vendor({
    required this.id,
    required this.name,
    required this.isActive,
    required this.invoiceCount,
    this.contactPerson,
    this.phone,
    this.email,
  });

  final String id;
  final String name;
  final bool isActive;

  /// From `_count.invoices` — the vendor DTO carries no balance figure
  /// (outstanding amounts live on the individual invoices).
  final int invoiceCount;
  final String? contactPerson;
  final String? phone;
  final String? email;

  factory Vendor.fromJson(Map<String, dynamic> json) => Vendor(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        isActive: asBool(json['isActive'], true),
        invoiceCount:
            asInt((json['_count'] as Map<String, dynamic>?)?['invoices']),
        contactPerson: asStringOrNull(json['contactPerson']),
        phone: asStringOrNull(json['phone']),
        email: asStringOrNull(json['email']),
      );
}

class VendorInvoice {
  const VendorInvoice({
    required this.id,
    required this.invoiceNumber,
    required this.total,
    required this.amountPaid,
    required this.balance,
    required this.status,
    required this.dueDate,
    this.vendorName,
  });

  final String id;
  final String invoiceNumber;
  final double total;
  final double amountPaid;
  final double balance;
  final InvoiceStatus status;
  final DateTime dueDate;
  final String? vendorName;

  factory VendorInvoice.fromJson(Map<String, dynamic> json) => VendorInvoice(
        id: json['id'].toString(),
        invoiceNumber: (json['invoiceNumber'] ?? '').toString(),
        // Wire names are totalAmount/balanceDue (vendor-invoice DTO).
        total: asDouble(json['totalAmount']),
        amountPaid: asDouble(json['amountPaid']),
        balance: asDouble(json['balanceDue']),
        status: InvoiceStatus.fromWire(json['status'] as String?),
        dueDate: asDate(json['dueDate']),
        vendorName: (json['vendor'] as Map<String, dynamic>?)?['name']?.toString(),
      );
}
