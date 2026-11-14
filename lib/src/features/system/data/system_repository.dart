import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';
import '../../apply/data/lead_form_models.dart';
import '../../../models/product.dart';
import '../../../models/provider_test_result.dart';
import '../../../models/setup_status.dart';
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
    required this.gatewayBaseCost,
    required this.resellPrice,
    required this.minTopUpAmount,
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

  /// Central SMS pricing (GHS per message part). `gatewayBaseCost` = what the
  /// platform pays, `resellPrice` = what a store's wallet is charged by
  /// default (a per-store override on Store setup can replace it).
  final double gatewayBaseCost;
  final double resellPrice;
  final double minTopUpAmount;

  /// Platform margin per SMS part at the central price.
  double get margin => resellPrice - gatewayBaseCost;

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
        gatewayBaseCost: asDouble(json['gatewayBaseCost']),
        resellPrice: asDouble(json['resellPrice']),
        minTopUpAmount: asDouble(json['minTopUpAmount']),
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
    required this.whatsappCentral,
    required this.whatsappOverride,
    required this.whatsappEffective,
    required this.aiSell,
    required this.aiBase,
    required this.aiOverride,
    required this.aiEffective,
  });

  final double smsCentral;
  final double? smsOverride;
  final double smsEffective;
  final double emailCost;
  final double whatsappCentral;
  final double? whatsappOverride;
  final double whatsappEffective;
  final double aiSell;
  final double aiBase;
  final double? aiOverride;
  final double aiEffective;

  factory MessageCosts.fromJson(Map<String, dynamic> json) {
    final sms = (json['sms'] as Map<String, dynamic>?) ?? const {};
    final email = (json['email'] as Map<String, dynamic>?) ?? const {};
    final whatsapp = (json['whatsapp'] as Map<String, dynamic>?) ?? const {};
    final ai = (json['ai'] as Map<String, dynamic>?) ?? const {};
    return MessageCosts(
      smsCentral: asDouble(sms['centralResellPrice']),
      smsOverride: asDoubleOrNull(sms['resellPriceOverride']),
      smsEffective: asDouble(sms['effectiveResellPrice']),
      emailCost: asDouble(email['cost']),
      whatsappCentral: asDouble(whatsapp['centralResellPrice']),
      whatsappOverride: asDoubleOrNull(whatsapp['resellPriceOverride']),
      whatsappEffective: asDouble(whatsapp['effectiveResellPrice']),
      aiSell: asDouble(ai['sellPrice']),
      aiBase: asDouble(ai['baseCost']),
      aiOverride: asDoubleOrNull(ai['override']),
      aiEffective: asDouble(ai['effective']),
    );
  }
}

/// The PLATFORM AI provider (`platform_config/singleton.aiProviderKeys`) — one
/// provider+key for the whole platform (OCR customer import). Key comes back
/// masked. `sellPrice` is what a metered AI action charges a tenant's wallet;
/// `baseCost` is margin context only.
class AiGatewayConfig {
  const AiGatewayConfig({
    required this.provider,
    required this.isEnabled,
    required this.hasCredentials,
    required this.model,
    required this.sellPrice,
    required this.baseCost,
    this.apiKey,
  });

  final String provider; // OPENAI | ANTHROPIC | GEMINI
  final bool isEnabled;
  final bool hasCredentials;
  final String model;
  final double sellPrice;
  final double baseCost;
  final String? apiKey; // masked

  factory AiGatewayConfig.fromJson(Map<String, dynamic> json) =>
      AiGatewayConfig(
        provider: (json['provider'] ?? 'OPENAI').toString(),
        isEnabled: json['isEnabled'] == true,
        hasCredentials: json['hasCredentials'] == true,
        model: (json['model'] ?? '').toString(),
        sellPrice: asDouble(json['sellPrice']),
        baseCost: asDouble(json['baseCost']),
        apiKey: asStringOrNull(json['apiKey']),
      );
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

// ---------------------------------------------------------------------------
// Grace-period SMS reminders (platform-wide, not store-scoped).
// ---------------------------------------------------------------------------

/// The editable reminder settings (`platform_config/grace_sms`). OFF by
/// default — this spends platform SMS credit and texts real shop owners.
class GraceReminderConfig {
  const GraceReminderConfig({
    required this.enabled,
    required this.senderId,
    required this.cadenceDays,
    required this.template,
    required this.finalTemplate,
    this.updatedAt,
    this.updatedBy,
  });

  final bool enabled;

  /// The alphanumeric sender the owner sees. Must be registered with whichever
  /// provider is active — a valid-looking one that the carrier does not know
  /// reads as "the SMS just never arrived".
  final String senderId;
  final int cadenceDays;
  final String template;

  /// The last-day message. Separate from [template] because "access pauses
  /// today" is a different sentence, not a variant of "renew soon".
  final String finalTemplate;
  final DateTime? updatedAt;
  final String? updatedBy;

  GraceReminderConfig copyWith({
    bool? enabled,
    String? senderId,
    int? cadenceDays,
    String? template,
    String? finalTemplate,
  }) =>
      GraceReminderConfig(
        enabled: enabled ?? this.enabled,
        senderId: senderId ?? this.senderId,
        cadenceDays: cadenceDays ?? this.cadenceDays,
        template: template ?? this.template,
        finalTemplate: finalTemplate ?? this.finalTemplate,
        updatedAt: updatedAt,
        updatedBy: updatedBy,
      );

  factory GraceReminderConfig.fromJson(Map<String, dynamic> j) =>
      GraceReminderConfig(
        enabled: j['enabled'] == true,
        senderId: (j['senderId'] ?? 'hirobase').toString(),
        cadenceDays: (j['cadenceDays'] as num?)?.toInt() ?? 3,
        template: (j['template'] ?? '').toString(),
        finalTemplate: (j['finalTemplate'] ?? '').toString(),
        updatedAt: j['updatedAt'] == null
            ? null
            : DateTime.tryParse(j['updatedAt'].toString())?.toLocal(),
        updatedBy: j['updatedBy']?.toString(),
      );
}

/// One store currently inside its grace window, with what the engine will do
/// about it — and, when it will do nothing, [blockedBy] saying why.
class GraceDueStore {
  const GraceDueStore({
    required this.tenantId,
    required this.name,
    required this.daysLeft,
    required this.due,
    this.slug,
    this.mode,
    this.expiresAt,
    this.graceEndsAt,
    this.nextDueAt,
    this.lastSentAt,
    this.phone,
    this.recipientSource,
    this.blockedBy,
    this.muted = false,
    this.excluded = false,
    this.mutedUntil,
    this.muteReason,
    this.mutedBy,
    this.onExtension = false,
  });

  final String tenantId;
  final String name;
  final String? slug;

  /// Staff gave it more time to pay; it is still chased until it pays.
  final bool onExtension;
  final String? mode;
  final int? daysLeft;
  final bool due;
  final DateTime? expiresAt;
  final DateTime? graceEndsAt;
  final DateTime? nextDueAt;
  final DateTime? lastSentAt;
  final String? phone;
  final String? recipientSource;

  /// `no_phone_number` | `no_renewal_price` | null. A store with either gets no
  /// warning at all before its access is paused, so the UI has to shout.
  final String? blockedBy;

  /// Silenced right now — reported separately from [blockedBy] because this is
  /// a CHOICE someone made, not a gap to fix.
  final bool muted;

  /// Standing "never text this store" — survives renewals, unlike a pause.
  final bool excluded;

  /// When the pause lifts. Null for an exclusion, which never does.
  final DateTime? mutedUntil;
  final String? muteReason;
  final String? mutedBy;

  static DateTime? _d(dynamic v) =>
      v == null ? null : DateTime.tryParse(v.toString())?.toLocal();

