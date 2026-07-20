import '../core/utils/json_utils.dart';
import 'enums.dart';

class SmsWallet {
  const SmsWallet({
    required this.balance,
    required this.totalTopUps,
    required this.totalSpent,
    required this.totalMessages,
    required this.estimatedMessagesRemaining,
  });

  final double balance;
  final double totalTopUps;
  final double totalSpent;
  final int totalMessages;
  final int estimatedMessagesRemaining;

  factory SmsWallet.fromJson(Map<String, dynamic> json) => SmsWallet(
        balance: asDouble(json['balance']),
        totalTopUps: asDouble(json['totalTopUps']),
        totalSpent: asDouble(json['totalSpent']),
        totalMessages: asInt(json['totalMessages']),
        estimatedMessagesRemaining: asInt(json['estimatedMessagesRemaining']),
      );
}

class SmsWalletTransaction {
  const SmsWalletTransaction({
    required this.id,
    required this.type,
    required this.amount,
    required this.balanceAfter,
    required this.createdAt,
    this.description,
    this.isTest = false,
    this.channel,
    this.walletKey,
  });

  final String id;
  final String type;
  final double amount;
  final double balanceAfter;
  final DateTime createdAt;
  final String? description;

  /// The top-up was collected on Paystack TEST keys — the credit is real and
  /// spendable, but no real money moved. Shown as a TEST chip so a test top-up is
  /// never mistaken for revenue.
  final bool isTest;

  /// Which service a DEBIT/REFUND was for (SMS | WHATSAPP | EMAIL | AI).
  /// Null on top-ups and on rows written before channel tagging existed.
  final String? channel;

  /// Which wallet doc the row moved money in ('wallet' unless separate
  /// walletMode routed it to 'email'/'ai').
  final String? walletKey;

  factory SmsWalletTransaction.fromJson(Map<String, dynamic> json) =>
      SmsWalletTransaction(
        id: json['id'].toString(),
        type: (json['type'] ?? '').toString(),
        amount: asDouble(json['amount']),
        balanceAfter: asDouble(json['balanceAfter']),
        createdAt: asDate(json['createdAt']),
        description: asStringOrNull(json['description']),
        isTest: asBool(json['isTest']),
        channel: asStringOrNull(json['channel']),
        walletKey: asStringOrNull(json['walletKey']),
      );
}

/// One wallet's balance line inside [WalletOverview] (`GET /sms/wallet/overview`).
class WalletOverviewEntry {
  const WalletOverviewEntry({
    required this.key,
    required this.label,
    required this.balance,
    required this.totalTopUps,
    required this.totalSpent,
  });

  final String key; // wallet | email | ai
  final String label;
  final double balance;
  final double totalTopUps;
  final double totalSpent;

  factory WalletOverviewEntry.fromJson(Map<String, dynamic> json) =>
      WalletOverviewEntry(
        key: (json['key'] ?? 'wallet').toString(),
        label: (json['label'] ?? 'Wallet').toString(),
        balance: asDouble(json['balance']),
        totalTopUps: asDouble(json['totalTopUps']),
        totalSpent: asDouble(json['totalSpent']),
      );
}

/// The Wallet page payload: platform wallet mode, one balance per wallet
/// (a single shared one in unified mode), and the effective per-unit price of
/// each metered channel.
class WalletOverview {
  const WalletOverview({
    required this.walletMode,
    required this.wallets,
    required this.smsPrice,
    required this.whatsappPrice,
    required this.emailPrice,
    required this.aiPrice,
  });

  final String walletMode; // unified | separate
  final List<WalletOverviewEntry> wallets;
  final double smsPrice;
  final double whatsappPrice;
  final double emailPrice;
  final double aiPrice;

  bool get isSeparate => walletMode == 'separate';

