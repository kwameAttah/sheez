// Models for the tenant subscription page — data from this app's own server
// (`GET /api/subscription`), which replaced the external hirobase portal.

DateTime? _date(dynamic v) =>
    v == null ? null : DateTime.tryParse(v.toString());

double _double(dynamic v) {
  if (v is num) return v.toDouble();
  return double.tryParse(v?.toString() ?? '') ?? 0;
}

int _int(dynamic v, int fallback) {
  if (v is num) return v.toInt();
  return int.tryParse(v?.toString() ?? '') ?? fallback;
}

/// The whole `GET /api/subscription` payload: entitlement status + dates, the
/// SYSTEM_ADMIN-configured warn/grace enforcement state, renewal prices, and
/// the payment history. The derived flags (warningActive/inGrace/blocked) are
/// computed SERVER-side from the same data the enforcement middleware uses, so
/// what this model shows and what the server blocks can never disagree.
class SubscriptionSummary {
  SubscriptionSummary({
    required this.status,
    required this.mode,
    this.billingMode = 'CENTRAL',
    this.branchId,
    this.branchName,
    required this.configured,
    this.planName,
    required this.billingCycle,
    this.trialEndsAt,
    this.currentPeriodStart,
    this.currentPeriodEnd,
    this.expiresAt,
    this.graceEndsAt,
    this.daysLeft,
    required this.warnDays,
    required this.graceDays,
    this.warnMessage,
    required this.warningActive,
    required this.inGrace,
    required this.blocked,
    required this.minMonths,
    this.monthlyPrice,
    this.minTermPrice,
    required this.canPay,
    required this.testMode,
    required this.payments,
  });

  /// Tenant status enum string (TRIAL | ACTIVE | ...).
  final String status;

  /// TRIAL | SUBSCRIPTION — which kind of entitlement the expiry tracks.
  final String mode;

  /// CENTRAL | PER_BRANCH — whether this summary covers the whole store or one branch.
  final String billingMode;

  /// The branch this summary is for (PER_BRANCH only; null for CENTRAL).
  final String? branchId;
  final String? branchName;

  bool get perBranch => billingMode == 'PER_BRANCH';

  /// False until a SYSTEM_ADMIN saves the Subscription tab for this store —
  /// enforcement and warnings are off while unconfigured.
  final bool configured;

  final String? planName;
  final String billingCycle; // MONTHLY | ANNUAL
  final DateTime? trialEndsAt;
  final DateTime? currentPeriodStart;
  final DateTime? currentPeriodEnd;

  /// When the current entitlement runs out (trial end or period end).
  final DateTime? expiresAt;

  /// When the grace window closes and the server starts blocking.
  final DateTime? graceEndsAt;

  /// Whole days to expiry; negative once expired; null when unconfigured.
  final int? daysLeft;

  final int warnDays;
  final int graceDays;

  /// SYSTEM_ADMIN-configured banner text (null = use the built-in default).
  final String? warnMessage;

  final bool warningActive;
  final bool inGrace;
  final bool blocked;

  /// Smallest purchasable renewal, in months (admin-configured; default 1).
  final int minMonths;

  /// Per-month rate in GHS (seeds the admin editor). Null = unset.
  final double? monthlyPrice;

  /// What the tenant actually pays to renew = monthly × minMonths, in GHS.
  final double? minTermPrice;

  /// Gateway ready + a monthly price configured.
  final bool canPay;

  /// The central gateway holds Paystack TEST keys — label payments clearly.
  final bool testMode;

  final List<SubscriptionPayment> payments;

  bool get isTrial => mode == 'TRIAL';

  /// Anything worth a banner: inside the warn window, in grace, or blocked.
  bool get needsAttention => warningActive || inGrace || blocked;

  /// Banner text: the admin-configured message when set, else a phase default.
  String get bannerMessage {
    final custom = warnMessage?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    if (blocked) {
      return 'Access is paused — renew your subscription to continue.';
    }
    if (inGrace) {
      return isTrial
          ? 'Your trial has ended — subscribe now to keep access.'
          : 'Your subscription has expired — renew now to keep access.';
    }
    return isTrial
        ? 'Your trial ends soon — subscribe to keep your account active.'
        : 'Your subscription ends soon — renew to keep your account active.';
  }

  factory SubscriptionSummary.fromJson(Map<String, dynamic> j) {
    final prices = (j['prices'] as Map<String, dynamic>?) ?? const {};
    return SubscriptionSummary(
      status: (j['status'] ?? 'unknown').toString(),
      mode: (j['mode'] ?? 'SUBSCRIPTION').toString(),
      billingMode: (j['billingMode'] ?? 'CENTRAL').toString(),
      branchId: j['branchId']?.toString(),
      branchName: j['branchName']?.toString(),
      configured: j['configured'] == true,
      planName: j['planName']?.toString(),
      billingCycle: (j['billingCycle'] ?? 'MONTHLY').toString(),
      trialEndsAt: _date(j['trialEndsAt']),
      currentPeriodStart: _date(j['currentPeriodStart']),
      currentPeriodEnd: _date(j['currentPeriodEnd']),
      expiresAt: _date(j['expiresAt']),
      graceEndsAt: _date(j['graceEndsAt']),
      daysLeft: j['daysLeft'] == null ? null : _int(j['daysLeft'], 0),
      warnDays: _int(j['warnDays'], 7),
      graceDays: _int(j['graceDays'], 7),
      warnMessage: j['warnMessage']?.toString(),
      warningActive: j['warningActive'] == true,
      inGrace: j['inGrace'] == true,
      blocked: j['blocked'] == true,
      minMonths: _int(j['minMonths'], 1),
      monthlyPrice: prices['monthly'] == null ? null : _double(prices['monthly']),
      minTermPrice: prices['minTerm'] == null ? null : _double(prices['minTerm']),
      canPay: j['canPay'] == true,
      testMode: j['testMode'] == true,
      payments: ((j['payments'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(SubscriptionPayment.fromJson)
          .toList(),
    );
  }
}

/// One successful renewal payment (the page's payment history).
class SubscriptionPayment {
  SubscriptionPayment({
    required this.id,
    required this.amount,
    required this.currency,
    required this.billingCycle,
    required this.reference,
    this.paidAt,
    this.periodEnd,
    required this.description,
    required this.isTest,
  });

  final String id;
  final double amount;
  final String currency;
  final String billingCycle;
  final String reference;
  final DateTime? paidAt;
  final DateTime? periodEnd;
  final String description;
  final bool isTest;

  factory SubscriptionPayment.fromJson(Map<String, dynamic> j) =>
      SubscriptionPayment(
        id: j['id'].toString(),
        amount: _double(j['amount']),
        currency: (j['currency'] ?? 'GHS').toString(),
        billingCycle: (j['billingCycle'] ?? 'MONTHLY').toString(),
        reference: (j['reference'] ?? '').toString(),
        paidAt: _date(j['paidAt']),
        periodEnd: _date(j['periodEnd']),
        description: (j['description'] ?? '').toString(),
        isTest: j['isTest'] == true,
      );
}

class PaystackInit {
  PaystackInit({
    required this.authorizationUrl,
    required this.reference,
    this.testMode = false,
  });

  final String authorizationUrl;
  final String reference;
  final bool testMode;

  factory PaystackInit.fromJson(Map<String, dynamic> j) => PaystackInit(
        authorizationUrl: (j['authorizationUrl'] ?? '').toString(),
        reference: (j['reference'] ?? '').toString(),
        testMode: j['testMode'] == true,
      );
}
