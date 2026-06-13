// Models for the tenant subscription page (data from the hirobase-admin portal
// `/api/v1/tenant/subscription`).

DateTime? _date(dynamic v) =>
    v == null ? null : DateTime.tryParse(v.toString());

double _double(dynamic v) {
  if (v is num) return v.toDouble();
  return double.tryParse(v?.toString() ?? '') ?? 0;
}

class SubscriptionSummary {
  SubscriptionSummary({
    required this.subscription,
    required this.invoices,
    required this.plans,
  });

  final TenantSubscription subscription;
  final List<TenantInvoice> invoices;
  final List<SubPlanOption> plans;

  List<TenantInvoice> get outstandingInvoices =>
      invoices.where((i) => i.isOutstanding).toList();

  factory SubscriptionSummary.fromJson(Map<String, dynamic> j) =>
      SubscriptionSummary(
        subscription: TenantSubscription.fromJson(
          (j['subscription'] as Map<String, dynamic>?) ?? const {},
        ),
        invoices: ((j['invoices'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(TenantInvoice.fromJson)
            .toList(),
        plans: ((j['plans'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(SubPlanOption.fromJson)
            .toList(),
      );
}

class TenantSubscription {
  TenantSubscription({
    required this.status,
    this.subscriptionStatus,
    this.plan,
    this.planId,
    this.billingCycle,
    this.trialStart,
    this.trialEndsAt,
    this.currentPeriodStart,
    this.currentPeriodEnd,
    this.needsRenewal = false,
    this.trialEndingSoon = false,
    this.paystackStatus,
    this.nextPaymentDate,
  });

  final String status; // active | trial | suspended | ...
  final String? subscriptionStatus; // ACTIVE | PAST_DUE | CANCELLED | EXPIRED
  final String? plan;
  final String? planId;
  final String? billingCycle; // MONTHLY | ANNUAL
  final DateTime? trialStart;
  final DateTime? trialEndsAt;
  final DateTime? currentPeriodStart;
  final DateTime? currentPeriodEnd;
  final bool needsRenewal;
  final bool trialEndingSoon;
  final String? paystackStatus;
  final DateTime? nextPaymentDate;

  bool get isTrial => status == 'trial';
  bool get isActive => status == 'active';

  factory TenantSubscription.fromJson(Map<String, dynamic> j) =>
      TenantSubscription(
        status: (j['status'] ?? 'unknown').toString(),
        subscriptionStatus: j['subscriptionStatus']?.toString(),
        plan: j['plan']?.toString(),
        planId: j['planId']?.toString(),
        billingCycle: j['billingCycle']?.toString(),
        trialStart: _date(j['trialStart']),
        trialEndsAt: _date(j['trialEndsAt']),
        currentPeriodStart: _date(j['currentPeriodStart']),
        currentPeriodEnd: _date(j['currentPeriodEnd']),
        needsRenewal: j['needsRenewal'] == true,
        trialEndingSoon: j['trialEndingSoon'] == true,
        paystackStatus: j['paystackStatus']?.toString(),
        nextPaymentDate: _date(j['nextPaymentDate']),
      );
}

class TenantInvoice {
  TenantInvoice({
    required this.id,
    required this.invoiceNumber,
    required this.status,
    required this.total,
    required this.amountPaid,
    required this.balance,
    required this.currency,
    required this.issueDate,
    required this.dueDate,
    required this.isOverdue,
    this.receiptNumber,
    this.planName,
    this.periodLabel,
  });

  final String id;
  final String invoiceNumber;
  final String status; // draft | issued | paid | void
  final double total;
  final double amountPaid;
  final double balance;
  final String currency;
  final String issueDate;
  final String dueDate;
  final bool isOverdue;
  final String? receiptNumber;
  final String? planName;
  final String? periodLabel;

  bool get isOutstanding =>
      status != 'paid' && status != 'void' && balance > 0;

  factory TenantInvoice.fromJson(Map<String, dynamic> j) => TenantInvoice(
        id: j['id'].toString(),
        invoiceNumber: (j['invoiceNumber'] ?? '').toString(),
        status: (j['status'] ?? 'draft').toString(),
        total: _double(j['total']),
        amountPaid: _double(j['amountPaid']),
        balance: _double(j['balance']),
        currency: (j['currency'] ?? 'GHS').toString(),
        issueDate: (j['issueDate'] ?? '').toString(),
        dueDate: (j['dueDate'] ?? '').toString(),
        isOverdue: j['isOverdue'] == true,
        receiptNumber: j['receiptNumber']?.toString(),
        planName: j['planName']?.toString(),
        periodLabel: j['periodLabel']?.toString(),
      );
}

class SubPlanOption {
  SubPlanOption({
    required this.id,
    required this.name,
    this.priceMonthly,
    this.priceAnnual,
    this.isActive = true,
  });

  final String id;
  final String name;
  final double? priceMonthly;
  final double? priceAnnual;
  final bool isActive;

  factory SubPlanOption.fromJson(Map<String, dynamic> j) => SubPlanOption(
        id: j['id'].toString(),
        name: (j['name'] ?? 'Plan').toString(),
        priceMonthly:
            j['priceMonthly'] == null ? null : _double(j['priceMonthly']),
        priceAnnual:
            j['priceAnnual'] == null ? null : _double(j['priceAnnual']),
        isActive: j['isActive'] != false,
      );
}

class PaystackInit {
  PaystackInit({required this.authorizationUrl, required this.reference});

  final String authorizationUrl;
  final String reference;

  factory PaystackInit.fromJson(Map<String, dynamic> j) => PaystackInit(
        authorizationUrl: (j['authorizationUrl'] ?? '').toString(),
        reference: (j['reference'] ?? '').toString(),
      );
}