  factory WalletOverview.fromJson(Map<String, dynamic> json) {
    final prices = (json['prices'] as Map<String, dynamic>?) ?? const {};
    return WalletOverview(
      walletMode: (json['walletMode'] ?? 'unified').toString(),
      wallets: ((json['wallets'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(WalletOverviewEntry.fromJson)
          .toList(),
      smsPrice: asDouble(prices['sms']),
      whatsappPrice: asDouble(prices['whatsapp']),
      emailPrice: asDouble(prices['email']),
      aiPrice: asDouble(prices['ai']),
    );
  }
}

/// Result of `POST /sms/wallet/top-up` — the Paystack hosted-checkout handoff.
class SmsTopUpInit {
  const SmsTopUpInit({required this.authorizationUrl, required this.reference});

  /// Paystack-hosted checkout URL to open (WebView on mobile, new tab on web).
  final String authorizationUrl;

  /// Our transaction reference, replayed to `GET /sms/wallet/verify/:reference`.
  final String reference;

  factory SmsTopUpInit.fromJson(Map<String, dynamic> json) => SmsTopUpInit(
        authorizationUrl: (json['authorizationUrl'] ?? '').toString(),
        reference: (json['reference'] ?? '').toString(),
      );
}

/// Subset of `GET /sms/config` the wallet top-up flow needs to decide whether
/// a top-up can start and what the minimum amount is.
class SmsConfig {
  const SmsConfig({
    required this.paystackGatewayEnabled,
    required this.hasPaystackCredentials,
    required this.onlinePaymentsReady,
    required this.onlinePaymentsOwnKeys,
    required this.minTopUpAmount,
    required this.isEnabled,
    this.paystackGatewayTestMode = false,
    this.hasOwnPaystackKeys = false,
    this.tenantSmsEnabled = false,
    this.platformSmsEnabled = false,
    this.hubtelSenderId,
    this.tenantSenderId,
    this.hasHubtelCredentials = false,
    this.tenantHasHubtelCredentials = false,
    this.hubtelManagedCentrally = true,
    this.hubtelClientId,
    this.activeProvider,
    this.smsProvider,
    this.hasBmsCredentials = false,
    this.tenantHasBmsCredentials = false,
    this.bmsManagedCentrally = true,
    this.bmsApiKey,
    this.whatsappPlatformEnabled = false,
    this.whatsappEnabled = false,
    this.whatsappTransactionalEnabled = false,
    this.whatsappProvisioned = false,
    this.whatsappStatus = 'DISCONNECTED',
    this.whatsappConnectedNumber,
    this.whatsappResellPrice = 0,
  });

  /// Platform-level Paystack switch. When false, SMS-credit top-ups (which route
  /// through the central gateway) are unavailable.
  final bool paystackGatewayEnabled;

  /// Whether usable Paystack keys are configured for the central-gated SMS/credit
  /// wallet top-up flow.
  final bool hasPaystackCredentials;

  /// Whether STOREFRONT ORDER payments can transact — the tenant's own keys, or
  /// the central gateway when enabled (hybrid). Drives the Payments settings UI.
  final bool onlinePaymentsReady;

  /// True when order payments would use the tenant's OWN Paystack keys (vs. the
  /// platform's central gateway). Used to explain where money is routed.
  final bool onlinePaymentsOwnKeys;

  /// Whether own keys are on file AT ALL, independent of the active mode. A tenant
  /// that collects centrally legitimately keeps its keys stored, so this is what
  /// separates "keys saved but unused" from "no keys at all" — without it the
  /// System Console reports "No Paystack keys resolve yet" at a store whose keys
  /// are sitting right there.
  final bool hasOwnPaystackKeys;

  /// Minimum allowed top-up amount, in GHS.
  final double minTopUpAmount;

  /// Whether SMS is enabled for this tenant (platform AND tenant switches on).
  final bool isEnabled;

  /// The tenant's own SMS enable switch (independent of the platform switch).
  final bool tenantSmsEnabled;

  /// The platform-level SMS gateway switch.
  final bool platformSmsEnabled;

  /// Effective sender ID (tenant's own if set, else the central default).
  final String? hubtelSenderId;

  /// The tenant's own sender-ID override, or null when using the central default.
  final String? tenantSenderId;

  /// Whether usable Hubtel credentials resolve (tenant's own or central).
  final bool hasHubtelCredentials;

  /// True when this tenant sends through its OWN Hubtel account (vs. central).
  final bool tenantHasHubtelCredentials;

  /// True when the tenant relies on the central gateway account for sending.
  final bool hubtelManagedCentrally;

  /// Masked preview of the resolved Hubtel client id (never the full value).
  final String? hubtelClientId;

  /// The provider that actually sends for this store right now ('HUBTEL'|'BMS').
  final String? activeProvider;

  /// The store's explicit provider override, or null when it follows the
  /// platform's active provider.
  final String? smsProvider;

  /// Whether usable BMS credentials resolve (this store's own or central).
  final bool hasBmsCredentials;

  /// True when this store sends through its OWN BMS key (vs. central).
  final bool tenantHasBmsCredentials;

  /// True when the store relies on the central gateway's BMS key.
  final bool bmsManagedCentrally;

  /// Masked preview of the resolved BMS API key (never the full value).
  final String? bmsApiKey;

  // ── WhatsApp (waapi) channel ────────────────────────────────────────────────
  /// The platform waapi gateway is configured (token present + enabled). When
  /// false, WhatsApp can't be provisioned/connected for this tenant.
  final bool whatsappPlatformEnabled;

  /// The WhatsApp module is on for this tenant (an instance has been provisioned).
  final bool whatsappEnabled;

  /// Transactional messages route over WhatsApp instead of SMS.
  final bool whatsappTransactionalEnabled;

  /// A waapi instance exists for this tenant (a number can be connected).
  final bool whatsappProvisioned;

  /// Connection state of the tenant's number: 'CONNECTED' | 'DISCONNECTED'.
  final String whatsappStatus;

  /// The connected WhatsApp number, when known.
  final String? whatsappConnectedNumber;

  /// Per-message WhatsApp price charged to the wallet (GHS).
  final double whatsappResellPrice;

  /// Whether a number is connected and ready to send.
  bool get whatsappConnected => whatsappStatus == 'CONNECTED';

  /// The central GoFoodBase gateway — which is what wallet top-ups always collect
  /// into — is holding Paystack TEST keys. Top-ups still work so the platform can
  /// be exercised end to end, but no real money moves, so the top-up sheet has to
  /// say so loudly.
  final bool paystackGatewayTestMode;

  /// True when a top-up can actually be initiated right now.
  bool get canTopUp => paystackGatewayEnabled && hasPaystackCredentials;

  factory SmsConfig.fromJson(Map<String, dynamic> json) => SmsConfig(
        paystackGatewayEnabled: asBool(json['paystackGatewayEnabled']),
        hasPaystackCredentials: asBool(json['hasPaystackCredentials']),
        paystackGatewayTestMode: asBool(json['paystackGatewayTestMode']),
        onlinePaymentsReady: asBool(json['onlinePaymentsReady']),
        onlinePaymentsOwnKeys: asBool(json['onlinePaymentsOwnKeys']),
        hasOwnPaystackKeys: asBool(json['hasOwnPaystackKeys']),
        minTopUpAmount: asDouble(json['minTopUpAmount'], 10),
        isEnabled: asBool(json['isEnabled']),
        tenantSmsEnabled: asBool(json['tenantSmsEnabled']),
        platformSmsEnabled: asBool(json['platformSmsEnabled']),
        hubtelSenderId: json['hubtelSenderId'] as String?,
        tenantSenderId: json['tenantSenderId'] as String?,
        hasHubtelCredentials: asBool(json['hasHubtelCredentials']),
        tenantHasHubtelCredentials: asBool(json['tenantHasHubtelCredentials']),
        hubtelManagedCentrally: asBool(json['hubtelManagedCentrally']),
        hubtelClientId: json['hubtelClientId'] as String?,
        activeProvider: json['activeProvider'] as String?,
        smsProvider: json['smsProvider'] as String?,
        hasBmsCredentials: asBool(json['hasBmsCredentials']),
        tenantHasBmsCredentials: asBool(json['tenantHasBmsCredentials']),
        bmsManagedCentrally: asBool(json['bmsManagedCentrally'], true),
        bmsApiKey: json['bmsApiKey'] as String?,
        whatsappPlatformEnabled: asBool(json['whatsappPlatformEnabled']),
        whatsappEnabled: asBool(json['whatsappEnabled']),
        whatsappTransactionalEnabled: asBool(json['whatsappTransactionalEnabled']),
        whatsappProvisioned: asBool(json['whatsappProvisioned']),
        whatsappStatus: (json['whatsappStatus'] as String?) ?? 'DISCONNECTED',
        whatsappConnectedNumber: json['whatsappConnectedNumber'] as String?,
        whatsappResellPrice: asDouble(json['whatsappResellPrice'], 0),
      );
}

/// The pairing QR for connecting a WhatsApp number (or the fact it's already
/// connected). `qr` is a data-URI/base64 image string the UI renders.
class WhatsappQr {
  const WhatsappQr({this.qr, this.connected = false, this.message});
  final String? qr;
  final bool connected;
  final String? message;

  factory WhatsappQr.fromJson(Map<String, dynamic> json) => WhatsappQr(
        qr: json['qr'] as String?,
        connected: asBool(json['connected']),
        message: json['message'] as String?,
      );
}

/// The resolved WhatsApp connection status.
class WhatsappStatus {
  const WhatsappStatus({this.connected = false, this.number, this.message});
  final bool connected;
  final String? number;
  final String? message;

  factory WhatsappStatus.fromJson(Map<String, dynamic> json) => WhatsappStatus(
        connected: asBool(json['connected']),
        number: json['number'] as String?,
        message: json['message'] as String?,
      );
}

class SmsTemplate {
  const SmsTemplate({
    required this.id,
    required this.name,
    required this.content,
    required this.type,
    required this.isSystem,
    required this.isActive,
  });

  final String id;
  final String name;
  final String content;
  final SmsTemplateType type;
  final bool isSystem;
  final bool isActive;

  factory SmsTemplate.fromJson(Map<String, dynamic> json) => SmsTemplate(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        content: (json['content'] ?? '').toString(),
        type: SmsTemplateType.fromWire(json['type'] as String?),
        isSystem: asBool(json['isSystem']),
        isActive: asBool(json['isActive'], true),
      );
}

/// One customer-notification message type (storefront order, pre-order, POS SMS
/// receipt, delivery status, gift). `content` is the effective message (custom if
/// set, else the built-in default); `defaultContent` is that default;
/// `isCustomized` is whether the owner has overridden it.
class OrderTemplate {
  const OrderTemplate({
    required this.type,
    required this.content,
    required this.defaultContent,
    required this.isCustomized,
  });

  final String type;
  final String content;
  final String defaultContent;
  final bool isCustomized;

  factory OrderTemplate.fromJson(String type, Map<String, dynamic> json) =>
      OrderTemplate(
        type: type,
        content: (json['content'] ?? '').toString(),
        defaultContent: (json['defaultContent'] ?? '').toString(),
        isCustomized: asBool(json['isCustomized']),
      );
}

class SmsCampaign {
  const SmsCampaign({
    required this.id,
    required this.campaignNumber,
    required this.name,
    required this.message,
    required this.status,
    required this.totalRecipients,
    required this.totalSent,
    required this.totalDelivered,
    required this.totalFailed,
    required this.estimatedCost,
    required this.actualCost,
    required this.createdAt,
    this.scheduledAt,
    this.segmentIds = const [],
    this.couponId,
    this.totalClicks = 0,
    this.channel = 'SMS',
    this.pausedReason,
  });

  final String id;
  final String campaignNumber;
  final String name;
  final String message;

  /// Delivery channel: 'SMS' | 'WHATSAPP'. Defaults to SMS for legacy campaigns.
  final String channel;

  /// Why the anti-ban guard auto-paused a WhatsApp campaign (null = not paused).
  final String? pausedReason;

  final SmsCampaignStatus status;
  final int totalRecipients;
  final int totalSent;
  final int totalDelivered;
  final int totalFailed;

  /// Total clicks on the campaign's tracked links (denormalized counter; the
  /// detailed breakdown comes from [SmsCampaignClicks]).
  final int totalClicks;
  final double estimatedCost;
  final double actualCost;
  final DateTime createdAt;
  final DateTime? scheduledAt;

  /// Audience segment ids this campaign targets, pulled out of the server DTO's
  /// `segments: [{ segment: { id, … } }]` shape. Lets the composer pre-select the
  /// audience chips when editing a draft.
  final List<String> segmentIds;

  /// The attached coupon's id, if any (`coupon.id` in the DTO). Pre-selects the
  /// coupon dropdown when editing a draft.
  final String? couponId;

  factory SmsCampaign.fromJson(Map<String, dynamic> json) => SmsCampaign(
        id: json['id'].toString(),
        campaignNumber: (json['campaignNumber'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        message: (json['message'] ?? '').toString(),
        channel: (json['channel'] as String?) ?? 'SMS',
        pausedReason: json['pausedReason'] as String?,
        status: SmsCampaignStatus.fromWire(json['status'] as String?),
        totalRecipients: asInt(json['totalRecipients']),
        totalClicks: asInt(json['totalClicks']),
        totalSent: asInt(json['totalSent']),
        totalDelivered: asInt(json['totalDelivered']),
        totalFailed: asInt(json['totalFailed']),
        estimatedCost: asDouble(json['estimatedCost']),
        actualCost: asDouble(json['actualCost']),
        createdAt: asDate(json['createdAt']),
        scheduledAt: asDateOrNull(json['scheduledAt']),
        segmentIds: (json['segments'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map((s) => (s['segment'] as Map<String, dynamic>?)?['id']?.toString())
            .whereType<String>()
            .toList(),
        couponId: (json['coupon'] as Map<String, dynamic>?)?['id']?.toString(),
      );
}

/// One per-recipient message in a campaign, for the campaign report's delivery
/// list. Mirrors the server's `messageToDto`.
class SmsMessage {
  const SmsMessage({
    required this.id,
    required this.phone,
    required this.status,
    required this.messageParts,
    required this.createdAt,
    this.chargedAmount,
    this.sentAt,
    this.deliveredAt,
    this.failedAt,
    this.errorMessage,
    this.customerName,
  });

  final String id;
  final String phone;

  /// `QUEUED` | `SENT` | `DELIVERED` | `FAILED` | `EXPIRED` | `REJECTED`.
  final String status;
  final int messageParts;
  final DateTime createdAt;
  final double? chargedAmount;
  final DateTime? sentAt;
  final DateTime? deliveredAt;
  final DateTime? failedAt;
  final String? errorMessage;
  final String? customerName;

  factory SmsMessage.fromJson(Map<String, dynamic> json) => SmsMessage(
        id: json['id'].toString(),
        phone: (json['phone'] ?? '').toString(),
        status: (json['status'] ?? '').toString(),
        messageParts: asInt(json['messageParts']),
        createdAt: asDate(json['createdAt']),
        chargedAmount:
            json['chargedAmount'] == null ? null : asDouble(json['chargedAmount']),
        sentAt: asDateOrNull(json['sentAt']),
        deliveredAt: asDateOrNull(json['deliveredAt']),
        failedAt: asDateOrNull(json['failedAt']),
        errorMessage: asStringOrNull(json['errorMessage']),
        customerName:
            asStringOrNull((json['customer'] as Map<String, dynamic>?)?['name']),
      );
}

/// A `{label, count}` slice of a campaign's clicks (by country or by device).
class SmsClickBucket {
  const SmsClickBucket({required this.label, required this.count});
  final String label;
  final int count;
}

/// Clicks on one tracked link within a campaign.
class SmsLinkClicks {
  const SmsLinkClicks({required this.destinationUrl, required this.clicks});
  final String destinationUrl;
  final int clicks;
}

/// Per-campaign link-click report (`GET /sms/campaigns/:id/clicks`). [hasLinks]
/// is false for campaigns whose message had no tracked links (older sends).
class SmsCampaignClicks {
  const SmsCampaignClicks({
    required this.hasLinks,
    required this.totalClicks,
    required this.uniqueClicks,
    required this.byCountry,
    required this.byDevice,
    required this.byLink,
  });

  final bool hasLinks;
  final int totalClicks;
  final int uniqueClicks;
  final List<SmsClickBucket> byCountry;
  final List<SmsClickBucket> byDevice;
  final List<SmsLinkClicks> byLink;

  factory SmsCampaignClicks.fromJson(Map<String, dynamic> json) => SmsCampaignClicks(
        hasLinks: asBool(json['hasLinks']),
        totalClicks: asInt(json['totalClicks']),
        uniqueClicks: asInt(json['uniqueClicks']),
        byCountry: (json['byCountry'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map((m) => SmsClickBucket(
                label: (m['country'] ?? 'Unknown').toString(),
                count: asInt(m['count'])))
            .toList(),
        byDevice: (json['byDevice'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map((m) => SmsClickBucket(
                label: (m['device'] ?? 'unknown').toString(),
                count: asInt(m['count'])))
            .toList(),
        byLink: (json['byLink'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map((m) => SmsLinkClicks(
                destinationUrl: (m['destinationUrl'] ?? '').toString(),
                clicks: asInt(m['clicks'])))
            .toList(),
      );
}

class SmsDashboardStats {
  const SmsDashboardStats({
    required this.walletBalance,
    required this.messagesToday,
    required this.messagesThisMonth,
    required this.monthlyDeliveryRate,
    required this.monthlySpend,
  });

  final double walletBalance;
  final int messagesToday;
  final int messagesThisMonth;
  final double monthlyDeliveryRate;
  final double monthlySpend;

  factory SmsDashboardStats.fromJson(Map<String, dynamic> json) =>
      SmsDashboardStats(
        walletBalance: asDouble(json['walletBalance']),
        messagesToday: asInt(json['messagesToday']),
        messagesThisMonth: asInt(json['messagesThisMonth']),
        monthlyDeliveryRate: asDouble(json['monthlyDeliveryRate']),
        monthlySpend: asDouble(json['monthlySpend']),
      );
}

class CustomerSegment {
  const CustomerSegment({
    required this.id,
    required this.name,
    required this.type,
    required this.customerCount,
    required this.isActive,
    this.description,
    this.groupId,
  });

  final String id;
  final String name;

  /// One of `ALL`, `TIER_BASED`, `RULE_BASED`, `MANUAL`, `GROUP_BASED`.
  final String type;
  final int customerCount;
  final bool isActive;
  final String? description;

  /// Set when [type] is `GROUP_BASED` — the customer group this segment targets.
  final String? groupId;

  /// Short, human label for the segment's audience [type] (Group / Tier /
  /// All / Rule / Manual), used for the composer's audience chips.
  String get typeLabel => switch (type) {
        'GROUP_BASED' => 'Group',
        'TIER_BASED' => 'Tier',
        'ALL' => 'All',
        'RULE_BASED' => 'Rule',
        'MANUAL' => 'Manual',
        _ => 'Segment',
      };

  factory CustomerSegment.fromJson(Map<String, dynamic> json) => CustomerSegment(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        type: (json['type'] ?? '').toString(),
        customerCount: asInt(json['customerCount']),
        isActive: asBool(json['isActive'], true),
        description: asStringOrNull(json['description']),
        groupId: asStringOrNull(json['groupId']),
      );
}

/// The authoritative pre-send bill, from `POST /sms/campaigns/preview-cost`
/// (an unsaved draft, for the live composer) or `POST /sms/campaigns/:id/
/// cost-preview` (a saved one).
///
/// These are exact, not estimates: the server resolves the merge tags for every
/// recipient and counts the parts of the message each one will actually receive,
/// including the opt-out footer it appends. [totalCost] is precisely what `send`
/// will debit from the wallet.
class SmsCostPreview {
  const SmsCostPreview({
    required this.recipientCount,
    required this.costPerMessage,
    required this.costPerSms,
    required this.estimatedPartsPerRecipient,
    required this.costPerRecipient,
    required this.encoding,
    required this.charCount,
    required this.totalCost,
    required this.walletBalance,
    required this.hasSufficientBalance,
    required this.deficit,
    this.totalParts = 0,
    this.minPartsPerRecipient = 0,
    this.maxPartsPerRecipient = 0,
    this.balanceAfter = 0,
    this.optOutFooter = true,
    this.smsEnabled = true,
  });

  final int recipientCount;
  final double costPerMessage;
  final double costPerSms;

  /// Worst-case parts for a single recipient. Prefer [minPartsPerRecipient] /
  /// [maxPartsPerRecipient], which show the real spread once names are merged in.
  final int estimatedPartsPerRecipient;
  final double costPerRecipient;

  /// `'GSM-7'` or `'UCS-2'`.
  final String encoding;
  final int charCount;
  final double totalCost;
  final double walletBalance;
  final bool hasSufficientBalance;

  /// Amount the wallet falls short by when [hasSufficientBalance] is false; 0
  /// otherwise.
  final double deficit;

  /// Exact number of billable SMS parts across the whole audience.
  final int totalParts;

  /// Fewest / most parts any one recipient's resolved message costs. They differ
  /// when a merge tag (a long customer name) tips some messages over a part
  /// boundary — which is exactly the case a flat per-recipient estimate hides.
  final int minPartsPerRecipient;
  final int maxPartsPerRecipient;

  /// Wallet balance once this campaign is paid for. Negative when short.
  final double balanceAfter;

  /// The store appends "Reply STOP to opt out" — billed as part of the message.
  final bool optOutFooter;

  /// SMS sending is switched on for this store (platform AND tenant switches).
  final bool smsEnabled;

  /// True when the parts-per-recipient varies across the audience.
  bool get partsVary =>
      maxPartsPerRecipient > minPartsPerRecipient && recipientCount > 0;

  factory SmsCostPreview.fromJson(Map<String, dynamic> json) => SmsCostPreview(
        recipientCount: asInt(json['recipientCount']),
        costPerMessage: asDouble(json['costPerMessage']),
        costPerSms: asDouble(json['costPerSms']),
        estimatedPartsPerRecipient: asInt(json['estimatedPartsPerRecipient']),
        costPerRecipient: asDouble(json['costPerRecipient']),
        encoding: (json['encoding'] ?? '').toString(),
        charCount: asInt(json['charCount']),
        totalCost: asDouble(json['totalCost']),
        walletBalance: asDouble(json['walletBalance']),
        hasSufficientBalance: asBool(json['hasSufficientBalance']),
        deficit: asDouble(json['deficit']),
        totalParts: asInt(json['totalParts']),
        minPartsPerRecipient: asInt(json['minPartsPerRecipient']),
        maxPartsPerRecipient: asInt(json['maxPartsPerRecipient']),
        balanceAfter: asDouble(json['balanceAfter']),
        optOutFooter: asBool(json['optOutFooter'], true),
        smsEnabled: asBool(json['smsEnabled'], true),
      );
}
