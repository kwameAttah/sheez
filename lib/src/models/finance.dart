import '../core/utils/json_utils.dart';
import 'enums.dart';

class FinanceCategory {
  const FinanceCategory({
    required this.id,
    required this.name,
    required this.type,
    required this.isActive,
    this.code,
  });

  final String id;
  final String name;
  final TransactionType type;
  final bool isActive;
  final String? code;

  factory FinanceCategory.fromJson(Map<String, dynamic> json) => FinanceCategory(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        type: TransactionType.fromWire(json['type'] as String?),
        isActive: asBool(json['isActive'], true),
        code: asStringOrNull(json['code']),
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
    this.categoryName,
    this.vendorName,
  });

  final String id;
  final String transactionNumber;
  final TransactionType type;
  final double amount;
  final String description;
  final DateTime transactionDate;
  final String? categoryName;
  final String? vendorName;

  factory FinanceTransaction.fromJson(Map<String, dynamic> json) =>
      FinanceTransaction(
        id: json['id'].toString(),
        transactionNumber: (json['transactionNumber'] ?? '').toString(),
        type: TransactionType.fromWire(json['type'] as String?),
        amount: asDouble(json['amount']),
        description: (json['description'] ?? '').toString(),
        transactionDate: asDate(json['transactionDate']),
        categoryName:
            (json['category'] as Map<String, dynamic>?)?['name']?.toString(),
        vendorName: (json['vendor'] as Map<String, dynamic>?)?['name']?.toString(),
      );
}

class TransactionSummary {
  const TransactionSummary({
    required this.totalIncome,
    required this.totalExpense,
    required this.netAmount,
  });

  final double totalIncome;
  final double totalExpense;
  final double netAmount;

  factory TransactionSummary.fromJson(Map<String, dynamic> json) =>
      TransactionSummary(
        totalIncome: asDouble(json['totalIncome']),
        totalExpense: asDouble(json['totalExpense']),
        netAmount: asDouble(json['netAmount']),
      );
}

class DailyCashRecord {
  const DailyCashRecord({
    required this.id,
    required this.recordDate,
    required this.openingCash,
    required this.totalCashSales,
    required this.expectedCash,
    required this.status,
    this.actualCash,
    this.variance,
  });

  final String id;
  final DateTime recordDate;
  final double openingCash;
  final double totalCashSales;
  final double expectedCash;
  final ReconciliationStatus status;
  final double? actualCash;
  final double? variance;

  factory DailyCashRecord.fromJson(Map<String, dynamic> json) => DailyCashRecord(
        id: json['id'].toString(),
        recordDate: asDate(json['recordDate']),
        openingCash: asDouble(json['openingCash']),
        totalCashSales: asDouble(json['totalCashSales']),
        expectedCash: asDouble(json['expectedCash']),
        status: ReconciliationStatus.fromWire(json['status'] as String?),
        actualCash: asDoubleOrNull(json['actualCash']),
        variance: asDoubleOrNull(json['variance']),
      );
}

class BudgetVsActual {
  const BudgetVsActual({
    required this.categoryName,
    required this.budgetAmount,
    required this.actualAmount,
    required this.variance,
    required this.variancePercent,
    required this.status,
  });

  final String categoryName;
  final double budgetAmount;
  final double actualAmount;
  final double variance;
  final double variancePercent;
  final String status; // UNDER | OVER | ON_TARGET

  factory BudgetVsActual.fromJson(Map<String, dynamic> json) => BudgetVsActual(
        categoryName: (json['categoryName'] ?? '').toString(),
        budgetAmount: asDouble(json['budgetAmount']),
        actualAmount: asDouble(json['actualAmount']),
        variance: asDouble(json['variance']),
        variancePercent: asDouble(json['variancePercent']),
        status: (json['status'] ?? 'ON_TARGET').toString(),
      );
}

class Vendor {
  const Vendor({
    required this.id,
    required this.name,
    required this.isActive,
    required this.outstandingBalance,
    this.contactPerson,
    this.phone,
    this.email,
  });

  final String id;
  final String name;
  final bool isActive;
  final double outstandingBalance;
  final String? contactPerson;
  final String? phone;
  final String? email;

  factory Vendor.fromJson(Map<String, dynamic> json) => Vendor(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        isActive: asBool(json['isActive'], true),
        outstandingBalance: asDouble(json['outstandingBalance']),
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
        total: asDouble(json['total']),
        amountPaid: asDouble(json['amountPaid']),
        balance: asDouble(json['balance']),
        status: InvoiceStatus.fromWire(json['status'] as String?),
        dueDate: asDate(json['dueDate']),
        vendorName: (json['vendor'] as Map<String, dynamic>?)?['name']?.toString(),
      );
}