  factory GraceDueStore.fromJson(Map<String, dynamic> j) => GraceDueStore(
        tenantId: (j['tenantId'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        slug: j['slug']?.toString(),
        mode: j['mode']?.toString(),
        daysLeft: (j['daysLeft'] as num?)?.toInt(),
        due: j['due'] == true,
        expiresAt: _d(j['expiresAt']),
        graceEndsAt: _d(j['graceEndsAt']),
        nextDueAt: _d(j['nextDueAt']),
        lastSentAt: _d(j['lastSentAt']),
        phone: j['phone']?.toString(),
        recipientSource: j['recipientSource']?.toString(),
        blockedBy: j['blockedBy']?.toString(),
        muted: j['muted'] == true,
        excluded: j['excluded'] == true,
        mutedUntil: _d(j['mutedUntil']),
        muteReason: j['muteReason']?.toString(),
        mutedBy: j['mutedBy']?.toString(),
        onExtension: j['onExtension'] == true,
      );
}

/// One row of the reminder log. SKIPPED rows matter as much as SENT ones: they
/// are how staff see that a store was passed over and for what reason.
class GraceLogRow {
  const GraceLogRow({
    required this.id,
    required this.tenantId,
    required this.tenantName,
    required this.status,
    required this.trigger,
    this.kind,
    this.phone,
    this.message,
    this.parts,
    this.provider,
    this.senderId,
    this.reason,
    this.errorMessage,
    this.daysLeft,
    this.createdAt,
    this.actorEmail,
    this.deliveryStatus,
    this.deliveryError,
  });

  final String id;
  final String tenantId;
  final String tenantName;

  /// SENT | FAILED | SKIPPED. **SENT means the provider ACCEPTED it** — not
  /// that it arrived. See [deliveryStatus] for what actually happened.
  final String status;

  /// SWEEP | MANUAL | TEST
  final String trigger;

  /// FIRST | CADENCE | FINAL
  final String? kind;
  final String? phone;
  final String? message;
  final int? parts;
  final String? provider;
  final String? senderId;
  final String? reason;
  final String? errorMessage;
  final int? daysLeft;
  final DateTime? createdAt;
  final String? actorEmail;

  /// DELIVERED | FAILED | PENDING | UNKNOWN, from the provider's own delivery
  /// report. Null until someone asks for it — the report is a separate call.
  final String? deliveryStatus;
  final String? deliveryError;

  factory GraceLogRow.fromJson(Map<String, dynamic> j) => GraceLogRow(
        id: (j['id'] ?? '').toString(),
        tenantId: (j['tenantId'] ?? '').toString(),
        tenantName: (j['tenantName'] ?? '').toString(),
        status: (j['status'] ?? '').toString(),
        trigger: (j['trigger'] ?? '').toString(),
        kind: j['kind']?.toString(),
        phone: j['phone']?.toString(),
        message: j['message']?.toString(),
        parts: (j['parts'] as num?)?.toInt(),
        provider: j['provider']?.toString(),
        senderId: j['senderId']?.toString(),
        reason: j['reason']?.toString(),
        errorMessage: j['errorMessage']?.toString(),
        daysLeft: (j['daysLeft'] as num?)?.toInt(),
        createdAt: j['createdAt'] == null
            ? null
            : DateTime.tryParse(j['createdAt'].toString())?.toLocal(),
        actorEmail: j['actorEmail']?.toString(),
        deliveryStatus: j['deliveryStatus']?.toString(),
        deliveryError: j['deliveryError']?.toString(),
      );
}

/// A rendered message plus what it will actually cost to send.
class GraceMessagePreview {
  const GraceMessagePreview({
    required this.message,
    required this.parts,
    required this.encoding,
  });

  final String message;
  final int parts;

  /// GSM-7 or UCS-2. One non-GSM-7 character (a "₵", a curly quote, an emoji)
  /// re-encodes the whole message and cuts the per-part budget from 160
  /// characters to 70 — the editor shows this so a wording change cannot
  /// silently triple the bill.
  final String encoding;

  factory GraceMessagePreview.fromJson(Map<String, dynamic> j) =>
      GraceMessagePreview(
        message: (j['message'] ?? '').toString(),
        parts: (j['parts'] as num?)?.toInt() ?? 0,
        encoding: (j['encoding'] ?? 'GSM-7').toString(),
      );
}

/// The answer to "can this gateway actually send?" — reported without spending
/// an SMS. [registeredSenderId] is the sender the ACTIVE provider has on file;
/// when it differs from [senderId] the messages fail at send time even though
/// the key is perfectly good, which is the failure a bare HTTP 401 hides.
class GraceGatewayProbe {
  const GraceGatewayProbe({
    required this.ok,
    required this.provider,
    required this.enabled,
    required this.senderId,
    required this.senderMatches,
    required this.message,
    this.registeredSenderId,
    this.reason,
    this.balance,
  });

  final bool ok;
  final String provider;
  final bool enabled;
  final String senderId;
  final String? registeredSenderId;
  final bool senderMatches;
  final String message;

  /// `gateway_disabled` | `no_key` | `key_rejected` | `no_probe_available` | null
  final String? reason;
  final num? balance;

  factory GraceGatewayProbe.fromJson(Map<String, dynamic> j) => GraceGatewayProbe(
        ok: j['ok'] == true,
        provider: (j['provider'] ?? '').toString(),
        enabled: j['enabled'] == true,
        senderId: (j['senderId'] ?? '').toString(),
        registeredSenderId: j['registeredSenderId']?.toString(),
        senderMatches: j['senderMatches'] == true,
        message: (j['message'] ?? '').toString(),
        reason: j['reason']?.toString(),
        balance: j['balance'] as num?,
      );
}

class SystemRepository {
  SystemRepository(this._api);
  final ApiClient _api;

  // `forTenant` targets a specific store via a per-request x-acting-tenant
  // header — the Feature-flags master-detail toggles flags for any store
  // without changing the global "managing" store.
  static Map<String, dynamic>? _acting(String? forTenant) =>
      (forTenant != null && forTenant.isNotEmpty)
          ? {'x-acting-tenant': forTenant}
          : null;

  Future<List<ManagedFeatureFlag>> listFeatureFlags({String? forTenant}) =>
      _api.get<List<ManagedFeatureFlag>>(
        '/feature-flags/manage',
        headers: _acting(forTenant),
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(ManagedFeatureFlag.fromJson)
            .toList(),
      );

  Future<void> toggleFeatureFlag({
    required String featureId,
    required bool enabled,
    String? forTenant,
  }) =>
      _api.patch<void>(
        '/feature-flags/manage/$featureId',
        headers: _acting(forTenant),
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
    double? gatewayBaseCost,
    double? resellPrice,
    double? minTopUpAmount,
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
          if (gatewayBaseCost != null) 'gatewayBaseCost': gatewayBaseCost,
          if (resellPrice != null) 'resellPrice': resellPrice,
          if (minTopUpAmount != null) 'minTopUpAmount': minTopUpAmount,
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
    String? forTenant,
  }) =>
      _api.post<void>(
        '/system/sms-wallet/manual-topup',
        headers: (forTenant != null && forTenant.isNotEmpty)
            ? {'x-acting-tenant': forTenant}
            : null,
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

  /// Null overrides clear back to the central price; numbers set them. All
  /// values are always sent so the card saves atomically.
  Future<MessageCosts> updateMessageCosts({
    required double? smsResellPriceOverride,
    required double emailCost,
    required double? whatsappResellPriceOverride,
    required double? aiCostOverride,
  }) =>
      _api.put<MessageCosts>(
        '/system/message-costs',
        body: {
          'smsResellPriceOverride': smsResellPriceOverride,
          'emailCost': emailCost,
          'whatsappResellPriceOverride': whatsappResellPriceOverride,
          'aiCostOverride': aiCostOverride,
        },
        parse: (d) => MessageCosts.fromJson(d as Map<String, dynamic>),
      );

  /// The console WhatsApp tab payload: central waapi gateway (masked) + this
  /// tenant's instance/routing state and overrides. Mutations go through the
  /// existing SmsRepository whatsapp methods.
  Future<WhatsappAdminBundle> whatsappGateway() =>
      _api.get<WhatsappAdminBundle>(
        '/system/whatsapp-gateway',
        parse: (d) => WhatsappAdminBundle.fromJson(d as Map<String, dynamic>),
      );

  /// Platform-wide wallet mode: 'unified' (default) or 'separate'.
  Future<String> walletMode() => _api.get<String>(
        '/system/wallet-mode',
        parse: (d) =>
            ((d as Map<String, dynamic>)['walletMode'] ?? 'unified').toString(),
      );

  Future<String> setWalletMode(String mode) => _api.put<String>(
        '/system/wallet-mode',
        body: {'walletMode': mode},
        parse: (d) =>
            ((d as Map<String, dynamic>)['walletMode'] ?? 'unified').toString(),
      );

  /// The PLATFORM AI provider — masked key + model + pricing.
  Future<AiGatewayConfig> aiGateway() => _api.get<AiGatewayConfig>(
        '/system/ai-config',
        parse: (d) => AiGatewayConfig.fromJson(d as Map<String, dynamic>),
      );

  /// Sends only the provided fields (absent = keep; empty apiKey = clear).
  Future<AiGatewayConfig> updateAiGateway({
    String? provider,
    bool? isEnabled,
    String? apiKey,
    String? model,
    double? sellPrice,
    double? baseCost,
  }) =>
      _api.put<AiGatewayConfig>(
        '/system/ai-config',
        body: {
          if (provider != null) 'provider': provider,
          if (isEnabled != null) 'isEnabled': isEnabled,
          if (apiKey != null) 'apiKey': apiKey,
          if (model != null) 'model': model,
          if (sellPrice != null) 'sellPrice': sellPrice,
          if (baseCost != null) 'baseCost': baseCost,
        },
        parse: (d) => AiGatewayConfig.fromJson(d as Map<String, dynamic>),
      );

  /// Pings the configured AI provider with the stored key (no side effects).
  Future<ProviderTestResult> testAiGateway() => _api.post<ProviderTestResult>(
        '/system/ai-config/test',
        parse: (d) => ProviderTestResult.fromJson(d as Map<String, dynamic>),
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

  // ---- grace-period SMS reminders ----------------------------------------
  // Platform-wide: unlike the rest of this section these take an explicit
  // tenantId rather than following the acting store, because the whole point is
  // seeing every lapsed store at once.

  Future<GraceReminderConfig> graceReminderConfig() => _api.get(
        '/system/subscription/reminders/config',
        parse: (d) => GraceReminderConfig.fromJson(d as Map<String, dynamic>),
      );

  Future<GraceReminderConfig> updateGraceReminderConfig({
    bool? enabled,
    String? senderId,
    int? cadenceDays,
    String? template,
    String? finalTemplate,
  }) =>
      _api.put(
        '/system/subscription/reminders/config',
        body: {
          if (enabled != null) 'enabled': enabled,
          if (senderId != null) 'senderId': senderId,
          if (cadenceDays != null) 'cadenceDays': cadenceDays,
          if (template != null) 'template': template,
          if (finalTemplate != null) 'finalTemplate': finalTemplate,
        },
        parse: (d) => GraceReminderConfig.fromJson(d as Map<String, dynamic>),
      );

  Future<List<GraceDueStore>> graceDueStores() => _api.get(
        '/system/subscription/reminders/due',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(GraceDueStore.fromJson)
            .toList(),
      );

  Future<List<GraceLogRow>> graceReminderLog({
    String? tenantId,
    String? status,
    int limit = 100,
  }) =>
      _api.get(
        '/system/subscription/reminders/log',
        query: {
          if (tenantId != null && tenantId.isNotEmpty) 'tenantId': tenantId,
          if (status != null && status.isNotEmpty) 'status': status,
          'limit': '$limit',
        },
        parse: (d) => ((d as Map<String, dynamic>?)?['rows'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(GraceLogRow.fromJson)
            .toList(),
      );

  /// What [template] renders to for a real store, with its part count.
  Future<GraceMessagePreview> previewGraceReminder({
    required String tenantId,
    String? template,
  }) =>
      _api.post(
        '/system/subscription/reminders/preview',
        body: {'tenantId': tenantId, if (template != null) 'template': template},
        parse: (d) => GraceMessagePreview.fromJson(d as Map<String, dynamic>),
      );

  /// Verify the platform gateway without sending anything.
  Future<GraceGatewayProbe> probeGraceGateway() => _api.get(
        '/system/subscription/reminders/gateway',
        parse: (d) => GraceGatewayProbe.fromJson(d as Map<String, dynamic>),
      );

  /// Send one to a number of your choosing — the only way to prove the sender
  /// ID is registered with the active provider before a real owner is texted.
  Future<GraceMessagePreview> testGraceReminder(String phone) => _api.post(
        '/system/subscription/reminders/test',
        body: {'phone': phone},
        parse: (d) => GraceMessagePreview.fromJson(d as Map<String, dynamic>),
      );

  /// "Send now" for one store: skips the cadence, but not the grace window and
  /// not the once-per-day claim. Returns the outcome (`SENT`/`FAILED`/`SKIPPED`).
  Future<({String status, String? reason})> sendGraceReminder(String tenantId) =>
      _api.post(
        '/system/subscription/reminders/send',
        body: {'tenantId': tenantId},
        parse: (d) {
          final m = d as Map<String, dynamic>;
          return (
            status: (m['status'] ?? '').toString(),
            reason: m['reason']?.toString(),
          );
        },
      );

  /// Run the whole sweep by hand, exactly as the daily scheduler does.
  Future<({int sent, int failed, int skipped, bool enabled})> runGraceSweep() =>
      _api.post(
        '/system/subscription/reminders/run',
        body: const {},
        parse: (d) {
          final m = d as Map<String, dynamic>;
          return (
            sent: (m['sent'] as num?)?.toInt() ?? 0,
            failed: (m['failed'] as num?)?.toInt() ?? 0,
            skipped: (m['skipped'] as num?)?.toInt() ?? 0,
            enabled: m['enabled'] != false,
          );
        },
      );

  /// Ask the provider what became of one message. A SENT row only means the
  /// provider ACCEPTED it; delivery is a separate question with a separate
  /// answer, and this is the only thing that can answer it.
  Future<({String deliveryStatus, String? deliveryError})> checkGraceDelivery(
          String logId) =>
      _api.post(
        '/system/subscription/reminders/log/$logId/delivery',
        body: const {},
        parse: (d) {
          final m = d as Map<String, dynamic>;
          return (
            deliveryStatus: (m['deliveryStatus'] ?? 'UNKNOWN').toString(),
            deliveryError: m['deliveryError']?.toString(),
          );
        },
      );

  /// Stop chasing one store. A **pause** ([until] / [forRestOfGrace]) belongs to
  /// this lapse only — a renewal clears it, so nobody has to remember to undo
  /// it. **[excluded]** is the standing "never text this store", which survives
  /// renewals. Both silence the final-day warning too.
  Future<void> muteGraceReminders(
    String tenantId, {
    bool? excluded,
    bool? forRestOfGrace,
    DateTime? until,
    String? reason,
  }) =>
      _api.post(
        '/system/subscription/reminders/mute',
        body: {
          'tenantId': tenantId,
          if (excluded != null) 'excluded': excluded,
          if (forRestOfGrace != null) 'forRestOfGrace': forRestOfGrace,
          if (until != null) 'until': until.toUtc().toIso8601String(),
          if (reason != null) 'reason': reason,
        },
        parse: (_) {},
      );

  /// Resume immediately, lifting both the pause and the standing exclusion.
  Future<void> unmuteGraceReminders(String tenantId) => _api.post(
        '/system/subscription/reminders/unmute',
        body: {'tenantId': tenantId},
        parse: (_) {},
      );

  /// A store's renewal link, so staff can pass it on by hand (WhatsApp, a call)
  /// when SMS is not an option.
  Future<String> renewalLink(String tenantId) => _api.get(
        '/system/subscription/reminders/link/$tenantId',
        parse: (d) => ((d as Map<String, dynamic>)['url'] ?? '').toString(),
      );

  /// Retire the current link and mint the next (one shared with the wrong person).
  Future<String> rotateRenewalLink(String tenantId) => _api.post(
        '/system/subscription/reminders/link/$tenantId/rotate',
        body: const {},
        parse: (d) => ((d as Map<String, dynamic>)['url'] ?? '').toString(),
      );

  // ---- subscription payments (platform-wide ledger) -----------------------
  // Every store's subscription payments in one place. Explicit tenantId, never
  // the acting store — same reasoning as the reminders above.

  Future<SubscriptionPaymentsPage> subscriptionPayments({
    String? tenantId,
    String? status,
    String? provider,
    String? search,
    bool includeTest = false,
    int limit = 200,
  }) =>
      _api.get(
        '/system/subscription/payments',
        query: {
          if (tenantId != null && tenantId.isNotEmpty) 'tenantId': tenantId,
          if (status != null && status.isNotEmpty) 'status': status,
          if (provider != null && provider.isNotEmpty) 'provider': provider,
          if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
          if (includeTest) 'includeTest': 'true',
          'limit': '$limit',
        },
        parse: (d) =>
            SubscriptionPaymentsPage.fromJson(d as Map<String, dynamic>),
      );

  /// MRR/ARR, what is at risk, and cash collected vs recognized over the last
  /// [months] months, by month and by store.
  Future<SubscriptionReport> subscriptionReport({int months = 12}) => _api.get(
        '/system/subscription/reports',
        query: {'months': '$months'},
        parse: (d) => SubscriptionReport.fromJson(d as Map<String, dynamic>),
      );

  /// Before recording a payment for a store: does it bill per branch (and
  /// which branches), and what does it pay to renew itself (form defaults).
  Future<PaymentBillingTargets> subscriptionPaymentTargets(String tenantId) =>
      _api.get(
        '/system/subscription/payments/targets',
        query: {'tenantId': tenantId},
        parse: (d) => PaymentBillingTargets.fromJson(d as Map<String, dynamic>),
      );

  Future<SubscriptionPaymentRecord> subscriptionPayment(String id) => _api.get(
        '/system/subscription/payments/$id',
        parse: (d) =>
            SubscriptionPaymentRecord.fromJson(d as Map<String, dynamic>),
      );

  /// The hirobase-branded PDF receipt for a PAID payment, as raw bytes.
  ///
  /// The same document the customer is emailed on success, but built without
  /// the email sender — so a receipt can be handed over even when the platform
  /// Resend sender is unconfigured, and downloading one never records that a
  /// receipt was *sent*. The server refuses a row that is not SUCCESS.
  Future<Uint8List> subscriptionPaymentReceipt(String id) =>
      _api.getBytes('/system/subscription/payments/$id/receipt');

  /// Record an OFFLINE payment (momo sent direct, bank transfer, cash). The
  /// server applies it through the same transaction a Paystack payment uses,
  /// so the store's period moves exactly as it would for a card payment.
  /// [paidAt] is a `yyyy-MM-dd` day.
  Future<({SubscriptionPaymentRecord payment, bool? receiptSent, String? receiptReason})>
      recordSubscriptionPayment({
    required String tenantId,
    String? branchId,
    required double amount,
    required int termMonths,
    required String channel,
    String? paidAt,
    String? reference,
    String? payerName,
    String? payerEmail,
    String? note,
    bool sendReceipt = false,
  }) =>
          _api.post(
            '/system/subscription/payments',
            body: {
              'tenantId': tenantId,
              if (branchId != null && branchId.isNotEmpty) 'branchId': branchId,
              'amount': amount,
              'termMonths': termMonths,
              'channel': channel,
              if (paidAt != null && paidAt.isNotEmpty) 'paidAt': paidAt,
              if (reference != null && reference.trim().isNotEmpty)
                'reference': reference.trim(),
              if (payerName != null && payerName.trim().isNotEmpty)
                'payerName': payerName.trim(),
              if (payerEmail != null && payerEmail.trim().isNotEmpty)
                'payerEmail': payerEmail.trim(),
              if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
              'sendReceipt': sendReceipt,
            },
            parse: (d) {
              final m = d as Map<String, dynamic>;
              final receipt = m['receipt'] as Map<String, dynamic>?;
              return (
                payment: SubscriptionPaymentRecord.fromJson(
                    m['payment'] as Map<String, dynamic>),
                receiptSent: receipt == null ? null : receipt['sent'] == true,
                receiptReason: asStringOrNull(receipt?['reason']),
              );
            },
          );

  Future<SubscriptionPaymentRecord> setSubscriptionPaymentNote(
    String id,
    String? note,
  ) =>
      _api.put(
        '/system/subscription/payments/$id/note',
        body: {'note': note},
        parse: (d) =>
            SubscriptionPaymentRecord.fromJson(d as Map<String, dynamic>),
      );

  /// Attach one proof-of-payment file (image or PDF, ≤10MB). Lands on a
  /// platform-owned path — never the store's media library.
  Future<SubscriptionPaymentRecord> uploadSubscriptionPaymentEvidence(
    String id,
    Uint8List bytes,
    String filename, {
    String? mimeType,
  }) {
    final form = FormData.fromMap({
      'file': MultipartFile.fromBytes(
        bytes,
        filename: filename,
        contentType: mimeType != null ? DioMediaType.parse(mimeType) : null,
      ),
    });
    return _api.post(
      '/system/subscription/payments/$id/evidence',
      body: form,
      parse: (d) =>
          SubscriptionPaymentRecord.fromJson(d as Map<String, dynamic>),
    );
  }

  Future<void> removeSubscriptionPaymentEvidence(
    String id,
    String evidenceId,
  ) =>
      _api.delete('/system/subscription/payments/$id/evidence/$evidenceId');

  /// "Check with Paystack": stamp what the gateway says (method, status, its
  /// paid time) on the row. A PENDING payment the customer actually completed
  /// is APPLIED by this — the manual retry for a missed webhook.
  Future<({SubscriptionPaymentRecord payment, bool applied, String? gatewayStatus})>
      checkSubscriptionPaymentGateway(String id) => _api.post(
            '/system/subscription/payments/$id/gateway',
            body: const {},
            parse: (d) {
              final m = d as Map<String, dynamic>;
              return (
                payment: SubscriptionPaymentRecord.fromJson(
                    m['payment'] as Map<String, dynamic>),
                applied: m['applied'] == true,
                gatewayStatus: asStringOrNull(m['gatewayStatus']),
              );
            },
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

  /// Give the current store more time to pay, to the end of [until]
  /// (`yyyy-MM-dd`). Sending it again while one runs changes its end date.
  Future<SubscriptionSummary> grantSubscriptionExtension({
    String? branchId,
    required String until,
    String? note,
  }) =>
      _api.post<SubscriptionSummary>(
        '/system/subscription/extension',
        body: {
          if (branchId != null) 'branchId': branchId,
          'until': until,
          'note': note,
        },
        parse: (d) => SubscriptionSummary.fromJson(d as Map<String, dynamic>),
      );

  /// End the current store's extension now.
  Future<SubscriptionSummary> endSubscriptionExtension({String? branchId}) =>
      _api.post<SubscriptionSummary>(
        '/system/subscription/extension/end',
        body: {if (branchId != null) 'branchId': branchId},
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

  // ---- Platform API keys (hashed bearer, machine-to-machine) ----

  Future<List<PlatformApiKey>> apiKeys() => _api.get<List<PlatformApiKey>>(
        '/system/api-keys',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(PlatformApiKey.fromJson)
            .toList(),
      );

  /// The returned key's [PlatformApiKey.raw] is shown exactly once — the server
  /// stores only its hash and can never reproduce it.
  Future<PlatformApiKey> createApiKey(String name) =>
      _api.post<PlatformApiKey>(
        '/system/api-keys',
        body: {'name': name},
        parse: (d) => PlatformApiKey.fromJson(d as Map<String, dynamic>),
      );

  Future<void> revokeApiKey(String id) => _api.post<void>(
        '/system/api-keys/$id/revoke',
        parse: (_) {},
      );

  /// Revoke + reissue under the same name; the result carries the NEW raw key.
  Future<PlatformApiKey> rotateApiKey(String id) => _api.post<PlatformApiKey>(
        '/system/api-keys/$id/rotate',
        parse: (d) => PlatformApiKey.fromJson(d as Map<String, dynamic>),
      );

  // ---- Cross-tenant: directory, support sessions, platform audit ----

  /// Platform-wide aggregates for the console list-page stat cards.
  Future<SystemStats> stats() => _api.get<SystemStats>(
        '/system/stats',
        parse: (d) => SystemStats.fromJson(d as Map<String, dynamic>),
      );

  /// Tenant directory for the console's cross-tenant picker. Server-side this
  /// is the (SYSTEM_ADMIN-gated) reuse of the retired portal's listing.
  Future<({List<SystemTenant> tenants, Pagination pagination})> tenants({
    String? search,
    String? status,
    int page = 1,
    int limit = 30,
  }) =>
      _api.get(
        '/system/tenants',
        query: {
          'page': page,
          'limit': limit,
          if (search != null && search.isNotEmpty) 'search': search,
          if (status != null && status.isNotEmpty) 'status': status,
        },
        parse: (d) {
          final m = d as Map<String, dynamic>;
          final list = (m['tenants'] as List? ?? const [])
              .whereType<Map<String, dynamic>>()
              .map(SystemTenant.fromJson)
              .toList();
          final pag = m['pagination'] as Map<String, dynamic>?;
          return (
            tenants: list,
            pagination: pag != null
                ? Pagination.fromJson(pag)
                : Pagination(
                    page: 1,
                    limit: list.length,
                    total: list.length,
                    totalPages: 1),
          );
        },
      );

  // ---- Store lifecycle (validated server-side by the shared service) ----

  /// ACTIVE/TRIAL → SUSPENDED. Staff of the store can no longer sign in; the
  /// reason is stored on the tenant and in the platform audit.
  Future<void> suspendTenant(String id, String reason) => _api.post<void>(
        '/system/tenants/$id/suspend',
        body: {'reason': reason},
        parse: (_) {},
      );

  /// SUSPENDED → ACTIVE.
  Future<void> reactivateTenant(String id) => _api.post<void>(
        '/system/tenants/$id/reactivate',
        parse: (_) {},
      );

  /// TRIAL → ACTIVE (ends the trial status early).
  Future<void> activateTenant(String id) => _api.post<void>(
        '/system/tenants/$id/activate',
        parse: (_) {},
      );

  // ---- Store onboarding (Add store, setup checklist, leads, agent keys) ----

  /// Create + fully provision a store (owner Auth account, seeded settings,
  /// tiers, tax rates, features, TRIAL status). Returns the tenant and the
  /// owner's temp password — shown ONCE; the server keeps only the Auth hash.
  /// Deliberately writes NO billing line: the store reads "Unconfigured" until
  /// staff save the Subscription tab.
  Future<({SystemTenant tenant, String tempPassword})> createTenant({
    required String name,
    required String slug,
    required String ownerName,
    required String ownerEmail,
    String? ownerPhone,
    String? leadId,
  }) =>
      _api.post(
        '/system/tenants',
        body: {
          'name': name,
          'slug': slug,
          'ownerName': ownerName,
          'ownerEmail': ownerEmail,
          if (ownerPhone != null && ownerPhone.isNotEmpty)
            'ownerPhone': ownerPhone,
          if (leadId != null && leadId.isNotEmpty) 'leadId': leadId,
        },
        parse: (d) {
          final m = d as Map<String, dynamic>;
          return (
            tenant: SystemTenant.fromJson(m['tenant'] as Map<String, dynamic>),
            tempPassword: (m['tempPassword'] ?? '').toString(),
          );
        },
      );

  /// Retry a store stuck in PENDING_SETUP (provisioning failed midway).
  /// Returns a FRESH temp password for the owner.
  Future<({SystemTenant tenant, String tempPassword})> reprovisionTenant(
          String id) =>
      _api.post(
        '/system/tenants/$id/reprovision',
        parse: (d) {
          final m = d as Map<String, dynamic>;
          return (
            tenant: SystemTenant.fromJson(m['tenant'] as Map<String, dynamic>),
            tempPassword: (m['tempPassword'] ?? '').toString(),
          );
        },
      );

  /// One store's onboarding checklist (the full staff view).
  Future<SetupStatus> tenantSetup(String tenantId) => _api.get<SetupStatus>(
        '/system/tenants/$tenantId/setup',
        parse: (d) => SetupStatus.fromJson(d as Map<String, dynamic>),
      );

  /// Leads — landing-page "Get started" rows plus applications shops filled in
  /// themselves from a link we sent.
  Future<List<SignupLead>> leads({String? search, String? status}) => _api.get(
        '/system/leads',
        query: {
          if (search != null && search.isNotEmpty) 'search': search,
          if (status != null && status.isNotEmpty) 'status': status,
        },
        parse: (d) => ((d as Map<String, dynamic>)['leads'] as List? ??
                const [])
            .whereType<Map<String, dynamic>>()
            .map(SignupLead.fromJson)
            .toList(),
      );

  Future<SignupLead> lead(String id) => _api.get<SignupLead>(
        '/system/leads/$id',
        parse: (d) => SignupLead.fromJson(d as Map<String, dynamic>),
      );

  /// Create a lead + its application link — "send the form to this shop".
  /// Everything is optional; a bare link is a perfectly good invite.
  Future<SignupLead> createLead({
    String? name,
    String? company,
    String? phone,
    String? email,
    String? businessType,
  }) =>
      _api.post<SignupLead>(
        '/system/leads',
        body: {
          if (name != null && name.isNotEmpty) 'name': name,
          if (company != null && company.isNotEmpty) 'company': company,
          if (phone != null && phone.isNotEmpty) 'phone': phone,
          if (email != null && email.isNotEmpty) 'email': email,
          if (businessType != null && businessType.isNotEmpty)
            'businessType': businessType,
        },
        parse: (d) => SignupLead.fromJson(d as Map<String, dynamic>),
      );

  /// Status, internal notes, the applicant-facing update, or turning the link
  /// off. `publicNote` is read by the shop on their link — keep it customer-safe.
  Future<SignupLead> updateLead(
    String id, {
    String? status,
    String? notes,
    String? publicNote,
    bool? tokenRevoked,
  }) =>
      _api.patch<SignupLead>(
        '/system/leads/$id',
        body: {
          if (status != null) 'status': status,
          if (notes != null) 'notes': notes,
          if (publicNote != null) 'publicNote': publicNote,
          if (tokenRevoked != null) 'tokenRevoked': tokenRevoked,
        },
        parse: (d) => SignupLead.fromJson(d as Map<String, dynamic>),
      );

  /// Issue the lead's application link — or mint a brand new one
  /// ([rotate] true), which kills the old URL. Also how a legacy lead created
  /// before links existed gets one.
  Future<SignupLead> issueLeadLink(String id, {bool rotate = false}) =>
      _api.post<SignupLead>(
        '/system/leads/$id/link',
        body: {'rotate': rotate},
        parse: (d) => SignupLead.fromJson(d as Map<String, dynamic>),
      );

  // ---- The application form (Console → Application form) -------------------

  Future<LeadForm> leadForm() => _api.get<LeadForm>(
        '/system/lead-form',
        parse: (d) => LeadForm.fromJson(d as Map<String, dynamic>),
      );

  Future<LeadForm> saveLeadForm(LeadForm form) => _api.put<LeadForm>(
        '/system/lead-form',
        body: {
          'title': form.title,
          'intro': form.intro,
          'successMessage': form.successMessage,
          'fields': [for (final f in form.fields) f.toJson()],
        },
        parse: (d) => LeadForm.fromJson(d as Map<String, dynamic>),
      );

  Future<LeadForm> resetLeadForm() => _api.post<LeadForm>(
        '/system/lead-form/reset',
        parse: (d) => LeadForm.fromJson(d as Map<String, dynamic>),
      );

  /// Mint a BYA agent key for one store. The `raw` on the result is the ONLY
  /// time the key is visible; it expires after [ttlHours] (max 7 days).
  Future<AgentKey> mintAgentKey(
    String tenantId, {
    required String name,
    int ttlHours = 72,
  }) =>
      _api.post<AgentKey>(
        '/system/tenants/$tenantId/agent-keys',
        body: {'name': name, 'ttlHours': ttlHours},
        parse: (d) => AgentKey.fromJson(d as Map<String, dynamic>),
      );

  Future<List<AgentKey>> agentKeys(String tenantId) => _api.get<List<AgentKey>>(
        '/system/tenants/$tenantId/agent-keys',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(AgentKey.fromJson)
            .toList(),
      );

  Future<void> revokeAgentKey(String id) => _api.post<void>(
        '/system/agent-keys/$id/revoke',
        parse: (_) {},
      );

  // ---- Platform image library + product photo assignment ----

  /// Merged cross-store picture pool: console uploads (source PLATFORM) plus
  /// every store's own images while the include-tenant-uploads flag is on.
  Future<List<LibraryImage>> imageLibrary({String? search}) =>
      _api.get<List<LibraryImage>>(
        '/system/image-library',
        query: {if (search != null && search.isNotEmpty) 'search': search},
        parse: (d) =>
            (((d as Map<String, dynamic>)['images']) as List? ?? const [])
                .whereType<Map<String, dynamic>>()
                .map(LibraryImage.fromJson)
                .toList(),
      );

  /// Upload into the PERMANENT platform set (survives the later switch-off of
  /// tenant-sourced images).
  Future<LibraryImage> uploadLibraryImage(
    Uint8List bytes,
    String filename, {
    String? mimeType,
    String? alt,
  }) {
    final form = FormData.fromMap({
      'file': MultipartFile.fromBytes(
        bytes,
        filename: filename,
        contentType: mimeType != null ? DioMediaType.parse(mimeType) : null,
      ),
      if (alt != null && alt.isNotEmpty) 'alt': alt,
    });
    return _api.post<LibraryImage>(
      '/system/image-library',
      body: form,
      parse: (d) => LibraryImage.fromJson(d as Map<String, dynamic>),
    );
  }

  /// Platform uploads only — tenant images belong to their store.
  Future<void> deleteLibraryImage(String id) =>
      _api.delete('/system/image-library/$id');

  /// Raise (or lower) one store's media limits. Absent field = leave as-is.
  Future<void> updateMediaQuota(
    String tenantId, {
    int? maxImages,
    int? maxBytes,
  }) =>
      _api.put<void>(
        '/system/tenants/$tenantId/media-quota',
        body: {
          if (maxImages != null) 'maxImages': maxImages,
          if (maxBytes != null) 'maxBytes': maxBytes,
        },
        parse: (_) {},
      );

  /// The "later" switch: whether store-uploaded images appear in the library.
  Future<bool> imageLibraryIncludesTenants() => _api.get<bool>(
        '/system/image-library-config',
        parse: (d) =>
            (d as Map<String, dynamic>)['includeTenantUploads'] != false,
      );

  Future<bool> setImageLibraryIncludesTenants(bool include) => _api.put<bool>(
        '/system/image-library-config',
        body: {'includeTenantUploads': include},
        parse: (d) =>
            (d as Map<String, dynamic>)['includeTenantUploads'] != false,
      );

  /// Remove a product's photo (same PUT the tenant editor uses, retargeted
  /// via the per-request acting header).
  Future<void> clearProductImage({
    required String tenantId,
    required String productId,
  }) =>
      _api.put<void>(
        '/products/$productId',
        headers: _acting(tenantId),
        body: {'image': null},
        parse: (_) {},
      );

  /// Server-side COPY + assign: the object is copied into the store's own
  /// media library and the product points at its copy (a direct cross-store
  /// URL would break when the source store deletes that media). Returns the
  /// product's new image URL.
  Future<String> assignProductImage({
    required String tenantId,
    required String productId,
    required LibraryImage image,
  }) =>
      _api.post<String>(
        '/system/tenants/$tenantId/products/$productId/image',
        body: {
          'source': image.tenantId == null ? 'PLATFORM' : 'TENANT',
          'mediaId': image.id,
          if (image.tenantId != null) 'tenantId': image.tenantId,
        },
        parse: (d) => ((d as Map<String, dynamic>)['url'] ?? '').toString(),
      );

  // ---- Platform staff (atomic RBAC: section × read/edit/delete) ----

  Future<List<PlatformStaff>> staffList() => _api.get<List<PlatformStaff>>(
        '/system/staff',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(PlatformStaff.fromJson)
            .toList(),
      );

  /// Own console access — the shell renders the sidebar from it.
  Future<MyStaffAccess> staffMe() => _api.get<MyStaffAccess>(
        '/system/staff/me',
        parse: (d) => MyStaffAccess.fromJson(d as Map<String, dynamic>),
      );

  /// Create a staff member. Temp password returned exactly once; first login
  /// forces a change. New staff are homed on the creator's own tenant.
  Future<({PlatformStaff staff, String tempPassword})> createStaff({
    required String name,
    required String email,
    required bool superuser,
    required Map<String, Map<String, bool>> grants,
  }) =>
      _api.post(
        '/system/staff',
        body: {
          'name': name,
          'email': email,
          'superuser': superuser,
          'grants': grants,
        },
        parse: (d) {
          final m = d as Map<String, dynamic>;
          return (
            staff: PlatformStaff.fromJson(m['staff'] as Map<String, dynamic>),
            tempPassword: (m['tempPassword'] ?? '').toString(),
          );
        },
      );

  /// Grants replace wholesale when sent. Editing your OWN row is rejected
  /// server-side (no self-lockout, no self-privilege games).
  Future<PlatformStaff> updateStaff(
    String uid, {
    String? name,
    bool? superuser,
    Map<String, Map<String, bool>>? grants,
    bool? isActive,
  }) =>
      _api.patch<PlatformStaff>(
        '/system/staff/$uid',
        body: {
          if (name != null) 'name': name,
          if (superuser != null) 'superuser': superuser,
          if (grants != null) 'grants': grants,
          if (isActive != null) 'isActive': isActive,
        },
        parse: (d) => PlatformStaff.fromJson(d as Map<String, dynamic>),
      );

  /// Bring an ORIGINAL operator under managed RBAC (creates their registry
  /// row; grants apply from that moment). Self-adopt only as superuser.
  Future<PlatformStaff> adoptStaff(
    String uid, {
    required bool superuser,
    required Map<String, Map<String, bool>> grants,
    String? name,
  }) =>
      _api.post<PlatformStaff>(
        '/system/staff/$uid/adopt',
        body: {
          'superuser': superuser,
          'grants': grants,
          if (name != null && name.isNotEmpty) 'name': name,
        },
        parse: (d) => PlatformStaff.fromJson(d as Map<String, dynamic>),
      );

  /// Keep the person, drop platform access (SYSTEM_ADMIN → ADMIN of their home
  /// store, tokens revoked immediately).
  Future<void> revokePlatformAccess(String uid) => _api.post<void>(
        '/system/staff/$uid/revoke',
        parse: (_) {},
      );

  /// Delete the account outright — Auth user, store user doc, registry row.
  /// Irreversible; the server refuses your own account and the last one left.
  Future<void> deleteStaffAccount(String uid) =>
      _api.delete('/system/staff/$uid');

  Future<({String tempPassword, String email, String name})>
      resetStaffPassword(String uid) => _api.post(
            '/system/staff/$uid/reset-password',
            parse: (d) {
              final m = d as Map<String, dynamic>;
              return (
                tempPassword: (m['tempPassword'] ?? '').toString(),
                email: (m['email'] ?? '').toString(),
                name: (m['name'] ?? '').toString(),
              );
            },
          );

  /// One store's products via the per-request acting header (no console
  /// retarget). The /products envelope hands `data` (the list) to parse.
  Future<List<Product>> storeProducts(String tenantId, {int limit = 500}) =>
      _api.get<List<Product>>(
        '/products',
        headers: _acting(tenantId),
        query: {'limit': limit, 'isActive': 'all'},
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Product.fromJson)
            .toList(),
      );

  /// Start acting on [tenantId]. The server writes the session row + platform
  /// audit; the actual retargeting is the `x-acting-tenant` header, which
  /// ActingTenantController flips on after this succeeds.
  Future<SupportSession> supportStart({
    required String tenantId,
    required String reason,
    required String mode,
  }) =>
      _api.post<SupportSession>(
        '/system/support/start',
        body: {'tenantId': tenantId, 'reason': reason, 'mode': mode},
        parse: (d) => SupportSession.fromJson(d as Map<String, dynamic>),
      );

  /// End the operator's active session (idempotent — null when none was open).
  Future<SupportSession?> supportStop() => _api.post<SupportSession?>(
        '/system/support/stop',
        parse: (d) =>
            d == null ? null : SupportSession.fromJson(d as Map<String, dynamic>),
      );

  /// The operator's active session, or null. Doubles as the boot-time restore
  /// source, so a mid-session page refresh keeps acting on the same tenant.
  Future<SupportSession?> supportStatus() => _api.get<SupportSession?>(
        '/system/support/status',
        parse: (d) =>
            d == null ? null : SupportSession.fromJson(d as Map<String, dynamic>),
      );

  // ---- Device assignments (our hardware, out with a store) ----

  /// Everything one store is holding (and has held) — newest first, with
  /// anything still out ranked above closed rows.
  Future<List<TenantDevice>> storeDevices(String tenantId) =>
      _api.get<List<TenantDevice>>(
        '/system/tenants/$tenantId/devices',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(TenantDevice.fromJson)
            .toList(),
      );

  /// The whole fleet across every store, each row carrying its store's name —
  /// the "who has serial X?" search. [search] matches serial, asset tag,
  /// brand, model, type, location, receiver and store name.
  Future<List<TenantDevice>> allDevices({String? search, String? status}) =>
      _api.get<List<TenantDevice>>(
        '/system/devices',
        query: {
          if (search != null && search.isNotEmpty) 'search': search,
          if (status != null && status.isNotEmpty) 'status': status,
        },
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(TenantDevice.fromJson)
            .toList(),
      );

  /// Record a handover. Everything but [type] and [brand] is optional;
  /// `assignedAt` defaults to now server-side so "since when" is never blank.
  Future<TenantDevice> assignDevice(
    String tenantId,
    DeviceDraft draft,
  ) =>
      _api.post<TenantDevice>(
        '/system/tenants/$tenantId/devices',
        body: draft.toJson(),
        parse: (d) => TenantDevice.fromJson(d as Map<String, dynamic>),
      );

  /// Edit an assignment, or close it out — sending a non-ASSIGNED [status]
  /// stamps the return date server-side (and re-opening clears it).
  Future<TenantDevice> updateDevice(String deviceId, DeviceDraft draft) =>
      _api.patch<TenantDevice>(
        '/system/devices/$deviceId',
        body: draft.toJson(),
        parse: (d) => TenantDevice.fromJson(d as Map<String, dynamic>),
      );

  /// Only for a row recorded in error — a device coming back is a status
  /// change, so the history survives.
  Future<void> deleteDevice(String deviceId) =>
      _api.delete('/system/devices/$deviceId');

  /// Upload one piece of handover evidence and get its public URL back.
  ///
  /// This does NOT go to the store's media library: evidence lands on a
  /// platform-owned path, so it never appears on the store's Media page and a
  /// store admin cannot delete the proof of what they were given. Images only
  /// — the server rejects anything else with a 400.
  Future<String> uploadDevicePhoto(
    Uint8List bytes,
    String filename, {
    String? mimeType,
    String? tenantId,
  }) {
    final form = FormData.fromMap({
      'file': MultipartFile.fromBytes(
        bytes,
        filename: filename,
        contentType: mimeType != null ? DioMediaType.parse(mimeType) : null,
      ),
      if (tenantId != null && tenantId.isNotEmpty) 'tenantId': tenantId,
    });
    return _api.post<String>(
      '/system/devices/photo',
      body: form,
      parse: (d) => ((d as Map<String, dynamic>)['url'] ?? '').toString(),
    );
  }

  // ---- Marketplace (which stores Asetena may see) ----

  /// Every live store with its publish state — including the unpublished ones,
  /// because the section's job is to answer "who is NOT on the marketplace?".
  Future<({List<MarketplaceStore> stores, int publishedCount, int storeCount})>
      marketplaceStores() => _api.get(
            '/system/marketplace',
            parse: (d) {
              final m = (d as Map<String, dynamic>?) ?? const {};
              return (
                stores:
                    asMapList(m['stores']).map(MarketplaceStore.fromJson).toList(),
                publishedCount: asInt(m['publishedCount']),
                storeCount: asInt(m['storeCount']),
              );
            },
          );

  /// One store's listing plus its menu as Asetena sees it (hidden dishes
  /// included and flagged, so staff can put one back).
  Future<MarketplaceDetail> marketplaceDetail(String tenantId) =>
      _api.get<MarketplaceDetail>(
        '/system/tenants/$tenantId/marketplace',
        parse: (d) => MarketplaceDetail.fromJson(d as Map<String, dynamic>),
      );

  /// Publish/unpublish, edit the listing, or change what is held back.
  ///
  /// Only the keys passed are written, so flipping the toggle cannot clobber
  /// the listing — but the hidden lists are sent WHOLE: a shorter list is how a
  /// dish is put back, which is why there is no separate "unhide" call.
  Future<MarketplaceListing> saveMarketplace(
    String tenantId, {
    bool? isDiscoverable,
    Object? area = _unset,
    Object? city = _unset,
    Object? region = _unset,
    Object? lat = _unset,
    Object? lng = _unset,
    Object? deliveryRadiusKm = _unset,
    List<String>? serviceAreas,
    Object? prepTimeMins = _unset,
    Object? deliveryFeePesewas = _unset,
    Object? minOrderPesewas = _unset,
    Object? rating = _unset,
    List<String>? hiddenProductIds,
    List<String>? hiddenCategoryIds,
  }) =>
      _api.put<MarketplaceListing>(
        '/system/tenants/$tenantId/marketplace',
        body: {
          if (isDiscoverable != null) 'isDiscoverable': isDiscoverable,
          if (area != _unset) 'area': area,
          if (city != _unset) 'city': city,
          if (region != _unset) 'region': region,
          if (lat != _unset) 'lat': lat,
          if (lng != _unset) 'lng': lng,
          if (deliveryRadiusKm != _unset) 'deliveryRadiusKm': deliveryRadiusKm,
          if (serviceAreas != null) 'serviceAreas': serviceAreas,
          if (prepTimeMins != _unset) 'prepTimeMins': prepTimeMins,
          if (deliveryFeePesewas != _unset) 'deliveryFeePesewas': deliveryFeePesewas,
          if (minOrderPesewas != _unset) 'minOrderPesewas': minOrderPesewas,
          if (rating != _unset) 'rating': rating,
          if (hiddenProductIds != null) 'hiddenProductIds': hiddenProductIds,
          if (hiddenCategoryIds != null) 'hiddenCategoryIds': hiddenCategoryIds,
        },
        parse: (d) => MarketplaceListing.fromJson(d as Map<String, dynamic>),
      );

  /// Publish or unpublish several stores in one go.
  Future<int> bulkSetMarketplace(List<String> tenantIds, bool isDiscoverable) =>
      _api.post<int>(
        '/system/marketplace/bulk',
        body: {'tenantIds': tenantIds, 'isDiscoverable': isDiscoverable},
        parse: (d) => asInt((d as Map<String, dynamic>?)?['updated']),
      );

  /// Platform audit log (top-level, both eras: retired-portal rows and in-app
  /// console rows), newest first.
  Future<({List<PlatformAuditEntry> logs, Pagination pagination})> auditLogs({
    String? category,
    String? tenantId,
    String? actor,
    int page = 1,
    int limit = 50,
  }) =>
      _api.get(
        '/system/audit',
        query: {
          'page': page,
          'limit': limit,
          if (category != null && category.isNotEmpty) 'category': category,
          if (tenantId != null && tenantId.isNotEmpty) 'tenantId': tenantId,
          if (actor != null && actor.isNotEmpty) 'actor': actor,
        },
        parse: (d) {
          final m = d as Map<String, dynamic>;
          final list = (m['logs'] as List? ?? const [])
              .whereType<Map<String, dynamic>>()
              .map(PlatformAuditEntry.fromJson)
              .toList();
          final pag = m['pagination'] as Map<String, dynamic>?;
          return (
            logs: list,
            pagination: pag != null
                ? Pagination.fromJson(pag)
                : Pagination(
                    page: 1,
                    limit: list.length,
                    total: list.length,
                    totalPages: 1),
          );
        },
      );
}

/// One piece of OUR hardware, out with a store.
///
/// This is an ASSIGNMENT, not an asset record: the device register (purchase,
/// warranty, depreciation) is managed elsewhere — [assetTag] is the seam back
/// to it. One row per physical unit, so a serial, a condition and a return
/// date stay attached to the thing they describe.
class TenantDevice {
  const TenantDevice({
    required this.id,
    required this.tenantId,
    required this.type,
    required this.brand,
    required this.status,
    this.model,
    this.color,
    this.serialNumber,
    this.assetTag,
    this.condition,
    this.assignedAt,
    this.returnedAt,
    this.assignedToName,
    this.assignedToPhone,
    this.location,
    this.amount,
    this.otherSpecs,
    this.note,
    this.photoUrls = const [],
    this.tenantName,
    this.tenantSlug,
  });

  final String id;
  final String tenantId;

  /// LAPTOP | DESKTOP | TABLET | PHONE | PRINTER | SCANNER | MONITOR |
  /// CASH_DRAWER | ROUTER | OTHER.
  final String type;
  final String brand;

  /// ASSIGNED | RETURNED | LOST | DAMAGED. Only ASSIGNED is "out there".
  final String status;
  final String? model;
  final String? color;
  final String? serialNumber;
  final String? assetTag;
  final String? condition; // NEW | GOOD | FAIR | POOR
  final DateTime? assignedAt;
  final DateTime? returnedAt;
  final String? assignedToName;
  final String? assignedToPhone;
  final String? location;
  final double? amount; // GHS value of the unit, when the register carries one
  final String? otherSpecs;
  final String? note;

  /// Handover evidence — public URLs of photos of the unit as it was given
  /// over. Stored platform-side, so the store can neither see nor delete them.
  final List<String> photoUrls;

  /// Set only on the fleet-wide list, which joins each row to its store.
  final String? tenantName;
  final String? tenantSlug;

  bool get isOut => status == 'ASSIGNED';

  /// "HP EliteBook" — what an operator scans the list for.
  String get title =>
      [brand, model].where((s) => s != null && s.isNotEmpty).join(' ');

  static const typeLabels = {
    'LAPTOP': 'Laptop',
    'DESKTOP': 'Desktop computer',
    'TABLET': 'Tablet',
    'PHONE': 'Phone',
    'PRINTER': 'Printer',
    'SCANNER': 'Scanner',
    'MONITOR': 'Monitor',
    'CASH_DRAWER': 'Cash drawer',
    'ROUTER': 'Router / MiFi',
    'OTHER': 'Other',
  };

  static const statusLabels = {
    'ASSIGNED': 'With store',
    'RETURNED': 'Returned',
    'LOST': 'Lost',
    'DAMAGED': 'Damaged',
  };

  String get typeLabel => typeLabels[type] ?? type;
  String get statusLabel => statusLabels[status] ?? status;

  factory TenantDevice.fromJson(Map<String, dynamic> json) => TenantDevice(
        id: (json['id'] ?? '').toString(),
        tenantId: (json['tenantId'] ?? '').toString(),
        type: (json['type'] ?? 'OTHER').toString(),
        brand: (json['brand'] ?? '').toString(),
        status: (json['status'] ?? 'ASSIGNED').toString(),
        model: asStringOrNull(json['model']),
        color: asStringOrNull(json['color']),
        serialNumber: asStringOrNull(json['serialNumber']),
        assetTag: asStringOrNull(json['assetTag']),
        condition: asStringOrNull(json['condition']),
        assignedAt: asDateOrNull(json['assignedAt']),
        returnedAt: asDateOrNull(json['returnedAt']),
        assignedToName: asStringOrNull(json['assignedToName']),
        assignedToPhone: asStringOrNull(json['assignedToPhone']),
        location: asStringOrNull(json['location']),
        amount: asDoubleOrNull(json['amount']),
        otherSpecs: asStringOrNull(json['otherSpecs']),
        note: asStringOrNull(json['note']),
        photoUrls: (json['photoUrls'] as List? ?? const [])
            .map((u) => u.toString())
            .where((u) => u.isNotEmpty)
            .toList(),
        tenantName: asStringOrNull(json['tenantName']),
        tenantSlug: asStringOrNull(json['tenantSlug']),
      );
}

/// The fields the device editor sends. Every value is optional on update —
/// an omitted key means "leave it alone" (the server patches by key).
class DeviceDraft {
  const DeviceDraft({
    this.type,
    this.brand,
    this.model,
    this.color,
    this.serialNumber,
    this.assetTag,
    this.status,
    this.condition,
    this.assignedAt,
    this.returnedAt,
    this.assignedToName,
    this.assignedToPhone,
    this.location,
    this.amount,
    this.sendAmount = false,
    this.otherSpecs,
    this.note,
    this.photoUrls,
  });

  final String? type;
  final String? brand;
  final String? model;
  final String? color;
  final String? serialNumber;
  final String? assetTag;
  final String? status;
  final String? condition;
  final DateTime? assignedAt;
  final DateTime? returnedAt;
  final String? assignedToName;
  final String? assignedToPhone;
  final String? location;
  final double? amount;

  /// Send `amount` even when it is null — the only way to CLEAR a value the
  /// editor emptied (an absent key means "keep what's stored").
  final bool sendAmount;
  final String? otherSpecs;
  final String? note;

  /// The FULL evidence list — the server replaces what it has, so sending a
  /// shorter list is how a photo is removed. Null leaves the photos alone.
  final List<String>? photoUrls;

  /// Closing an assignment out — the server stamps the return date.
  static DeviceDraft statusOnly(String status) => DeviceDraft(status: status);

  Map<String, dynamic> toJson() => {
        if (type != null) 'type': type,
        if (brand != null) 'brand': brand,
        if (model != null) 'model': model,
        if (color != null) 'color': color,
        if (serialNumber != null) 'serialNumber': serialNumber,
        if (assetTag != null) 'assetTag': assetTag,
        if (status != null) 'status': status,
        if (condition != null) 'condition': condition,
        if (assignedAt != null) 'assignedAt': assignedAt!.toIso8601String(),
        if (returnedAt != null) 'returnedAt': returnedAt!.toIso8601String(),
        if (assignedToName != null) 'assignedToName': assignedToName,
        if (assignedToPhone != null) 'assignedToPhone': assignedToPhone,
        if (location != null) 'location': location,
        if (sendAmount || amount != null) 'amount': amount,
        if (otherSpecs != null) 'otherSpecs': otherSpecs,
        if (note != null) 'note': note,
        if (photoUrls != null) 'photoUrls': photoUrls,
      };
}

/// `GET /api/system/whatsapp-gateway` — central waapi gateway (token masked)
/// plus the acting tenant's instance state and per-tenant overrides.
class WhatsappAdminBundle {
  const WhatsappAdminBundle({
    required this.centralEnabled,
    required this.centralResellPrice,
    required this.centralBaseCost,
    required this.hasToken,
    required this.tenantEnabled,
    required this.transactionalEnabled,
    this.maskedToken,
    this.instanceId,
    this.connectedNumber,
    this.status,
    this.resellPriceOverride,
    this.dailyCapOverride,
    this.quietHoursStart,
    this.quietHoursEnd,
    this.maxFailureRatePercent,
  });

  final bool centralEnabled;
  final double centralResellPrice;
  final double centralBaseCost;
  final bool hasToken;
  final String? maskedToken;
  final bool tenantEnabled;
  final bool transactionalEnabled;
  final String? instanceId;
  final String? connectedNumber;
  final String? status; // CONNECTED | DISCONNECTED | null
  final double? resellPriceOverride;
  final int? dailyCapOverride;
  final int? quietHoursStart;
  final int? quietHoursEnd;
  final double? maxFailureRatePercent;

  bool get provisioned => instanceId != null && instanceId!.isNotEmpty;
  bool get connected => status == 'CONNECTED';

  factory WhatsappAdminBundle.fromJson(Map<String, dynamic> json) {
    final central = (json['central'] as Map<String, dynamic>?) ?? const {};
    final tenant = (json['tenant'] as Map<String, dynamic>?) ?? const {};
    final quiet = tenant['whatsappQuietHours'] as Map<String, dynamic>?;
    return WhatsappAdminBundle(
      centralEnabled: central['isEnabled'] == true,
      centralResellPrice: asDouble(central['resellPrice']),
      centralBaseCost: asDouble(central['baseCost']),
      hasToken: central['hasToken'] == true,
      maskedToken: asStringOrNull(central['apiToken']),
      tenantEnabled: tenant['whatsappEnabled'] == true,
      transactionalEnabled: tenant['whatsappTransactionalEnabled'] == true,
      instanceId: asStringOrNull(tenant['waapiInstanceId']),
      connectedNumber: asStringOrNull(tenant['waapiConnectedNumber']),
      status: asStringOrNull(tenant['waapiStatus']),
      resellPriceOverride:
          asDoubleOrNull(tenant['whatsappResellPriceOverride']),
      dailyCapOverride: tenant['whatsappDailyCapOverride'] == null
          ? null
          : asInt(tenant['whatsappDailyCapOverride']),
      quietHoursStart: quiet == null ? null : asInt(quiet['start']),
      quietHoursEnd: quiet == null ? null : asInt(quiet['end']),
      maxFailureRatePercent:
          asDoubleOrNull(tenant['whatsappMaxFailureRatePercent']),
    );
  }
}

/// A platform API key as the console sees it: fingerprint + status, never the
/// hash. [raw] is non-null ONLY on the create/rotate response.
class PlatformApiKey {
  const PlatformApiKey({
    required this.id,
    required this.name,
    required this.fingerprint,
    this.createdAt,
    this.createdBy,
    this.lastUsedAt,
    this.raw,
  });

  final String id;
  final String name;
  final String fingerprint;
  final DateTime? createdAt;
  final String? createdBy;
  final DateTime? lastUsedAt;
  final String? raw;

  factory PlatformApiKey.fromJson(Map<String, dynamic> json) => PlatformApiKey(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        fingerprint: (json['fingerprint'] ?? '').toString(),
        createdAt: asDateOrNull(json['createdAt']),
        createdBy: asStringOrNull(json['createdBy']),
        lastUsedAt: asDateOrNull(json['lastUsedAt']),
        raw: asStringOrNull(json['raw']),
      );
}

/// One lead — a shop that asked to join, either through the landing page's
/// "Get started" popup or by being sent an application link from the console.
///
/// Every lead owns an unguessable [token]: its application link
/// (`/apply/{token}`), where the shop fills in the full store application and
/// afterwards watches its own status. [answers] holds whatever they sent,
/// keyed by form-field id.
class SignupLead {
  const SignupLead({
    required this.id,
    required this.name,
    required this.company,
    required this.phone,
    required this.businessType,
    required this.status,
    this.email,
    this.notes,
    this.publicNote,
    this.token,
    this.tokenRevoked = false,
    this.answers,
    this.attachments = const [],
    this.submitted = false,
    this.submittedAt,
    this.openedAt,
    this.source = 'LANDING',
    this.convertedTenantId,
    this.createdAt,
  });

  final String id;
  final String name;
  final String company;
  final String phone;
  final String? email;
  final String businessType;
  final String status;

  /// Internal sales notes — never shown to the applicant.
  final String? notes;

  /// A short update the APPLICANT sees on their link.
  final String? publicNote;

  final String? token;
  final bool tokenRevoked;

  /// Submitted answers keyed by form-field id (null until they send the form).
  final Map<String, dynamic>? answers;

  /// Files the shop sent — menu photos, price lists. The whole point of the
  /// menu section: this is what saves the onboarding team typing a menu.
  final List<LeadAttachment> attachments;
  final bool submitted;
  final DateTime? submittedAt;

  /// First time the applicant opened their link — how you tell "never looked"
  /// from "looked and stalled".
  final DateTime? openedAt;

  /// LANDING = the "Get started" popup, INVITE = a link created in the console.
  final String source;
  final String? convertedTenantId;
  final DateTime? createdAt;

  bool get hasLink => (token ?? '').isNotEmpty && !tokenRevoked;
  bool get isConverted => status == 'CONVERTED';

  /// Best display name for the row.
  String get title => company.isNotEmpty
      ? company
      : name.isNotEmpty
          ? name
          : 'Unnamed lead';

  /// The applicant's own progress, in one word, for the console list.
  String get progressLabel {
    if (isConverted) return 'Converted';
    if (submitted) return 'Form completed';
    if (openedAt != null) return 'Opened, not sent';
    return 'Not started';
  }

  factory SignupLead.fromJson(Map<String, dynamic> json) => SignupLead(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        company: (json['company'] ?? '').toString(),
        phone: (json['phone'] ?? '').toString(),
        email: asStringOrNull(json['email']),
        businessType: (json['businessType'] ?? '').toString(),
        status: (json['status'] ?? 'NEW').toString(),
        notes: asStringOrNull(json['notes']),
        publicNote: asStringOrNull(json['publicNote']),
        token: asStringOrNull(json['token']),
        tokenRevoked: json['tokenRevoked'] == true,
        answers: json['answers'] is Map
            ? Map<String, dynamic>.from(json['answers'] as Map)
            : null,
        attachments: (json['attachments'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(LeadAttachment.fromJson)
            .toList(),
        submitted: json['submitted'] == true,
        submittedAt: asDateOrNull(json['submittedAt']),
        openedAt: asDateOrNull(json['openedAt']),
        source: (json['source'] ?? 'LANDING').toString(),
        convertedTenantId: asStringOrNull(json['convertedTenantId']),
        createdAt: asDateOrNull(json['createdAt']),
      );
}

/// A tenant-scoped, expiring BYA agent key. [raw] is set only on the mint
/// response — the server stores a hash and can never show it again.
class AgentKey {
  const AgentKey({
    required this.id,
    required this.name,
    required this.tenantId,
    required this.fingerprint,
    required this.expired,
    this.expiresAt,
    this.createdAt,
    this.createdBy,
    this.lastUsedAt,
    this.raw,
  });

  final String id;
  final String name;
  final String tenantId;
  final String fingerprint;
  final bool expired;
  final DateTime? expiresAt;
  final DateTime? createdAt;
  final String? createdBy;
  final DateTime? lastUsedAt;
  final String? raw;

  factory AgentKey.fromJson(Map<String, dynamic> json) => AgentKey(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        tenantId: (json['tenantId'] ?? '').toString(),
        fingerprint: (json['fingerprint'] ?? '').toString(),
        expired: json['expired'] == true,
        expiresAt: asDateOrNull(json['expiresAt']),
        createdAt: asDateOrNull(json['createdAt']),
        createdBy: asStringOrNull(json['createdBy']),
        lastUsedAt: asDateOrNull(json['lastUsedAt']),
        raw: asStringOrNull(json['raw']),
      );
}

/// One GoFoodBase staff member and their atomic grants
/// (section → {read, edit, delete}).
class PlatformStaff {
  const PlatformStaff({
    required this.uid,
    required this.name,
    required this.email,
    required this.isActive,
    required this.superuser,
    required this.grants,
    required this.managed,
    this.homeTenantSlug,
    this.homeIsPlatform = false,
    this.createdAt,
    this.createdBy,
    this.lastLoginAt,
  });

  final String uid;
  final String name;
  final String email;
  final bool isActive;
  final bool superuser;
  final Map<String, Map<String, bool>> grants;

  /// false = original operator (implicit full access, no registry row yet).
  final bool managed;
  final String? homeTenantSlug;

  /// true = their login lives on the platform's own tenant (where it belongs).
  /// false = a legacy account still homed inside a customer store, which is why
  /// "remove access" behaves differently for the two — see [PlatformStaff] use
  /// in staff_page.dart.
  final bool homeIsPlatform;
  final DateTime? createdAt;
  final String? createdBy;
  final DateTime? lastLoginAt;

  int get sectionCount =>
      grants.entries.where((e) => e.value.values.any((v) => v)).length;

  static Map<String, Map<String, bool>> parseGrants(dynamic raw) => {
        for (final e in ((raw as Map<String, dynamic>?) ?? const {}).entries)
          e.key: {
            for (final a
                in ((e.value as Map<String, dynamic>?) ?? const {}).entries)
              a.key: a.value == true,
          },
      };

  factory PlatformStaff.fromJson(Map<String, dynamic> json) => PlatformStaff(
        uid: (json['uid'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        email: (json['email'] ?? '').toString(),
        isActive: json['isActive'] != false,
        superuser: json['superuser'] == true,
        grants: parseGrants(json['grants']),
        managed: json['managed'] != false,
        homeTenantSlug: asStringOrNull(json['homeTenantSlug']),
        homeIsPlatform: json['homeIsPlatform'] == true,
        createdAt: asDateOrNull(json['createdAt']),
        createdBy: asStringOrNull(json['createdBy']),
        lastLoginAt: asDateOrNull(json['lastLoginAt']),
      );
}

/// The signed-in operator's own console access (GET /system/staff/me).
class MyStaffAccess {
  const MyStaffAccess({
    required this.superuser,
    required this.isActive,
    required this.managed,
    required this.grants,
    required this.sections,
  });

  final bool superuser;
  final bool isActive;

  /// false = legacy operator with no platform_staff doc (implicit superuser).
  final bool managed;
  final Map<String, Map<String, bool>> grants;
  final List<String> sections;

  /// null = everything readable (superuser/legacy). Otherwise the set of
  /// sections with a read grant — the sidebar filter input.
  Set<String>? get readableSections => superuser
      ? null
      : {
          for (final e in grants.entries)
            if (e.value['read'] == true) e.key,
        };

  factory MyStaffAccess.fromJson(Map<String, dynamic> json) => MyStaffAccess(
        superuser: json['superuser'] == true,
        isActive: json['isActive'] != false,
        managed: json['managed'] == true,
        grants: PlatformStaff.parseGrants(json['grants']),
        sections: [
          for (final s in (json['sections'] as List? ?? const [])) s.toString(),
        ],
      );
}

/// One row of the platform image library — PLATFORM uploads or a tenant's own
/// media, distinguished by [tenantId] (null = platform upload).
class LibraryImage {
  const LibraryImage({
    required this.id,
    required this.url,
    required this.name,
    required this.source,
    this.alt,
    this.tenantId,
    this.createdAt,
  });

  final String id;
  final String url;
  final String name;
  final String? alt;

  /// 'PLATFORM' or the source store's slug.
  final String source;
  final String? tenantId;
  final DateTime? createdAt;

  bool get isPlatform => tenantId == null;

  factory LibraryImage.fromJson(Map<String, dynamic> json) => LibraryImage(
        id: (json['id'] ?? '').toString(),
        url: (json['url'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        alt: asStringOrNull(json['alt']),
        source: (json['source'] ?? 'PLATFORM').toString(),
        tenantId: asStringOrNull(json['tenantId']),
        createdAt: asDateOrNull(json['createdAt']),
      );
}

/// Platform-wide aggregates across every store (`GET /api/system/stats`).
class SystemStats {
  const SystemStats({
    required this.storeCount,
    required this.onSubscription,
    required this.onTrial,
    required this.needsAttention,
    this.onExtension = 0,
    this.owedOnExtension = 0,
    required this.monthlyValue,
    required this.payoutPending,
    required this.payoutLifetimePaid,
    required this.storesWithPending,
    required this.smsBalance,
    required this.smsSpent,
    required this.smsMessages,
    required this.fundedStores,
    required this.devicesOut,
    required this.devicesTotal,
    required this.devicesReturned,
    required this.devicesUnaccounted,
    required this.storesHoldingDevices,
    required this.devicesOutValue,
  });

  final int storeCount;
  final int onSubscription;
  final int onTrial;
  final int needsAttention;

  /// Stores given more time to pay, and what they owe between them (GHS).
  final int onExtension;
  final double owedOnExtension;
  final double monthlyValue; // GHS/month summed across subscribed stores
  final double payoutPending; // GHS across all stores
  final double payoutLifetimePaid; // GHS
  final int storesWithPending;
  final double smsBalance; // GHS across all wallets
  final double smsSpent; // GHS
  final int smsMessages;
  final int fundedStores;

  /// Our hardware: units currently out with a store, every unit ever recorded,
  /// units back with us, units lost/damaged, and how many stores hold at least
  /// one. [devicesOutValue] is the GHS value of what is out there.
  final int devicesOut;
  final int devicesTotal;
  final int devicesReturned;
  final int devicesUnaccounted;
  final int storesHoldingDevices;
  final double devicesOutValue;

  factory SystemStats.fromJson(Map<String, dynamic> json) {
    final sub = (json['subscription'] as Map<String, dynamic>?) ?? const {};
    final pay = (json['payouts'] as Map<String, dynamic>?) ?? const {};
    final sms = (json['sms'] as Map<String, dynamic>?) ?? const {};
    final dev = (json['devices'] as Map<String, dynamic>?) ?? const {};
    return SystemStats(
      storeCount: asInt(json['storeCount']),
      onSubscription: asInt(sub['onSubscription']),
      onTrial: asInt(sub['onTrial']),
      needsAttention: asInt(sub['needsAttention']),
      onExtension: asInt(sub['onExtension']),
      owedOnExtension: asInt(sub['owedCents']) / 100,
      monthlyValue: asInt(sub['monthlyValueCents']) / 100,
      payoutPending: asInt(pay['pendingCents']) / 100,
      payoutLifetimePaid: asInt(pay['lifetimePaidCents']) / 100,
      storesWithPending: asInt(pay['storesWithPending']),
      smsBalance: asInt(sms['balanceCents']) / 100,
      smsSpent: asInt(sms['spentCents']) / 100,
      smsMessages: asInt(sms['messages']),
      fundedStores: asInt(sms['fundedStores']),
      devicesOut: asInt(dev['assigned']),
      devicesTotal: asInt(dev['total']),
      devicesReturned: asInt(dev['returned']),
      devicesUnaccounted: asInt(dev['unaccounted']),
      storesHoldingDevices: asInt(dev['storesHolding']),
      devicesOutValue: asDouble(dev['assignedValue']),
    );
  }
}

/// One row of the console's tenant directory, including the billing STATE the
/// server derives with the same pure function the enforcement guard uses — so
/// the Stores list's chips can never disagree with what the store experiences.
class SystemTenant {
  const SystemTenant({
    required this.id,
    required this.slug,
    required this.name,
    required this.status,
    required this.ownerEmail,
    required this.userCount,
    this.activeUserCount = 0,
    required this.productCount,
    required this.branchCount,
    this.billingMonthlyPrice,
    this.billingMinMonths,
    this.payoutPending = 0,
    this.payoutLifetimePaid = 0,
    this.smsWalletBalance = 0,
    this.smsWalletSpent = 0,
    this.smsMessages = 0,
    this.deviceCount = 0,
    this.devicesAssigned = 0,
    this.mediaImages = 0,
    this.mediaBytes = 0,
    this.mediaMaxImages = 50,
    this.mediaMaxBytes = 2147483648,
    this.phone,
    this.address,
    this.city,
    this.country,
    this.createdAt,
    this.suspendedAt,
    required this.billingConfigured,
    required this.billingWarning,
    required this.billingInGrace,
    required this.billingBlocked,
    this.billingDaysLeft,
    this.billingMode,
    this.billingExpiresAt,
    this.billingOnExtension = false,
    this.billingExtensionUntil,
    this.billingOwedFrom,
    this.billingOwed,
    this.lastActivityAt,
    this.planName,
  });

  final String id;
  final String slug;
  final String name;
  final String status;
  final String ownerEmail;

  /// Everyone in the store's own Users list — staff added in the app included,
  /// which the platform's email-lookup index never knew about.
  final int userCount;

  /// …minus anyone explicitly deactivated.
  final int activeUserCount;
  final int productCount;
  final int branchCount;
  final bool billingConfigured;
  final bool billingWarning; // inside the warn window ("renewal due")
  final bool billingInGrace;
  final bool billingBlocked;
  final int? billingDaysLeft;
  final String? billingMode; // TRIAL | SUBSCRIPTION | null
  final DateTime? billingExpiresAt;

  /// More time to pay, agreed by staff: still working, not paid. [billingOwed]
  /// is GHS (null when nothing is owed yet or no price is set).
  final bool billingOnExtension;
  final DateTime? billingExtensionUntil;
  final DateTime? billingOwedFrom;
  final double? billingOwed;
  final double? billingMonthlyPrice; // GHS/month
  final int? billingMinMonths;
  final double payoutPending; // GHS awaiting the next sweep
  final double payoutLifetimePaid; // GHS transferred to the store so far
  final double smsWalletBalance; // GHS
  final double smsWalletSpent; // GHS
  final int smsMessages; // messages sent

  /// Our hardware: every unit ever recorded against this store, and the ones
  /// it is holding right now (what the list shows).
  final int deviceCount;
  final int devicesAssigned;

  /// Media held by this store vs the limits platform staff set for it
  /// (defaults: 50 images / 2 GB, applied read-time so no store needs a
  /// backfill).
  final int mediaImages;
  final int mediaBytes;
  final int mediaMaxImages;
  final int mediaMaxBytes;

  double get mediaImageUsage =>
      mediaMaxImages <= 0 ? 0 : mediaImages / mediaMaxImages;
  double get mediaByteUsage => mediaMaxBytes <= 0 ? 0 : mediaBytes / mediaMaxBytes;

  /// True once either dimension is nearly spent — the store is about to start
  /// failing uploads.
  bool get mediaNearLimit => mediaImageUsage >= 0.9 || mediaByteUsage >= 0.9;

  /// Contact + location as captured at signup — the "who do I call about this
  /// store" details, which the directory returns but the list used to drop.
  final String? phone;
  final String? address;
  final String? city;
  final String? country;
  final DateTime? createdAt;
  final DateTime? suspendedAt;
  final DateTime? lastActivityAt;
  final String? planName;

  /// "Osu, Accra" — whatever location parts the store actually filled in.
  String? get locationLine {
    final parts = [address, city, country]
        .where((s) => s != null && s.trim().isNotEmpty)
        .map((s) => s!.trim());
    return parts.isEmpty ? null : parts.join(', ');
  }

  /// The self-service renewal amount a store pays (price/month × min term).
  double? get billingRenewalAmount =>
      (billingMonthlyPrice != null && billingMinMonths != null)
          ? billingMonthlyPrice! * billingMinMonths!
          : null;

  /// The Stores-list state label, in enforcement order (worst state wins).
  String get billingStateLabel {
    if (!billingConfigured) return 'Unconfigured';
    if (billingBlocked) return 'Blocked';
    if (billingOnExtension) return 'On extension';
    if (billingInGrace) return 'In grace';
    if (billingWarning) return 'Renewal due';
    return 'Active';
  }

  factory SystemTenant.fromJson(Map<String, dynamic> json) {
    final billing = (json['billing'] as Map<String, dynamic>?) ?? const {};
    final payout = (json['payout'] as Map<String, dynamic>?) ?? const {};
    final wallet = (json['smsWallet'] as Map<String, dynamic>?) ?? const {};
    final devices = (json['devices'] as Map<String, dynamic>?) ?? const {};
    final media = (json['media'] as Map<String, dynamic>?) ?? const {};
    return SystemTenant(
      id: (json['id'] ?? '').toString(),
      slug: (json['slug'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      status: (json['status'] ?? '').toString(),
      ownerEmail: (json['ownerEmail'] ?? '').toString(),
      userCount: asInt(json['userCount']),
      activeUserCount: json['activeUserCount'] == null
          ? asInt(json['userCount'])
          : asInt(json['activeUserCount']),
      productCount: asInt(json['productCount']),
      branchCount: asInt(json['branchCount']),
      billingConfigured: billing['configured'] == true,
      billingWarning: billing['warningActive'] == true,
      billingInGrace: billing['inGrace'] == true,
      billingBlocked: billing['blocked'] == true,
      billingDaysLeft:
          billing['daysLeft'] == null ? null : asInt(billing['daysLeft']),
      billingMode: asStringOrNull(billing['mode']),
      billingExpiresAt: asDateOrNull(billing['expiresAt']),
      billingOnExtension: billing['onExtension'] == true,
      billingExtensionUntil: asDateOrNull(billing['extensionUntil']),
      billingOwedFrom: asDateOrNull(billing['owedFrom']),
      billingOwed: billing['owedCents'] == null
          ? null
          : asInt(billing['owedCents']) / 100,
      billingMonthlyPrice: billing['monthlyPriceCents'] == null
          ? null
          : asInt(billing['monthlyPriceCents']) / 100,
      billingMinMonths:
          billing['minMonths'] == null ? null : asInt(billing['minMonths']),
      payoutPending: asInt(payout['pendingCents']) / 100,
      payoutLifetimePaid: asInt(payout['lifetimePaidCents']) / 100,
      smsWalletBalance: asInt(wallet['balanceCents']) / 100,
      smsWalletSpent: asInt(wallet['totalSpentCents']) / 100,
      smsMessages: asInt(wallet['totalMessages']),
      deviceCount: asInt(devices['total']),
      devicesAssigned: asInt(devices['assigned']),
      mediaImages: asInt(media['images']),
      mediaBytes: asInt(media['bytes']),
      mediaMaxImages:
          media['maxImages'] == null ? 50 : asInt(media['maxImages']),
      mediaMaxBytes:
          media['maxBytes'] == null ? 2147483648 : asInt(media['maxBytes']),
      phone: asStringOrNull(json['phone']),
      address: asStringOrNull(json['address']),
      city: asStringOrNull(json['city']),
      country: asStringOrNull(json['country']),
      createdAt: asDateOrNull(json['createdAt']),
      suspendedAt: asDateOrNull(json['suspendedAt']),
      lastActivityAt: asDateOrNull(json['lastActivityAt']),
      planName: asStringOrNull(
          (json['currentPlan'] as Map<String, dynamic>?)?['name']),
    );
  }
}

/// An operator's acting session as the server records it.
class SupportSession {
  const SupportSession({
    required this.id,
    required this.tenantId,
    required this.mode,
    required this.reason,
    this.tenantName,
    this.tenantSlug,
    this.startedAt,
    this.expiresAt,
  });

  final String id;
  final String tenantId;
  final String mode; // SUPPORT | CONSOLE
  final String reason;
  final String? tenantName;
  final String? tenantSlug;
  final DateTime? startedAt;
  final DateTime? expiresAt;

  factory SupportSession.fromJson(Map<String, dynamic> json) {
    final tenant = json['tenant'] as Map<String, dynamic>?;
    return SupportSession(
      id: (json['id'] ?? '').toString(),
      tenantId: (json['tenantId'] ?? '').toString(),
      mode: (json['mode'] ?? 'SUPPORT').toString(),
      reason: (json['reason'] ?? '').toString(),
      tenantName: asStringOrNull(tenant?['name']),
      tenantSlug: asStringOrNull(tenant?['slug']),
      startedAt: asDateOrNull(json['startedAt']),
      expiresAt: asDateOrNull(json['expiresAt']),
    );
  }
}

/// One platform-audit row. Rows written by the retired hirobase portal carry a
/// `superAdmin` actor; rows from the in-app console carry `actorEmail`. The
/// server folds both into `actor` so the viewer needn't care.
class PlatformAuditEntry {
  const PlatformAuditEntry({
    required this.id,
    required this.category,
    required this.action,
    this.actorEmail,
    this.tenantName,
    this.tenantId,
    this.previousValue,
    this.newValue,
    this.createdAt,
  });

  final String id;
  final String category;
  final String action;
  final String? actorEmail;
  final String? tenantName;
  final String? tenantId;
  final Object? previousValue;
  final Object? newValue;
  final DateTime? createdAt;

  factory PlatformAuditEntry.fromJson(Map<String, dynamic> json) {
    final actor = json['actor'] as Map<String, dynamic>?;
    final tenant = json['tenant'] as Map<String, dynamic>?;
    return PlatformAuditEntry(
      id: (json['id'] ?? '').toString(),
      category: (json['category'] ?? '').toString(),
      action: (json['action'] ?? '').toString(),
      actorEmail: asStringOrNull(actor?['email']) ?? asStringOrNull(actor?['id']),
      tenantName: asStringOrNull(tenant?['name']),
      tenantId: asStringOrNull(json['tenantId']),
      previousValue: json['previousValue'],
      newValue: json['newValue'],
      createdAt: asDateOrNull(json['createdAt']),
    );
  }
}

// ===========================================================================
// MARKETPLACE — which stores Asetena (the WhatsApp ordering agent) may see.
//
// A store is not on the marketplace until platform staff publish it: being a
// GoFoodBase customer means a shop bought a till, not that it agreed to take
// orders from strangers on WhatsApp. Individual dishes can also be held back
// without touching the shop's own catalogue — its POS and its own storefront
// are unaffected either way.
// ===========================================================================

/// "This field was not passed" — distinct from an explicit `null`, which CLEARS
/// the field server-side. Without the distinction, saving the publish toggle
/// would wipe every listing field that happened to be empty in the form.
const Object _unset = Object();

/// How one store is published to the marketplace. Every field is nullable
/// because "not filled in" is a real state the console has to show.
class MarketplaceListing {
  const MarketplaceListing({
    required this.isDiscoverable,
    this.area,
    this.city,
    this.region,
    this.lat,
    this.lng,
    this.deliveryRadiusKm,
    this.serviceAreas = const [],
    this.prepTimeMins,
    this.deliveryFeePesewas,
    this.minOrderPesewas,
    this.rating,
    this.hiddenProductIds = const [],
    this.hiddenCategoryIds = const [],
    this.updatedAt,
    this.updatedBy,
  });

  /// THE gate. False (the default for every store) = Asetena cannot see it.
  final bool isDiscoverable;
  final String? area;
  final String? city;
  final String? region;
  final double? lat;
  final double? lng;
  final double? deliveryRadiusKm;
  final List<String> serviceAreas;
  final int? prepTimeMins;

  /// Integer pesewas — GH₵20.00 is 2000. Never a decimal on the wire.
  final int? deliveryFeePesewas;
  final int? minOrderPesewas;
  final double? rating;

  /// Dishes and whole sections held back from the marketplace.
  final List<String> hiddenProductIds;
  final List<String> hiddenCategoryIds;
  final DateTime? updatedAt;
  final String? updatedBy;

  /// Asetena ranks and filters by distance. Published without coordinates, a
  /// store is shown to everyone — including people it cannot deliver to.
  bool get hasLocation => lat != null && lng != null;

  factory MarketplaceListing.fromJson(Map<String, dynamic> json) =>
      MarketplaceListing(
        isDiscoverable: asBool(json['isDiscoverable']),
        area: asStringOrNull(json['area']),
        city: asStringOrNull(json['city']),
        region: asStringOrNull(json['region']),
        lat: asDoubleOrNull(json['lat']),
        lng: asDoubleOrNull(json['lng']),
        deliveryRadiusKm: asDoubleOrNull(json['deliveryRadiusKm']),
        serviceAreas: (json['serviceAreas'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(),
        prepTimeMins: asIntOrNull(json['prepTimeMins']),
        deliveryFeePesewas: asIntOrNull(json['deliveryFeePesewas']),
        minOrderPesewas: asIntOrNull(json['minOrderPesewas']),
        rating: asDoubleOrNull(json['rating']),
        hiddenProductIds: (json['hiddenProductIds'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(),
        hiddenCategoryIds: (json['hiddenCategoryIds'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(),
        updatedAt: asDateOrNull(json['updatedAt']),
        updatedBy: asStringOrNull(json['updatedBy']),
      );
}

/// One row of the Marketplace list: a store and how it is published.
class MarketplaceStore {
  const MarketplaceStore({
    required this.tenantId,
    required this.name,
    required this.slug,
    required this.status,
    required this.listing,
    required this.needsLocation,
  });

  final String tenantId;
  final String name;
  final String slug;
  final String status;
  final MarketplaceListing listing;

  /// Published, but with no coordinates — worth flagging in the list itself.
  final bool needsLocation;

  factory MarketplaceStore.fromJson(Map<String, dynamic> json) =>
      MarketplaceStore(
        tenantId: (json['tenantId'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        slug: (json['slug'] ?? '').toString(),
        status: (json['status'] ?? '').toString(),
        listing: MarketplaceListing.fromJson(
            (json['config'] as Map<String, dynamic>?) ?? const {}),
        needsLocation: asBool(json['needsLocation']),
      );
}

/// One dish as Asetena would see it, plus whether staff have held it back.
class MarketplaceMenuItem {
  const MarketplaceMenuItem({
    required this.id,
    required this.productId,
    required this.name,
    required this.pricePesewas,
    required this.isAvailable,
    required this.isHidden,
    required this.dishTags,
    this.categoryId,
    this.categoryName,
    this.imageUrl,
  });

  /// The marketplace id, `{tenantId}:{productId}` — what Asetena quotes back.
  final String id;

  /// The bare product id, which is what the hidden list stores.
  final String productId;
  final String name;
  final int pricePesewas;
  final bool isAvailable;
  final bool isHidden;

  /// Generic dish tags ("banku", "jollof") — how a customer's words find this
  /// item. An untagged item is unreachable, so an empty list is a red flag.
  final List<String> dishTags;
  final String? categoryId;
  final String? categoryName;
  final String? imageUrl;

  factory MarketplaceMenuItem.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? '').toString();
    final sep = id.indexOf(':');
    return MarketplaceMenuItem(
      id: id,
      productId: sep > 0 ? id.substring(sep + 1) : id,
      name: (json['name'] ?? '').toString(),
      pricePesewas: asInt(json['pricePesewas']),
      isAvailable: asBool(json['isAvailable'], true),
      isHidden: asBool(json['isHidden']),
      dishTags:
          (json['dishTags'] as List? ?? const []).map((e) => e.toString()).toList(),
      categoryId: asStringOrNull(json['categoryId']),
      categoryName: asStringOrNull(json['categoryName']),
      imageUrl: asStringOrNull(json['imageUrl']),
    );
  }
}

/// A menu section, with how many marketplace-visible items it holds.
class MarketplaceCategory {
  const MarketplaceCategory({
    required this.id,
    required this.name,
    required this.isHidden,
    required this.itemCount,
  });

  final String id;
  final String name;
  final bool isHidden;
  final int itemCount;

  factory MarketplaceCategory.fromJson(Map<String, dynamic> json) =>
      MarketplaceCategory(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        isHidden: asBool(json['isHidden']),
        itemCount: asInt(json['itemCount']),
      );
}

/// One store's listing plus the menu the per-dish editor renders.
class MarketplaceDetail {
  const MarketplaceDetail({
    required this.tenantId,
    required this.name,
    required this.listing,
    required this.items,
    required this.categories,
  });

  final String tenantId;
  final String name;
  final MarketplaceListing listing;
  final List<MarketplaceMenuItem> items;
  final List<MarketplaceCategory> categories;

  factory MarketplaceDetail.fromJson(Map<String, dynamic> json) =>
      MarketplaceDetail(
        tenantId: (json['tenantId'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        listing: MarketplaceListing.fromJson(
            (json['config'] as Map<String, dynamic>?) ?? const {}),
        items: asMapList(json['items']).map(MarketplaceMenuItem.fromJson).toList(),
        categories:
            asMapList(json['categories']).map(MarketplaceCategory.fromJson).toList(),
      );
}

// ---- Subscription payments (the platform-wide ledger) ----------------------

/// One proof-of-payment file attached to a subscription payment.
class PaymentEvidence {
  const PaymentEvidence({
    required this.id,
    required this.url,
    required this.name,
    required this.mimeType,
    required this.sizeBytes,
    this.uploadedAt,
    this.uploadedBy,
  });

  final String id;
  final String url;
  final String name;
  final String mimeType;
  final int sizeBytes;
  final DateTime? uploadedAt;
  final String? uploadedBy;

  bool get isImage => mimeType.toLowerCase().startsWith('image/');
  bool get isPdf => mimeType.toLowerCase() == 'application/pdf';

  factory PaymentEvidence.fromJson(Map<String, dynamic> j) => PaymentEvidence(
        id: (j['id'] ?? '').toString(),
        url: (j['url'] ?? '').toString(),
        name: (j['name'] ?? 'file').toString(),
        mimeType: (j['mimeType'] ?? '').toString(),
        sizeBytes: asInt(j['sizeBytes']),
        uploadedAt: asDateOrNull(j['uploadedAt']),
        uploadedBy: asStringOrNull(j['uploadedBy']),
      );
}

/// What Paystack itself said about a payment the last time we asked.
class PaymentGatewayInfo {
  const PaymentGatewayInfo({
    this.status,
    this.channel,
    this.paidAt,
    this.amount,
    this.checkedAt,
  });

  final String? status;
  final String? channel;
  final DateTime? paidAt;
  final double? amount;
  final DateTime? checkedAt;

  factory PaymentGatewayInfo.fromJson(Map<String, dynamic> j) =>
      PaymentGatewayInfo(
        status: asStringOrNull(j['status']),
        channel: asStringOrNull(j['channel']),
        paidAt: asDateOrNull(j['paidAt']),
        amount: asDoubleOrNull(j['amount']),
        checkedAt: asDateOrNull(j['checkedAt']),
      );
}

/// The subscription a payment extended, and where that store's entitlement
/// stands TODAY (derived server-side by the same function enforcement uses).
class PaymentSubscriptionLink {
  const PaymentSubscriptionLink({
    this.id,
    required this.found,
    this.status,
    this.planName,
    this.billingCycle,
    this.currentPeriodStart,
    this.currentPeriodEnd,
    this.mode,
    this.expiresAt,
    required this.configured,
    this.daysLeft,
    required this.warningActive,
    required this.inGrace,
    required this.blocked,
    this.monthlyPrice,
    this.minMonths = 1,
  });

  final String? id;

  /// False when the payment names no subscription doc (or it was deleted).
  final bool found;
  final String? status; // ACTIVE | PAST_DUE | CANCELLED | EXPIRED
  final String? planName;
  final String? billingCycle;
  final DateTime? currentPeriodStart;
  final DateTime? currentPeriodEnd;
  final String? mode; // TRIAL | SUBSCRIPTION
  final DateTime? expiresAt;
  final bool configured;
  final int? daysLeft;
  final bool warningActive;
  final bool inGrace;
  final bool blocked;
  final double? monthlyPrice;
  final int minMonths;

  /// Same labels the Stores list uses, worst state first.
  String get stateLabel {
    if (!configured) return 'Unconfigured';
    if (blocked) return 'Blocked';
    if (inGrace) return 'In grace';
    if (warningActive) return 'Renewal due';
    return 'Active';
  }

  factory PaymentSubscriptionLink.fromJson(Map<String, dynamic> j) =>
      PaymentSubscriptionLink(
        id: asStringOrNull(j['id']),
        found: j['found'] == true,
        status: asStringOrNull(j['status']),
        planName: asStringOrNull(j['planName']),
        billingCycle: asStringOrNull(j['billingCycle']),
        currentPeriodStart: asDateOrNull(j['currentPeriodStart']),
        currentPeriodEnd: asDateOrNull(j['currentPeriodEnd']),
        mode: asStringOrNull(j['mode']),
        expiresAt: asDateOrNull(j['expiresAt']),
        configured: j['configured'] == true,
        daysLeft: asIntOrNull(j['daysLeft']),
        warningActive: j['warningActive'] == true,
        inGrace: j['inGrace'] == true,
        blocked: j['blocked'] == true,
        monthlyPrice: asDoubleOrNull(j['monthlyPrice']),
        minMonths: asInt(j['minMonths'], 1),
      );
}

/// One subscription payment as the console ledger shows it: the money, the
/// store it came from, how it was paid, the proof attached, and the
/// subscription it extended.
class SubscriptionPaymentRecord {
  const SubscriptionPaymentRecord({
    required this.id,
    required this.tenantId,
    required this.tenantName,
    this.tenantSlug,
    this.tenantStatus,
    required this.billingMode,
    required this.branchId,
    this.branchName,
    required this.provider,
    this.channel,
    required this.reference,
    required this.receiptNumber,
    required this.amount,
    required this.currency,
    required this.status,
    required this.termMonths,
    required this.description,
    required this.isTest,
    this.payerEmail,
    this.payerName,
    this.userId,
    this.recordedById,
    this.recordedByEmail,
    this.staffNote,
    this.createdAt,
    this.paidAt,
    this.periodStart,
    this.periodEnd,
    this.receiptSentAt,
    this.evidence = const [],
    this.gateway,
    required this.subscription,
  });

  final String id;
  final String tenantId;
  final String tenantName;
  final String? tenantSlug;
  final String? tenantStatus;
  final String billingMode; // CENTRAL | PER_BRANCH
  final String branchId;
  final String? branchName;

  /// PAYSTACK (checkout on the central gateway) | MANUAL (recorded offline by
  /// platform staff, with evidence).
  final String provider;

  /// How the money moved: Paystack's `mobile_money`/`card`/…, or the staff-
  /// picked MOBILE_MONEY/BANK_TRANSFER/CASH/CHEQUE/OTHER. Null when unknown.
  final String? channel;
  final String reference;

  /// The number printed on the PDF receipt (`RCPT-…`). Server-derived, so the
  /// console and the document can never disagree about it.
  final String receiptNumber;
  final double amount;
  final String currency;
  final String status; // PENDING | SUCCESS | FAILED
  final int termMonths;
  final String description;
  final bool isTest;
  final String? payerEmail;
  final String? payerName;
  final String? userId;
  final String? recordedById;
  final String? recordedByEmail;
  final String? staffNote;
  final DateTime? createdAt;
  final DateTime? paidAt;
  final DateTime? periodStart;
  final DateTime? periodEnd;
  final DateTime? receiptSentAt;
  final List<PaymentEvidence> evidence;
  final PaymentGatewayInfo? gateway;
  final PaymentSubscriptionLink subscription;

  bool get isManual => provider == 'MANUAL';
  bool get isSuccess => status == 'SUCCESS';

  /// Human label for [channel] — "Mobile money", "Card", "Bank transfer"…
  String get channelLabel => paymentChannelLabel(channel, provider: provider);

  /// The date the ledger sorts and shows: when it was paid, else when it began.
  DateTime? get moneyDate => paidAt ?? createdAt;

  factory SubscriptionPaymentRecord.fromJson(Map<String, dynamic> j) {
    final recordedBy = j['recordedBy'] as Map<String, dynamic>?;
    return SubscriptionPaymentRecord(
      id: (j['id'] ?? '').toString(),
      tenantId: (j['tenantId'] ?? '').toString(),
      tenantName: (j['tenantName'] ?? j['tenantId'] ?? '').toString(),
      tenantSlug: asStringOrNull(j['tenantSlug']),
      tenantStatus: asStringOrNull(j['tenantStatus']),
      billingMode: (j['billingMode'] ?? 'CENTRAL').toString(),
      branchId: (j['branchId'] ?? 'main').toString(),
      branchName: asStringOrNull(j['branchName']),
      provider: (j['provider'] ?? 'PAYSTACK').toString(),
      channel: asStringOrNull(j['channel']),
      reference: (j['reference'] ?? '').toString(),
      receiptNumber: (j['receiptNumber'] ?? '').toString(),
      amount: asDouble(j['amount']),
      currency: (j['currency'] ?? 'GHS').toString(),
      status: (j['status'] ?? 'PENDING').toString(),
      termMonths: asInt(j['termMonths'], 1),
      description: (j['description'] ?? '').toString(),
      isTest: j['isTest'] == true,
      payerEmail: asStringOrNull(j['payerEmail']),
      payerName: asStringOrNull(j['payerName']),
      userId: asStringOrNull(j['userId']),
      recordedById: asStringOrNull(recordedBy?['id']),
      recordedByEmail: asStringOrNull(recordedBy?['email']),
      staffNote: asStringOrNull(j['staffNote']),
      createdAt: asDateOrNull(j['createdAt']),
      paidAt: asDateOrNull(j['paidAt']),
      periodStart: asDateOrNull(j['periodStart']),
      periodEnd: asDateOrNull(j['periodEnd']),
      receiptSentAt: asDateOrNull(j['receiptSentAt']),
      evidence: asMapList(j['evidence']).map(PaymentEvidence.fromJson).toList(),
      gateway: j['gateway'] is Map<String, dynamic>
          ? PaymentGatewayInfo.fromJson(j['gateway'] as Map<String, dynamic>)
          : null,
      subscription: PaymentSubscriptionLink.fromJson(
          (j['subscription'] as Map<String, dynamic>?) ?? const {}),
    );
  }
}

/// "Mobile money", "Card", "Bank transfer"… from either Paystack's channel
/// code or the console's offline method code. Unknown → "Not recorded".
String paymentChannelLabel(String? channel, {String provider = 'PAYSTACK'}) {
  final c = (channel ?? '').trim().toLowerCase();
  if (c.isEmpty) return provider == 'MANUAL' ? 'Offline' : 'Not recorded';
  return switch (c) {
    'mobile_money' || 'momo' => 'Mobile money',
    'card' => 'Card',
    'bank' || 'bank_transfer' => 'Bank transfer',
    'ussd' => 'USSD',
    'qr' => 'QR',
    'cash' => 'Cash',
    'cheque' => 'Cheque',
    'other' => 'Other',
    _ => c.replaceAll('_', ' ').replaceFirstMapped(
        RegExp(r'^\w'), (m) => m.group(0)!.toUpperCase()),
  };
}

/// Totals for whatever the ledger filters left — the cards always agree with
/// the rows beneath them.
class SubscriptionPaymentTotals {
  const SubscriptionPaymentTotals({
    required this.count,
    required this.successCount,
    required this.pendingCount,
    required this.failedCount,
    required this.manualCount,
    required this.withEvidence,
    required this.amountCollected,
    required this.amountThisMonth,
  });

  final int count;
  final int successCount;
  final int pendingCount;
  final int failedCount;
  final int manualCount;
  final int withEvidence;
  final double amountCollected;
  final double amountThisMonth;

  factory SubscriptionPaymentTotals.fromJson(Map<String, dynamic> j) =>
      SubscriptionPaymentTotals(
        count: asInt(j['count']),
        successCount: asInt(j['successCount']),
        pendingCount: asInt(j['pendingCount']),
        failedCount: asInt(j['failedCount']),
        manualCount: asInt(j['manualCount']),
        withEvidence: asInt(j['withEvidence']),
        amountCollected: asDouble(j['amountCollected']),
        amountThisMonth: asDouble(j['amountThisMonth']),
      );
}

class SubscriptionPaymentsPage {
  const SubscriptionPaymentsPage({
    required this.rows,
    required this.truncated,
    required this.totals,
    required this.stores,
  });

  final List<SubscriptionPaymentRecord> rows;
  final bool truncated;
  final SubscriptionPaymentTotals totals;

  /// Every store that has ever paid (unfiltered), for the store filter.
  final List<({String id, String name})> stores;

  factory SubscriptionPaymentsPage.fromJson(Map<String, dynamic> j) =>
      SubscriptionPaymentsPage(
        rows: asMapList(j['rows'])
            .map(SubscriptionPaymentRecord.fromJson)
            .toList(),
        truncated: j['truncated'] == true,
        totals: SubscriptionPaymentTotals.fromJson(
            (j['totals'] as Map<String, dynamic>?) ?? const {}),
        stores: asMapList(j['stores'])
            .map((m) => (
                  id: (m['id'] ?? '').toString(),
                  name: (m['name'] ?? m['id'] ?? '').toString()
                ))
            .toList(),
      );
}

/// Filter for the ledger. Empty strings mean "no filter".
typedef SubscriptionPaymentsFilter = ({
  String tenantId,
  String status,
  String provider,
  String search,
  bool includeTest,
});

/// What the record-payment form needs to know about the chosen store.
class PaymentBillingTargets {
  const PaymentBillingTargets({
    required this.tenantId,
    required this.tenantName,
    required this.perBranch,
    this.branches = const [],
    this.monthlyPrice,
    this.minMonths = 1,
    int? suggestedMonths,
  }) : suggestedMonths = suggestedMonths ?? minMonths;

  final String tenantId;
  final String tenantName;
  final bool perBranch;
  final List<({String id, String name})> branches;
  final double? monthlyPrice;
  final int minMonths;

  /// What the form should start on: the minimum term, or for a store on an
  /// extension the months that clear what it owes.
  final int suggestedMonths;

  factory PaymentBillingTargets.fromJson(Map<String, dynamic> j) =>
      PaymentBillingTargets(
        tenantId: (j['tenantId'] ?? '').toString(),
        tenantName: (j['tenantName'] ?? '').toString(),
        perBranch: j['perBranch'] == true,
        branches: asMapList(j['branches'])
            .map((m) => (
                  id: (m['id'] ?? '').toString(),
                  name: (m['name'] ?? m['id'] ?? '').toString()
                ))
            .toList(),
        monthlyPrice: asDoubleOrNull(j['monthlyPrice']),
        minMonths: asInt(j['minMonths'], 1),
        suggestedMonths: j['suggestedMonths'] == null
            ? null
            : asInt(j['suggestedMonths'], 1),
      );
}

// ---- Subscription reports (MRR / ARR / collected / recognized) -------------

/// Contracted figures — what the book of business is worth per month, from the
/// billing lines platform staff configured, regardless of whether this month's
/// money has arrived.
class ContractedRevenue {
  const ContractedRevenue({
    required this.mrr,
    required this.arr,
    required this.mrrAtRisk,
    required this.lostMrr,
    required this.trialPipeline,
    required this.dueIn30Days,
    required this.dueIn30DaysStores,
    required this.payingStores,
    required this.arpa,
    required this.storeCount,
    required this.lineCount,
    required this.subscribed,
    required this.trial,
    required this.inGrace,
    required this.blocked,
    required this.unconfigured,
    required this.unpriced,
  });

  final double mrr;
  final double arr;

  /// MRR whose line is past expiry but still in grace.
  final double mrrAtRisk;

  /// Subscribed lines past grace (blocked) — not in MRR until they pay.
  final double lostMrr;

  /// Priced trial lines — what MRR grows by if every trial converts.
  final double trialPipeline;

  /// Renewal money (price × min term) falling due in the next 30 days.
  final double dueIn30Days;
  final int dueIn30DaysStores;
  final int payingStores;

  /// Average MRR per paying store.
  final double arpa;
  final int storeCount;
  final int lineCount;
  final int subscribed;
  final int trial;
  final int inGrace;
  final int blocked;
  final int unconfigured;
  final int unpriced;

  factory ContractedRevenue.fromJson(Map<String, dynamic> j) {
    final c = (j['counts'] as Map<String, dynamic>?) ?? const {};
    return ContractedRevenue(
      mrr: asDouble(j['mrr']),
      arr: asDouble(j['arr']),
      mrrAtRisk: asDouble(j['mrrAtRisk']),
      lostMrr: asDouble(j['lostMrr']),
      trialPipeline: asDouble(j['trialPipeline']),
      dueIn30Days: asDouble(j['dueIn30Days']),
      dueIn30DaysStores: asInt(j['dueIn30DaysStores']),
      payingStores: asInt(j['payingStores']),
      arpa: asDouble(j['arpa']),
      storeCount: asInt(j['storeCount']),
      lineCount: asInt(j['lineCount']),
      subscribed: asInt(c['subscribed']),
      trial: asInt(c['trial']),
      inGrace: asInt(c['inGrace']),
      blocked: asInt(c['blocked']),
      unconfigured: asInt(c['unconfigured']),
      unpriced: asInt(c['unpriced']),
    );
  }
}

/// Realized figures — from successful, real payments.
class RealizedRevenue {
  const RealizedRevenue({
    required this.lifetime,
    required this.inWindow,
    required this.ytd,
    required this.thisMonth,
    required this.last30Days,
    required this.paymentCount,
    required this.averagePayment,
    required this.averageTermMonths,
    required this.paystackAmount,
    required this.paystackPayments,
    required this.manualAmount,
    required this.manualPayments,
    required this.byMethod,
  });

  final double lifetime;
  final double inWindow;
  final double ytd;
  final double thisMonth;
  final double last30Days;
  final int paymentCount;
  final double averagePayment;
  final double averageTermMonths;
  final double paystackAmount;
  final int paystackPayments;
  final double manualAmount;
  final int manualPayments;
  final List<({String method, double amount, int payments})> byMethod;

  factory RealizedRevenue.fromJson(Map<String, dynamic> j) {
    final src = (j['bySource'] as Map<String, dynamic>?) ?? const {};
    final ps = (src['paystack'] as Map<String, dynamic>?) ?? const {};
    final mn = (src['manual'] as Map<String, dynamic>?) ?? const {};
    return RealizedRevenue(
      lifetime: asDouble(j['lifetime']),
      inWindow: asDouble(j['inWindow']),
      ytd: asDouble(j['ytd']),
      thisMonth: asDouble(j['thisMonth']),
      last30Days: asDouble(j['last30Days']),
      paymentCount: asInt(j['paymentCount']),
      averagePayment: asDouble(j['averagePayment']),
      averageTermMonths: asDouble(j['averageTermMonths']),
      paystackAmount: asDouble(ps['amount']),
      paystackPayments: asInt(ps['payments']),
      manualAmount: asDouble(mn['amount']),
      manualPayments: asInt(mn['payments']),
      byMethod: asMapList(j['byMethod'])
          .map((m) => (
                method: (m['method'] ?? '').toString(),
                amount: asDouble(m['amount']),
                payments: asInt(m['payments']),
              ))
          .toList(),
    );
  }
}

/// One revenue stream's cash, bucketed the same five ways every stream is —
/// so the totals card is a plain sum of like with like.
class RevenueBucket {
  const RevenueBucket({
    this.lifetime = 0,
    this.inWindow = 0,
    this.ytd = 0,
    this.thisMonth = 0,
    this.last30Days = 0,
    this.count = 0,
  });

  final double lifetime;
  final double inWindow;
  final double ytd;
  final double thisMonth;
  final double last30Days;
  final int count;

  factory RevenueBucket.fromJson(Map<String, dynamic>? j) => j == null
      ? const RevenueBucket()
      : RevenueBucket(
          lifetime: asDouble(j['lifetime']),
          inWindow: asDouble(j['inWindow']),
          ytd: asDouble(j['ytd']),
          thisMonth: asDouble(j['thisMonth']),
          last30Days: asDouble(j['last30Days']),
          count: asInt(j['count']),
        );
}

/// Every stream of platform revenue: subscriptions, the two online-order fees,
/// and wallet top-ups. [total] is their plain sum. Wallet USAGE is not revenue
/// (the top-up already was) — it shows how fast prepaid money is consumed; the
/// [walletBalance] is prepaid-but-unspent, money held rather than earned.
class RevenueStreams {
  const RevenueStreams({
    required this.subscriptions,
    required this.orderPlatformFee,
    required this.orderProcessingFee,
    required this.orderFees,
    required this.orderGross,
    required this.storesWithOrderFees,
    required this.walletTopUps,
    required this.walletUsage,
    required this.walletBalance,
    required this.storesWithTopUps,
    required this.total,
  });

  final RevenueBucket subscriptions;
  final RevenueBucket orderPlatformFee;
  final RevenueBucket orderProcessingFee;
  final RevenueBucket orderFees;

  /// Goods value the platform fee was taken from — what stores sold online.
  final RevenueBucket orderGross;
  final int storesWithOrderFees;
  final RevenueBucket walletTopUps;
  final RevenueBucket walletUsage;
  final double walletBalance;
  final int storesWithTopUps;
  final RevenueBucket total;

  factory RevenueStreams.fromJson(Map<String, dynamic>? j) {
    final m = j ?? const <String, dynamic>{};
    final of = (m['orderFees'] as Map<String, dynamic>?) ?? const {};
    final w = (m['wallets'] as Map<String, dynamic>?) ?? const {};
    return RevenueStreams(
      subscriptions:
          RevenueBucket.fromJson(m['subscriptions'] as Map<String, dynamic>?),
      orderPlatformFee:
          RevenueBucket.fromJson(of['platformFee'] as Map<String, dynamic>?),
      orderProcessingFee:
          RevenueBucket.fromJson(of['processingFee'] as Map<String, dynamic>?),
      orderFees: RevenueBucket.fromJson(of['total'] as Map<String, dynamic>?),
      orderGross: RevenueBucket.fromJson(of['orderGross'] as Map<String, dynamic>?),
      storesWithOrderFees: asInt(of['storesWithFees']),
      walletTopUps: RevenueBucket.fromJson(w['topUps'] as Map<String, dynamic>?),
      walletUsage: RevenueBucket.fromJson(w['usage'] as Map<String, dynamic>?),
      walletBalance: asDouble(w['balance']),
      storesWithTopUps: asInt(w['storesWithTopUps']),
      total: RevenueBucket.fromJson(m['total'] as Map<String, dynamic>?),
    );
  }
}

/// One month of the revenue series. [collected] is subscription cash by paid
/// month; [recognized] spreads each subscription payment across the months its
/// term covers. The other streams and the all-in [total] sit alongside.
class RevenueMonth {
  const RevenueMonth({
    required this.month,
    required this.collected,
    required this.recognized,
    required this.payments,
    required this.paystack,
    required this.manual,
    this.orderPlatformFee = 0,
    this.orderProcessingFee = 0,
    this.orderFees = 0,
    this.walletTopUps = 0,
    this.walletUsage = 0,
    double? total,
  }) : total = total ?? collected + orderFees + walletTopUps;

  /// `yyyy-MM`.
  final String month;
  final double collected;
  final double recognized;
  final int payments;
  final double paystack;
  final double manual;
  final double orderPlatformFee;
  final double orderProcessingFee;
  final double orderFees;
  final double walletTopUps;
  final double walletUsage;
  final double total;

  /// "Sep 2026".
  String get label {
    final parts = month.split('-');
    if (parts.length != 2) return month;
    const names = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final m = int.tryParse(parts[1]) ?? 0;
    return m >= 1 && m <= 12 ? '${names[m - 1]} ${parts[0]}' : month;
  }

  factory RevenueMonth.fromJson(Map<String, dynamic> j) => RevenueMonth(
        month: (j['month'] ?? '').toString(),
        collected: asDouble(j['collected']),
        recognized: asDouble(j['recognized']),
        payments: asInt(j['payments']),
        paystack: asDouble(j['paystack']),
        manual: asDouble(j['manual']),
        orderPlatformFee: asDouble(j['orderPlatformFee']),
        orderProcessingFee: asDouble(j['orderProcessingFee']),
        orderFees: asDouble(j['orderFees']),
        walletTopUps: asDouble(j['walletTopUps']),
        walletUsage: asDouble(j['walletUsage']),
        total: asDoubleOrNull(j['total']),
      );
}

/// One store's line in the revenue report.
class StoreRevenue {
  const StoreRevenue({
    required this.tenantId,
    required this.name,
    this.slug,
    this.status,
    this.createdAt,
    required this.lines,
    this.mode,
    required this.state,
    this.daysLeft,
    this.expiresAt,
    required this.mrr,
    required this.monthlyPrice,
    required this.lifetimePaid,
    required this.paidInWindow,
    required this.payments,
    this.lastPaidAt,
    this.orderFeesInWindow = 0,
    this.orderFeesLifetime = 0,
    this.walletTopUpsInWindow = 0,
    this.walletTopUpsLifetime = 0,
    this.walletBalance = 0,
    this.revenueInWindow = 0,
    this.revenueLifetime = 0,
  });

  final String tenantId;
  final String name;
  final String? slug;
  final String? status;
  final DateTime? createdAt;
  final int lines;
  final String? mode;

  /// The other streams, and the all-in revenue this store has produced.
  final double orderFeesInWindow;
  final double orderFeesLifetime;
  final double walletTopUpsInWindow;
  final double walletTopUpsLifetime;
  final double walletBalance;
  final double revenueInWindow;
  final double revenueLifetime;

  /// Unconfigured | Active | Renewal due | In grace | Blocked (worst line).
  final String state;
  final int? daysLeft;
  final DateTime? expiresAt;

  /// This store's contribution to MRR (0 when trial, blocked or unpriced).
  final double mrr;
  final double monthlyPrice;
  final double lifetimePaid;
  final double paidInWindow;
  final int payments;
  final DateTime? lastPaidAt;

  factory StoreRevenue.fromJson(Map<String, dynamic> j) => StoreRevenue(
        tenantId: (j['tenantId'] ?? '').toString(),
        name: (j['name'] ?? j['tenantId'] ?? '').toString(),
        slug: asStringOrNull(j['slug']),
        status: asStringOrNull(j['status']),
        createdAt: asDateOrNull(j['createdAt']),
        lines: asInt(j['lines'], 1),
        mode: asStringOrNull(j['mode']),
        state: (j['state'] ?? 'Unconfigured').toString(),
        daysLeft: asIntOrNull(j['daysLeft']),
        expiresAt: asDateOrNull(j['expiresAt']),
        mrr: asDouble(j['mrr']),
        monthlyPrice: asDouble(j['monthlyPrice']),
        lifetimePaid: asDouble(j['lifetimePaid']),
        paidInWindow: asDouble(j['paidInWindow']),
        payments: asInt(j['payments']),
        lastPaidAt: asDateOrNull(j['lastPaidAt']),
        orderFeesInWindow: asDouble(j['orderFeesInWindow']),
        orderFeesLifetime: asDouble(j['orderFeesLifetime']),
        walletTopUpsInWindow: asDouble(j['walletTopUpsInWindow']),
        walletTopUpsLifetime: asDouble(j['walletTopUpsLifetime']),
        walletBalance: asDouble(j['walletBalance']),
        revenueInWindow: asDouble(j['revenueInWindow']),
        revenueLifetime: asDouble(j['revenueLifetime']),
      );
}

class SubscriptionReport {
  const SubscriptionReport({
    this.generatedAt,
    required this.months,
    required this.contracted,
    required this.realized,
    required this.streams,
    required this.monthly,
    required this.stores,
  });

  final DateTime? generatedAt;
  final int months;
  final ContractedRevenue contracted;
  final RealizedRevenue realized;
  final RevenueStreams streams;
  final List<RevenueMonth> monthly;
  final List<StoreRevenue> stores;

  factory SubscriptionReport.fromJson(Map<String, dynamic> j) =>
      SubscriptionReport(
        generatedAt: asDateOrNull(j['generatedAt']),
        months: asInt(j['months'], 12),
        contracted: ContractedRevenue.fromJson(
            (j['contracted'] as Map<String, dynamic>?) ?? const {}),
        realized: RealizedRevenue.fromJson(
            (j['realized'] as Map<String, dynamic>?) ?? const {}),
        streams: RevenueStreams.fromJson(j['streams'] as Map<String, dynamic>?),
        monthly: asMapList(j['monthly']).map(RevenueMonth.fromJson).toList(),
        stores: asMapList(j['stores']).map(StoreRevenue.fromJson).toList(),
      );
}

const kManualPaymentChannels = <({String code, String label})>[
  (code: 'MOBILE_MONEY', label: 'Mobile money'),
  (code: 'BANK_TRANSFER', label: 'Bank transfer'),
  (code: 'CASH', label: 'Cash'),
  (code: 'CHEQUE', label: 'Cheque'),
  (code: 'OTHER', label: 'Other'),
];

const kMaxPaymentEvidence = 8;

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

final aiGatewayProvider = FutureProvider.autoDispose<AiGatewayConfig>(
  (ref) => ref.watch(systemRepositoryProvider).aiGateway(),
);

final walletModeProvider = FutureProvider.autoDispose<String>(
  (ref) => ref.watch(systemRepositoryProvider).walletMode(),
);

final whatsappAdminProvider =
    FutureProvider.autoDispose<WhatsappAdminBundle>(
  (ref) => ref.watch(systemRepositoryProvider).whatsappGateway(),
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

final platformApiKeysProvider =
    FutureProvider.autoDispose<List<PlatformApiKey>>(
  (ref) => ref.watch(systemRepositoryProvider).apiKeys(),
);

/// Platform-wide aggregates for the console list-page stat cards.
final systemStatsProvider = FutureProvider.autoDispose<SystemStats>(
  (ref) => ref.watch(systemRepositoryProvider).stats(),
);

/// Tenant directory page, keyed by the search text (empty = first page of all).
final systemTenantsProvider = FutureProvider.autoDispose
    .family<({List<SystemTenant> tenants, Pagination pagination}), String>(
  (ref, search) => ref
      .watch(systemRepositoryProvider)
      .tenants(search: search.isEmpty ? null : search),
);

/// One store's device assignments, keyed by tenant id. Path-scoped (no acting
/// header), so any store's kit loads without changing the "managing" store.
final storeDevicesProvider =
    FutureProvider.autoDispose.family<List<TenantDevice>, String>(
  (ref, tenantId) => ref.watch(systemRepositoryProvider).storeDevices(tenantId),
);

/// Fleet-wide device search, keyed by the search text (empty = everything).
final fleetDevicesProvider =
    FutureProvider.autoDispose.family<List<TenantDevice>, String>(
  (ref, search) => ref
      .watch(systemRepositoryProvider)
      .allDevices(search: search.isEmpty ? null : search),
);

/// One store's onboarding checklist, keyed by tenant id (path-scoped — no
/// acting header, so any store's setup loads without retargeting the console).
final tenantSetupProvider =
    FutureProvider.autoDispose.family<SetupStatus, String>(
  (ref, tenantId) => ref.watch(systemRepositoryProvider).tenantSetup(tenantId),
);

/// Landing-page leads, keyed by (search, status) — empty string = no filter.
typedef LeadsFilter = ({String search, String status});

final signupLeadsProvider =
    FutureProvider.autoDispose.family<List<SignupLead>, LeadsFilter>(
  (ref, f) => ref.watch(systemRepositoryProvider).leads(
        search: f.search.isEmpty ? null : f.search,
        status: f.status.isEmpty ? null : f.status,
      ),
);

/// The editable store-application form (Console → Application form). Shared
/// with the public `/apply/{token}` page, which reads its own public copy.
final leadFormProvider = FutureProvider.autoDispose<LeadForm>(
  (ref) => ref.watch(systemRepositoryProvider).leadForm(),
);

/// One store's active BYA agent keys, keyed by tenant id.
final agentKeysProvider =
    FutureProvider.autoDispose.family<List<AgentKey>, String>(
  (ref, tenantId) => ref.watch(systemRepositoryProvider).agentKeys(tenantId),
);

/// The media library's include-tenant-uploads switch (console Media page).
final imageLibraryConfigProvider = FutureProvider.autoDispose<bool>(
  (ref) => ref.watch(systemRepositoryProvider).imageLibraryIncludesTenants(),
);

/// The staff registry (Console → Staff).
final platformStaffProvider = FutureProvider.autoDispose<List<PlatformStaff>>(
  (ref) => ref.watch(systemRepositoryProvider).staffList(),
);

/// Every live store with its marketplace publish state (Console → Marketplace).
final marketplaceStoresProvider = FutureProvider.autoDispose<
    ({List<MarketplaceStore> stores, int publishedCount, int storeCount})>(
  (ref) => ref.watch(systemRepositoryProvider).marketplaceStores(),
);

/// One store's listing + the menu as Asetena sees it, keyed by tenant id.
/// Path-scoped (no acting header), so opening a store here never retargets the
/// console onto it.
final marketplaceDetailProvider =
    FutureProvider.autoDispose.family<MarketplaceDetail, String>(
  (ref, tenantId) =>
      ref.watch(systemRepositoryProvider).marketplaceDetail(tenantId),
);

/// Own console grants — drives sidebar gating. NOT autoDispose: the shell
/// watches it for the whole session. Fail-open like the server: while
/// loading (or on error) the sidebar shows everything; the server enforces
/// regardless.
final myStaffAccessProvider = FutureProvider<MyStaffAccess>(
  (ref) => ref.watch(systemRepositoryProvider).staffMe(),
);

/// Platform audit page, keyed by (category, tenantId) — empty string = no filter.
typedef PlatformAuditFilter = ({String category, String tenantId, int page});

final platformAuditProvider = FutureProvider.autoDispose.family<
    ({List<PlatformAuditEntry> logs, Pagination pagination}),
    PlatformAuditFilter>(
  (ref, f) => ref.watch(systemRepositoryProvider).auditLogs(
        category: f.category.isEmpty ? null : f.category,
        tenantId: f.tenantId.isEmpty ? null : f.tenantId,
        page: f.page,
      ),
);

/// The subscription-payments ledger (Console → Subscription → Payments), keyed
/// by its filter. Platform-wide: never follows the acting store.
final subscriptionPaymentsProvider = FutureProvider.autoDispose
    .family<SubscriptionPaymentsPage, SubscriptionPaymentsFilter>(
  (ref, f) => ref.watch(systemRepositoryProvider).subscriptionPayments(
        tenantId: f.tenantId.isEmpty ? null : f.tenantId,
        status: f.status.isEmpty ? null : f.status,
        provider: f.provider.isEmpty ? null : f.provider,
        search: f.search.isEmpty ? null : f.search,
        includeTest: f.includeTest,
      ),
);

/// One payment in full, keyed by id — the detail sheet re-reads it after every
/// edit (note, evidence, gateway check) so what it shows is what was saved.
final subscriptionPaymentProvider = FutureProvider.autoDispose
    .family<SubscriptionPaymentRecord, String>(
  (ref, id) => ref.watch(systemRepositoryProvider).subscriptionPayment(id),
);

/// The subscription revenue report (Console → Subscription → Reports), keyed
/// by how many months the series covers.
final subscriptionReportProvider =
    FutureProvider.autoDispose.family<SubscriptionReport, int>(
  (ref, months) =>
      ref.watch(systemRepositoryProvider).subscriptionReport(months: months),
);
