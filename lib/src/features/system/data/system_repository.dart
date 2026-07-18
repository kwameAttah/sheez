import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';
import '../../../models/provider_test_result.dart';
import '../../../models/subscription.dart';

/// One platform feature as seen by the System console: the catalog entry plus
/// this tenant's resolved state. `id` is the catalog doc id (what the toggle
/// endpoint takes); `key` is the wire flag name the app's providers consume.
class ManagedFeatureFlag {
  const ManagedFeatureFlag({
    required this.id,
    required this.key,
    required this.name,
    required this.group,
    required this.isDefault,
    required this.enabled,
    required this.hasOverride,
    this.description,
  });

  final String id;
  final String key;
  final String name;
  final String group;
  final bool isDefault;
  final bool enabled;
  final bool hasOverride;
  final String? description;

  factory ManagedFeatureFlag.fromJson(Map<String, dynamic> json) =>
      ManagedFeatureFlag(
        id: (json['id'] ?? '').toString(),
        key: (json['key'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        group: (json['group'] ?? 'OTHER').toString(),
        isDefault: json['isDefault'] == true,
        enabled: json['enabled'] == true,
        hasOverride: json['hasOverride'] == true,
        description: asStringOrNull(json['description']),
      );
}

/// The tenant's stored email-provider credentials (storage-only for now — no
/// feature sends email yet). `apiKey` comes back masked; null means unset.
class EmailConfig {
  const EmailConfig({
    required this.hasCredentials,
    this.provider,
    this.apiKey,
    this.fromEmail,
    this.fromName,
  });

  final bool hasCredentials;
  final String? provider;
  final String? apiKey;
  final String? fromEmail;
  final String? fromName;

  factory EmailConfig.fromJson(Map<String, dynamic> json) => EmailConfig(
        hasCredentials: json['hasCredentials'] == true,
        provider: asStringOrNull(json['provider']),
        apiKey: asStringOrNull(json['apiKey']),
        fromEmail: asStringOrNull(json['fromEmail']),
        fromName: asStringOrNull(json['fromName']),
      );
}

/// The PLATFORM (central) Paystack gateway — `platform_config/singleton`.
///
/// This is the account GoFoodBase collects into when a store is set to "Use
/// GoFoodBase's account", and the one Automatic Payouts sweeps out of. It is
/// platform-wide and is NOT the same thing as a single store's own Paystack keys
/// (that's the "Payments — Paystack" card). Keys come back masked.
class PaystackGateway {
  const PaystackGateway({
    required this.isEnabled,
    required this.hasCredentials,
    this.isTestMode = false,
    this.publicKey,
    this.secretKey,
    this.webhookSecret,
  });

  final bool isEnabled;

  /// Both a public AND a secret key are on file — the gateway can transact.
  final bool hasCredentials;

  /// The keys are Paystack TEST keys (pk_test_/sk_test_). They pass every
  /// "usable?" check — the balance call succeeds, Test goes green — but a store
  /// collecting through them CANNOT take a real payment.
  final bool isTestMode;

  final String? publicKey;
  final String? secretKey;
  final String? webhookSecret;

  /// Keys are on file and switched on.
  bool get isUsable => isEnabled && hasCredentials;

  /// Ready to take REAL money. Until this is true, no store can be switched to
  /// "Use GoFoodBase's account" (the server refuses it) and Automatic Payouts
  /// cannot run. Test keys are deliberately not enough.
  bool get isLive => isUsable && !isTestMode;

  factory PaystackGateway.fromJson(Map<String, dynamic> json) => PaystackGateway(
        isEnabled: json['isEnabled'] == true,
        hasCredentials: json['hasCredentials'] == true,
        isTestMode: json['isTestMode'] == true,
        publicKey: asStringOrNull(json['publicKey']),
        secretKey: asStringOrNull(json['secretKey']),
        webhookSecret: asStringOrNull(json['webhookSecret']),
      );
}

/// The PLATFORM (central) SMS gateway — `platform_config/singleton.smsGatewayKeys`.
///
/// The account every store sends through unless it has set its own keys, and
/// where the platform-wide ACTIVE PROVIDER (Hubtel or BMS) is chosen. Keys come
/// back masked.
class SmsGateway {
  const SmsGateway({
    required this.provider,
    required this.isEnabled,
    required this.hasHubtelCredentials,
    required this.hasBmsCredentials,
    this.hubtelClientId,
    this.hubtelClientSecret,
    this.hubtelSenderId,
    this.bmsApiKey,
    this.bmsSenderId,
  });

  /// The active provider — 'HUBTEL' or 'BMS'.
  final String provider;
  final bool isEnabled;
  final bool hasHubtelCredentials;
  final bool hasBmsCredentials;
  final String? hubtelClientId; // masked
  final String? hubtelClientSecret; // masked
  final String? hubtelSenderId;
  final String? bmsApiKey; // masked
  final String? bmsSenderId;

  bool get isBms => provider == 'BMS';

  /// Whether the currently-active provider has credentials on file.
  bool get activeHasCredentials => isBms ? hasBmsCredentials : hasHubtelCredentials;

  /// Live: switched on AND the active provider can actually send.
  bool get isLive => isEnabled && activeHasCredentials;

  factory SmsGateway.fromJson(Map<String, dynamic> json) => SmsGateway(
        provider: (json['provider'] ?? 'HUBTEL').toString(),
        isEnabled: json['isEnabled'] == true,
        hasHubtelCredentials: json['hasHubtelCredentials'] == true,
        hasBmsCredentials: json['hasBmsCredentials'] == true,
        hubtelClientId: asStringOrNull(json['hubtelClientId']),
        hubtelClientSecret: asStringOrNull(json['hubtelClientSecret']),
        hubtelSenderId: asStringOrNull(json['hubtelSenderId']),
        bmsApiKey: asStringOrNull(json['bmsApiKey']),
        bmsSenderId: asStringOrNull(json['bmsSenderId']),
      );
}

/// Per-tenant messaging wallet costs (System console → Message costs). SMS has a
/// central default that an override replaces; `effective` is what a send charges.
class MessageCosts {
  const MessageCosts({
    required this.smsCentral,
    required this.smsOverride,
    required this.smsEffective,
    required this.emailCost,
  });

  final double smsCentral;
  final double? smsOverride;
  final double smsEffective;
  final double emailCost;

  factory MessageCosts.fromJson(Map<String, dynamic> json) {
    final sms = (json['sms'] as Map<String, dynamic>?) ?? const {};
    final email = (json['email'] as Map<String, dynamic>?) ?? const {};
    return MessageCosts(
      smsCentral: asDouble(sms['centralResellPrice']),
      smsOverride: asDoubleOrNull(sms['resellPriceOverride']),
      smsEffective: asDouble(sms['effectiveResellPrice']),
      emailCost: asDouble(email['cost']),
    );
  }
}

/// The global subscription-receipt template + platform email sender
/// (`platform_config/singleton.receiptConfig`). One config for all stores. The
/// Resend key is returned masked; colours are fixed to the hirobase brand.
class ReceiptTemplate {
  const ReceiptTemplate({
    required this.fromName,
    required this.businessName,
    this.fromEmail,
    this.adminEmail,
    this.logoUrl,
    this.headerNote,
    this.footerNote,
    this.resendApiKey,
    required this.hasResendKey,
    required this.canSend,
    required this.showLogo,
    required this.showStoreName,
    required this.showPlan,
    required this.showPeriod,
    required this.showReference,
    required this.showFooter,
  });

  final String fromName;
  final String businessName;
  final String? fromEmail;
  final String? adminEmail;
  final String? logoUrl;
  final String? headerNote;
  final String? footerNote;
  final String? resendApiKey; // masked
  final bool hasResendKey;

  /// Key + verified from-address present — the sender can actually deliver mail.
  final bool canSend;

  final bool showLogo;
  final bool showStoreName;
  final bool showPlan;
  final bool showPeriod;
  final bool showReference;
  final bool showFooter;

  factory ReceiptTemplate.fromJson(Map<String, dynamic> json) => ReceiptTemplate(
        fromName: (json['fromName'] ?? 'hirobase').toString(),
        businessName: (json['businessName'] ?? 'hirobase').toString(),
        fromEmail: asStringOrNull(json['fromEmail']),
        adminEmail: asStringOrNull(json['adminEmail']),
        logoUrl: asStringOrNull(json['logoUrl']),
        headerNote: asStringOrNull(json['headerNote']),
        footerNote: asStringOrNull(json['footerNote']),
        resendApiKey: asStringOrNull(json['resendApiKey']),
        hasResendKey: json['hasResendKey'] == true,
        canSend: json['canSend'] == true,
        showLogo: json['showLogo'] != false,
        showStoreName: json['showStoreName'] != false,
        showPlan: json['showPlan'] != false,
        showPeriod: json['showPeriod'] != false,
        showReference: json['showReference'] != false,
        showFooter: json['showFooter'] != false,
      );
}

/// System console API — SYSTEM_ADMIN-only endpoints (the server enforces the
/// role; the console page additionally refuses to render for anyone else).
class SystemRepository {
  SystemRepository(this._api);
  final ApiClient _api;

  Future<List<ManagedFeatureFlag>> listFeatureFlags() =>
      _api.get<List<ManagedFeatureFlag>>(
        '/feature-flags/manage',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(ManagedFeatureFlag.fromJson)
            .toList(),
      );

  Future<void> toggleFeatureFlag({
    required String featureId,
    required bool enabled,
  }) =>
      _api.patch<void>(
        '/feature-flags/manage/$featureId',
        body: {'enabled': enabled},
        parse: (_) {},
      );

  Future<EmailConfig> emailConfig() => _api.get<EmailConfig>(
        '/system/email-config',
        parse: (d) => EmailConfig.fromJson(d as Map<String, dynamic>),
      );

  /// Sends only the provided fields (blank-keeps-existing convention: the
  /// server treats an absent field as "keep", an empty string as "clear").
  Future<void> updateEmailConfig({
    String? provider,
    String? apiKey,
    String? fromEmail,
    String? fromName,
  }) =>
      _api.put<void>(
        '/system/email-config',
        body: {
          if (provider != null) 'provider': provider,
          if (apiKey != null) 'apiKey': apiKey,
          if (fromEmail != null) 'fromEmail': fromEmail,
          if (fromName != null) 'fromName': fromName,
        },
        parse: (_) {},
      );

  /// Sends a REAL test email to [to] through the stored provider credentials
  /// (Resend today). Returns the provider's accept/reject result.
  Future<ProviderTestResult> testEmailConfig(String to) =>
      _api.post<ProviderTestResult>(
        '/system/email-config/test',
        body: {'to': to},
        parse: (d) => ProviderTestResult.fromJson(d as Map<String, dynamic>),
      );

  /// The PLATFORM (central) Paystack gateway — the account GoFoodBase collects
  /// into for stores set to "Use GoFoodBase's account", and the account Automatic
  /// Payouts sweeps out of. Platform-wide, NOT a single store's own keys.
  Future<PaystackGateway> paystackGateway() => _api.get<PaystackGateway>(
        '/system/paystack-gateway',
        parse: (d) => PaystackGateway.fromJson(d as Map<String, dynamic>),
      );

  /// Blank-keeps-existing: an absent field means "keep", an empty string clears.
  Future<void> updatePaystackGateway({
    bool? isEnabled,
    String? publicKey,
    String? secretKey,
    String? webhookSecret,
  }) =>
      _api.put<void>(
        '/system/paystack-gateway',
        body: {
          if (isEnabled != null) 'isEnabled': isEnabled,
          if (publicKey != null) 'publicKey': publicKey,
          if (secretKey != null) 'secretKey': secretKey,
          if (webhookSecret != null) 'webhookSecret': webhookSecret,
        },
        parse: (_) {},
      );

  /// Can this account actually PAY OUT? Paystack only permits third-party
  /// transfers once the business is approved for Transfers, and that approval is
  /// invisible to the API until you try — GET /balance succeeds either way.
  ///
  /// Proves it WITHOUT MOVING MONEY: the server attempts a transfer for far more
  /// than the account holds, so it cannot go through; a rejection on *permission*
  /// means Transfers is off, a rejection on *balance* means it is on.
  Future<ProviderTestResult> checkPaystackTransfers() =>
      _api.post<ProviderTestResult>(
        '/system/paystack-gateway/transfer-check',
        body: const {},
        parse: (d) => ProviderTestResult.fromJson(d as Map<String, dynamic>),
      );

  /// Side-effect-free credential check (Paystack GET /balance).
  Future<ProviderTestResult> testPaystackGateway() =>
      _api.post<ProviderTestResult>(
        '/system/paystack-gateway/test',
        body: const {},
        parse: (d) => ProviderTestResult.fromJson(d as Map<String, dynamic>),
      );

  /// The PLATFORM (central) SMS gateway — the account every store sends through
  /// unless it has its own keys, and where the active provider is chosen.
  Future<SmsGateway> smsGateway() => _api.get<SmsGateway>(
        '/system/sms-gateway',
        parse: (d) => SmsGateway.fromJson(d as Map<String, dynamic>),
      );

  /// Blank-keeps-existing: an absent field means "keep", an empty string clears.
  /// `provider` is the active-provider switch. Enabling on a provider with no
  /// credentials is refused by the server.
  Future<void> updateSmsGateway({
    String? provider,
    bool? isEnabled,
    String? hubtelClientId,
    String? hubtelClientSecret,
    String? hubtelSenderId,
    String? bmsApiKey,
    String? bmsSenderId,
  }) =>
      _api.put<void>(
        '/system/sms-gateway',
        body: {
          if (provider != null) 'provider': provider,
          if (isEnabled != null) 'isEnabled': isEnabled,
          if (hubtelClientId != null) 'hubtelClientId': hubtelClientId,
          if (hubtelClientSecret != null) 'hubtelClientSecret': hubtelClientSecret,
          if (hubtelSenderId != null) 'hubtelSenderId': hubtelSenderId,
          if (bmsApiKey != null) 'bmsApiKey': bmsApiKey,
          if (bmsSenderId != null) 'bmsSenderId': bmsSenderId,
        },
        parse: (_) {},
      );

  /// Sends a REAL test SMS to [to] through the active provider's central
  /// credentials. Returns the provider's accept/reject result.
  Future<ProviderTestResult> testSmsGateway(String to) =>
      _api.post<ProviderTestResult>(
        '/system/sms-gateway/test',
        body: {'to': to},
        parse: (d) => ProviderTestResult.fromJson(d as Map<String, dynamic>),
      );

  /// Manually credit the current store's SMS wallet for an offline payment
  /// (bank transfer, mobile money, cash). No Paystack; an optional note and a
  /// proof-of-payment image URL record why.
  Future<void> manualSmsTopUp({
    required double amount,
    String? note,
    String? proofUrl,
  }) =>
      _api.post<void>(
        '/system/sms-wallet/manual-topup',
        body: {
          'amount': amount,
          if (note != null && note.isNotEmpty) 'note': note,
          if (proofUrl != null && proofUrl.isNotEmpty) 'proofUrl': proofUrl,
        },
        parse: (_) {},
      );

  Future<MessageCosts> messageCosts() => _api.get<MessageCosts>(
        '/system/message-costs',
        parse: (d) => MessageCosts.fromJson(d as Map<String, dynamic>),
      );

  /// [smsResellPriceOverride] null clears the SMS override back to the central
  /// price; a number sets it. Both costs are always sent.
  Future<MessageCosts> updateMessageCosts({
    required double? smsResellPriceOverride,
    required double emailCost,
  }) =>
      _api.put<MessageCosts>(
        '/system/message-costs',
        body: {
          'smsResellPriceOverride': smsResellPriceOverride,
          'emailCost': emailCost,
        },
        parse: (d) => MessageCosts.fromJson(d as Map<String, dynamic>),
      );

  /// The store's subscription summary — the same payload the tenant page
  /// renders. When the store bills PER_BRANCH, pass a [branchId] to load that
  /// branch's line (omit for the whole-store/central line).
  Future<SubscriptionSummary> systemSubscription({String? branchId}) =>
      _api.get<SubscriptionSummary>(
        '/system/subscription',
        query: {if (branchId != null) 'branchId': branchId},
        parse: (d) => SubscriptionSummary.fromJson(d as Map<String, dynamic>),
      );

  /// Set the entitlement (TRIAL with an end date, or SUBSCRIPTION with a period)
  /// plus renewal price and the warn/grace enforcement config. Dates are
  /// date-only `yyyy-MM-dd`; the server treats end dates as covering the whole
  /// day. When the store bills PER_BRANCH, [branchId] is required and targets
  /// that branch's line.
  Future<SubscriptionSummary> updateSystemSubscription({
    required String mode, // TRIAL | SUBSCRIPTION
    String? branchId,
    String? trialEndsAt,
    String? periodStart,
    String? periodEnd,
    String billingCycle = 'MONTHLY',
    double? monthlyPrice,
    required int minMonths,
    required int warnDays,
    required int graceDays,
    String? warnMessage,
  }) =>
      _api.put<SubscriptionSummary>(
        '/system/subscription',
        body: {
          'mode': mode,
          if (branchId != null) 'branchId': branchId,
          if (trialEndsAt != null) 'trialEndsAt': trialEndsAt,
          if (periodStart != null) 'periodStart': periodStart,
          if (periodEnd != null) 'periodEnd': periodEnd,
          'billingCycle': billingCycle,
          'monthlyPrice': monthlyPrice,
          'minMonths': minMonths,
          'warnDays': warnDays,
          'graceDays': graceDays,
          'warnMessage': warnMessage,
        },
        parse: (d) => SubscriptionSummary.fromJson(d as Map<String, dynamic>),
      );

  // ── Subscription receipt template (global) ──
  Future<ReceiptTemplate> receiptTemplate() => _api.get<ReceiptTemplate>(
        '/system/receipt-config',
        parse: (d) => ReceiptTemplate.fromJson(d as Map<String, dynamic>),
      );

  /// Upsert the receipt template. Every field is optional (absent = keep). For
  /// the Resend key, an empty string clears it; a non-empty string sets it.
  Future<ReceiptTemplate> updateReceiptTemplate({
    String? resendApiKey,
    String? fromEmail,
    String? fromName,
    String? adminEmail,
    String? logoUrl,
    String? businessName,
    String? headerNote,
    String? footerNote,
    bool? showLogo,
    bool? showStoreName,
    bool? showPlan,
    bool? showPeriod,
    bool? showReference,
    bool? showFooter,
  }) =>
      _api.put<ReceiptTemplate>(
        '/system/receipt-config',
        body: {
          if (resendApiKey != null) 'resendApiKey': resendApiKey,
          if (fromEmail != null) 'fromEmail': fromEmail,
          if (fromName != null) 'fromName': fromName,
          if (adminEmail != null) 'adminEmail': adminEmail,
          if (logoUrl != null) 'logoUrl': logoUrl,
          if (businessName != null) 'businessName': businessName,
          if (headerNote != null) 'headerNote': headerNote,
          if (footerNote != null) 'footerNote': footerNote,
          if (showLogo != null) 'showLogo': showLogo,
          if (showStoreName != null) 'showStoreName': showStoreName,
          if (showPlan != null) 'showPlan': showPlan,
          if (showPeriod != null) 'showPeriod': showPeriod,
          if (showReference != null) 'showReference': showReference,
          if (showFooter != null) 'showFooter': showFooter,
        },
        parse: (d) => ReceiptTemplate.fromJson(d as Map<String, dynamic>),
      );

  /// Email a sample receipt PDF to [to] so the admin can preview the template.
  /// Returns the server's `{ ok, message }`.
  Future<({bool ok, String message})> testReceipt(String to) => _api.post(
        '/system/receipt-config/test-send',
        body: {'to': to},
        parse: (d) {
          final m = d as Map<String, dynamic>;
          return (ok: m['ok'] == true, message: (m['message'] ?? '').toString());
        },
      );
}

final systemRepositoryProvider = Provider<SystemRepository>(
    (ref) => SystemRepository(ref.watch(apiClientProvider)));

final managedFeatureFlagsProvider =
    FutureProvider.autoDispose<List<ManagedFeatureFlag>>(
  (ref) => ref.watch(systemRepositoryProvider).listFeatureFlags(),
);

final emailConfigProvider = FutureProvider.autoDispose<EmailConfig>(
  (ref) => ref.watch(systemRepositoryProvider).emailConfig(),
);

final paystackGatewayProvider = FutureProvider.autoDispose<PaystackGateway>(
  (ref) => ref.watch(systemRepositoryProvider).paystackGateway(),
);

final smsGatewayProvider = FutureProvider.autoDispose<SmsGateway>(
  (ref) => ref.watch(systemRepositoryProvider).smsGateway(),
);

final messageCostsProvider = FutureProvider.autoDispose<MessageCosts>(
  (ref) => ref.watch(systemRepositoryProvider).messageCosts(),
);

/// Keyed by branchId (null = the whole-store / central line). The System
/// console editor loads a specific branch's line by passing its id.
final systemSubscriptionProvider = FutureProvider.autoDispose
    .family<SubscriptionSummary, String?>(
  (ref, branchId) =>
      ref.watch(systemRepositoryProvider).systemSubscription(branchId: branchId),
);

final receiptTemplateProvider = FutureProvider.autoDispose<ReceiptTemplate>(
  (ref) => ref.watch(systemRepositoryProvider).receiptTemplate(),
);
