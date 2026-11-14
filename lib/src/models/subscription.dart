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

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// "15 Dec" — the day an extension runs to, as the banner says it. Billing
/// dates are UTC days (Ghana is UTC), so read them as UTC.
String _shortDay(DateTime d) {
  final u = d.toUtc();
  return '${u.day} ${_months[u.month - 1]}';
}

/// More time to pay, agreed by platform staff (an extension ON CREDIT). The
/// store keeps working until [until] but has NOT paid: [owedFrom] is when the
/// unpaid time began. [note], [grantedAt] and [grantedBy] reach the console
/// only — the store's own page never receives them.
class SubscriptionExtension {
  SubscriptionExtension({
    required this.until,
    required this.owedFrom,
    required this.active,
    this.note,
    this.grantedAt,
    this.grantedBy,
  });

  final DateTime until;
  final DateTime owedFrom;

  /// Still holding the block off (false once it has run out).
  final bool active;
  final String? note;
  final DateTime? grantedAt;
  final String? grantedBy;

  static SubscriptionExtension? fromJson(dynamic j) {
    if (j is! Map<String, dynamic>) return null;
    final until = _date(j['until']);
    final owedFrom = _date(j['owedFrom']);
    if (until == null || owedFrom == null) return null;
    return SubscriptionExtension(
      until: until,
      owedFrom: owedFrom,
      active: j['active'] == true,
      note: j['note']?.toString(),
      grantedAt: _date(j['grantedAt']),
      grantedBy: j['grantedBy']?.toString(),
    );
  }
}

/// What a store on an extension owes right now: whole months from [since] to
/// past today, at its monthly price ([amount] is null when no price is set).
class SubscriptionOwing {
  SubscriptionOwing({required this.since, required this.months, this.amount});

  final DateTime since;
  final int months;
  final double? amount;

  static SubscriptionOwing? fromJson(dynamic j) {
    if (j is! Map<String, dynamic>) return null;
    final since = _date(j['since']);
    if (since == null) return null;
    return SubscriptionOwing(
      since: since,
      months: _int(j['months'], 1),
      amount: j['amount'] == null ? null : _double(j['amount']),
    );
  }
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
    int? renewMonths,
    this.monthlyPrice,
    this.minTermPrice,
    double? renewPrice,
    this.extension,
    this.owing,
    required this.canPay,
    required this.testMode,
    required this.payments,
  })  : renewMonths = renewMonths ?? minMonths,
        renewPrice = renewPrice ?? minTermPrice;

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

  /// What the store's own checkout buys and charges RIGHT NOW: the minimum
  /// term, or — on an extension that already owes more — enough months to
  /// clear it. Falls back to the minimum term against an older server.
  final int renewMonths;
  final double? renewPrice;

  /// More time to pay, agreed by staff. Null when there is none.
  final SubscriptionExtension? extension;

  /// What is owed while on an extension; null when nothing is owed yet.
  final SubscriptionOwing? owing;

  /// An extension is holding the block off right now.
  bool get onExtension => extension?.active == true;

  /// Gateway ready + a monthly price configured.
  final bool canPay;

  /// The central gateway holds Paystack TEST keys — label payments clearly.
  final bool testMode;

  final List<SubscriptionPayment> payments;

  bool get isTrial => mode == 'TRIAL';

  /// Anything worth a banner: inside the warn window, in grace, or blocked.
  bool get needsAttention => warningActive || inGrace || blocked;

  /// Banner text: the admin-configured message when set, else a phase default.
  ///
  /// One exception: while the store is on an extension and past its paid-up
  /// date, the extension's own message wins. It is the more specific, more
  /// recent decision, and a generic warn message configured months ago must
  /// not hide "you have not paid".
  String get bannerMessage {
    if (onExtension && inGrace) {
      final until = graceEndsAt ?? extension!.until;
      return 'Payment outstanding — your access has been extended to '
          '${_shortDay(until)}. Pay now to keep it.';
    }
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
      renewMonths:
          j['renewMonths'] == null ? null : _int(j['renewMonths'], 1),
      monthlyPrice: prices['monthly'] == null ? null : _double(prices['monthly']),
      minTermPrice: prices['minTerm'] == null ? null : _double(prices['minTerm']),
      renewPrice: prices['renew'] == null ? null : _double(prices['renew']),
      extension: SubscriptionExtension.fromJson(j['extension']),
      owing: SubscriptionOwing.fromJson(j['owing']),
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
