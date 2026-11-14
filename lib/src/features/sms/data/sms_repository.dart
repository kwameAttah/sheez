import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../models/enums.dart';
import '../../../models/provider_test_result.dart';
import '../../../models/sms.dart';

/// Port of `../client/src/api/sms.ts`.
class SmsRepository {
  SmsRepository(this._api);
  final ApiClient _api;

  // ---- dashboard ----
  Future<SmsDashboardStats> dashboard() => _api.get<SmsDashboardStats>(
        '/sms/dashboard/stats',
        parse: (d) => SmsDashboardStats.fromJson(d as Map<String, dynamic>),
      );

  // ---- wallet ----
  // `forTenant`, when set, targets a specific store via a per-request
  // x-acting-tenant header — so platform staff can browse one store's wallet
  // (SMS wallet master-detail) without changing the global "managing" store.
  static Map<String, dynamic>? _actingHeader(String? forTenant) =>
      (forTenant != null && forTenant.isNotEmpty)
          ? {'x-acting-tenant': forTenant}
          : null;

  Future<SmsWallet> wallet({String? forTenant}) => _api.get<SmsWallet>(
      '/sms/wallet',
      headers: _actingHeader(forTenant),
      parse: (d) => SmsWallet.fromJson(d as Map<String, dynamic>));

  /// The Wallet page payload: wallet mode, balance(s), per-channel prices.
  Future<WalletOverview> walletOverview() => _api.get<WalletOverview>(
      '/sms/wallet/overview',
      parse: (d) => WalletOverview.fromJson(d as Map<String, dynamic>));

  Future<Paginated<SmsWalletTransaction>> walletTransactions(
          {int page = 1, String? walletKey, String? forTenant}) =>
      _api.getPaginated('/sms/wallet/transactions',
          query: {
            'page': page,
            'limit': 30,
            if (walletKey != null) 'walletKey': walletKey,
          },
          headers: _actingHeader(forTenant),
          parseItem: SmsWalletTransaction.fromJson);

  /// Reads the SMS/payments config (Paystack gateway state, whether keys are
  /// configured, and whether they are the tenant's own or the central gateway).
  Future<SmsConfig> smsConfig({String? forTenant}) => _api.get<SmsConfig>(
      '/sms/config',
      headers: _actingHeader(forTenant),
      parse: (d) => SmsConfig.fromJson(d as Map<String, dynamic>));

  /// Saves this tenant's own Paystack keys (encrypted server-side). Pass a null
  /// or empty value to clear a key and fall back to the platform gateway. Sends
  /// only the provided fields.
  Future<void> updatePaystackKeys({String? publicKey, String? secretKey}) =>
      _api.put<void>(
        '/sms/config/paystack',
        body: {
          if (publicKey != null) 'paystackPublicKey': publicKey,
          if (secretKey != null) 'paystackSecretKey': secretKey,
        },
        parse: (_) {},
      );

  /// Toggles this tenant's SMS enable switch and/or sets its sender ID. Sends
  /// only the provided fields (server requires at least one). [forTenant]
  /// targets a specific store from the console master-detail.
  Future<void> updateSmsConfig(
          {bool? isEnabled, String? hubtelSenderId, String? forTenant}) =>
      _api.put<void>(
        '/sms/config',
        headers: _actingHeader(forTenant),
        body: {
          if (isEnabled != null) 'isEnabled': isEnabled,
          if (hubtelSenderId != null) 'hubtelSenderId': hubtelSenderId,
        },
        parse: (_) {},
      );

  /// Saves this tenant's own Hubtel account credentials (encrypted server-side).
  /// Both must be set to override the central gateway; pass empty strings to
  /// clear them and fall back to central. Sends only the provided fields.
  Future<void> updateHubtelKeys({String? clientId, String? clientSecret}) =>
      _api.put<void>(
        '/sms/config/hubtel',
        body: {
          if (clientId != null) 'hubtelClientId': clientId,
          if (clientSecret != null) 'hubtelClientSecret': clientSecret,
        },
        parse: (_) {},
      );

  /// Saves this store's own BMS/mNotify API key (encrypted server-side). Pass an
  /// empty string to clear it and fall back to the central gateway.
  Future<void> updateBmsKey({String? apiKey}) => _api.put<void>(
        '/sms/config/bms',
        body: {
          if (apiKey != null) 'bmsApiKey': apiKey,
        },
        parse: (_) {},
      );

  /// Sets this store's SMS-provider override: 'HUBTEL', 'BMS', or null to clear
  /// it and follow the platform's active provider. The server refuses a switch to
  /// a provider that has no resolvable key.
  Future<void> updateSmsProvider(String? provider) => _api.put<void>(
        '/sms/config',
        body: {'smsProvider': provider},
        parse: (_) {},
      );

  /// Validates this tenant's resolved Paystack keys against Paystack (the server
  /// calls the authenticated GET /balance). No money moves.
  Future<ProviderTestResult> testPaystackKeys() =>
      _api.post<ProviderTestResult>(
        '/sms/config/paystack/test',
        parse: (d) => ProviderTestResult.fromJson(d as Map<String, dynamic>),
      );

  /// Sends a REAL test SMS to [to] through the resolved Hubtel account. A
  /// success means Hubtel accepted it — delivery still needs an approved sender.
  Future<ProviderTestResult> testHubtelKeys(String to) =>
      _api.post<ProviderTestResult>(
        '/sms/config/hubtel/test',
        body: {'to': to},
        parse: (d) => ProviderTestResult.fromJson(d as Map<String, dynamic>),
      );

  /// Sends a REAL test SMS to [to] through the resolved BMS account.
  Future<ProviderTestResult> testBmsKey(String to) =>
      _api.post<ProviderTestResult>(
        '/sms/config/bms/test',
        body: {'to': to},
        parse: (d) => ProviderTestResult.fromJson(d as Map<String, dynamic>),
      );

  // ── WhatsApp (waapi) channel ────────────────────────────────────────────────

  /// Platform-wide waapi gateway config (SYSTEM_ADMIN). The token is stored
  /// encrypted; omit it to keep the saved one. Sending only `isEnabled` flips the
  /// switch without touching the token.
  Future<void> updateWhatsappCentral({
    String? apiToken,
    bool? isEnabled,
    double? resellPrice,
    double? baseCost,
  }) =>
      _api.put<void>(
        '/sms/config/whatsapp/central',
        body: {
          if (apiToken != null) 'apiToken': apiToken,
          if (isEnabled != null) 'isEnabled': isEnabled,
          if (resellPrice != null) 'resellPrice': resellPrice,
          if (baseCost != null) 'baseCost': baseCost,
        },
        parse: (_) {},
      );

  /// SYSTEM_ADMIN: this tenant's WhatsApp price override + anti-ban knobs.
  /// Absent fields keep the stored value; explicit null clears back to the
  /// central price / library defaults. [clearResellPrice] etc. send the nulls.
  Future<void> updateWhatsappCost({
    double? resellPriceOverride,
    bool clearResellPrice = false,
    int? dailyCapOverride,
    bool clearDailyCap = false,
    double? maxFailureRatePercent,
    bool clearMaxFailureRate = false,
    ({int start, int end})? quietHours,
    bool clearQuietHours = false,
  }) =>
      _api.put<void>(
        '/sms/config/whatsapp/cost',
        body: {
          if (resellPriceOverride != null || clearResellPrice)
            'whatsappResellPriceOverride':
                clearResellPrice ? null : resellPriceOverride,
          if (dailyCapOverride != null || clearDailyCap)
            'whatsappDailyCapOverride':
                clearDailyCap ? null : dailyCapOverride,
          if (maxFailureRatePercent != null || clearMaxFailureRate)
            'whatsappMaxFailureRatePercent':
                clearMaxFailureRate ? null : maxFailureRatePercent,
          if (quietHours != null || clearQuietHours)
            'whatsappQuietHours': clearQuietHours
                ? null
                : {'start': quietHours!.start, 'end': quietHours.end},
        },
        parse: (_) {},
      );

  /// Proves the saved waapi token authenticates (server calls GET /instances),
  /// without creating a billable instance. SYSTEM_ADMIN.
  Future<ProviderTestResult> testWhatsappToken() =>
      _api.post<ProviderTestResult>(
        '/sms/config/whatsapp/test',
        parse: (d) => ProviderTestResult.fromJson(d as Map<String, dynamic>),
      );

  /// Provisions this tenant's waapi instance (SYSTEM_ADMIN only). Returns the
  /// refreshed config after the module is turned on.
  Future<SmsConfig> provisionWhatsapp() async {
    await _api.post<void>('/sms/config/whatsapp/provision', parse: (_) {});
    return smsConfig();
  }

  /// Points this store's WhatsApp number at the secure address that receives
  /// incoming messages (SYSTEM_ADMIN only). Needed once per store before the
  /// WhatsApp inbox shows anything.
  Future<void> registerWhatsappWebhook() =>
      _api.post<void>('/sms/config/whatsapp/webhook', parse: (_) {});

  /// The pairing QR (data-URI/base64) for the owner to scan, and whether the
  /// number is already connected.
  Future<WhatsappQr> whatsappQr() => _api.get<WhatsappQr>(
        '/sms/config/whatsapp/qr',
        parse: (d) => WhatsappQr.fromJson(d as Map<String, dynamic>),
      );

  /// Polls + persists the connection status; returns {connected, number}.
  Future<WhatsappStatus> whatsappStatus() => _api.get<WhatsappStatus>(
        '/sms/config/whatsapp/status',
        parse: (d) => WhatsappStatus.fromJson(d as Map<String, dynamic>),
      );

  /// Disconnects the connected number.
  Future<SmsConfig> whatsappLogout() => _api.post<SmsConfig>(
        '/sms/config/whatsapp/logout',
        parse: (d) => SmsConfig.fromJson(d as Map<String, dynamic>),
      );

  /// Owner: set the WhatsApp routing toggles (module on, transactional-via-WhatsApp).
  Future<SmsConfig> updateWhatsappToggles({
    bool? whatsappEnabled,
    bool? whatsappTransactionalEnabled,
  }) =>
      _api.put<SmsConfig>(
        '/sms/config/whatsapp',
        body: {
          if (whatsappEnabled != null) 'whatsappEnabled': whatsappEnabled,
          if (whatsappTransactionalEnabled != null)
            'whatsappTransactionalEnabled': whatsappTransactionalEnabled,
        },
        parse: (d) => SmsConfig.fromJson(d as Map<String, dynamic>),
      );

  /// Starts a Paystack top-up. Returns the hosted-checkout handoff to open.
  /// [walletKey] targets a per-service wallet (separate walletMode only);
  /// omitted = the default messaging wallet, byte-identical to before.
  Future<SmsTopUpInit> topUp({
    required double amount,
    required String email,
    required String callbackUrl,
    String? walletKey,
  }) =>
      _api.post<SmsTopUpInit>('/sms/wallet/top-up',
          body: {
            'amount': amount,
            'email': email,
            'callbackUrl': callbackUrl,
            if (walletKey != null) 'walletKey': walletKey,
          },
          parse: (d) => SmsTopUpInit.fromJson(d as Map<String, dynamic>));

  /// Confirms the Paystack payment for [reference] and credits the wallet,
  /// returning the server's status message. Idempotent server-side.
  Future<String> verifyTopUp(String reference) => _api.get<String>(
        '/sms/wallet/verify/$reference',
        parse: (d) =>
            ((d as Map<String, dynamic>)['message'] ?? 'Wallet updated')
                .toString(),
      );

  // ---- templates ----
  Future<List<SmsTemplate>> templates() => _api.get<List<SmsTemplate>>(
        '/sms/templates',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(SmsTemplate.fromJson)
            .toList(),
      );

  Future<SmsTemplate> createTemplate(
          {required String name, required String content, SmsTemplateType type = SmsTemplateType.marketing}) =>
      _api.post<SmsTemplate>('/sms/templates',
          body: {'name': name, 'content': content, 'type': type.wire},
          parse: (d) => SmsTemplate.fromJson(d as Map<String, dynamic>));

  /// Edits a template's name and/or message. The server 409s if [name] collides
  /// with another template. Sends only the provided fields.
  Future<SmsTemplate> updateTemplate(String id,
          {String? name, String? content}) =>
      _api.put<SmsTemplate>('/sms/templates/$id',
          body: {
            if (name != null) 'name': name,
            if (content != null) 'content': content,
          },
          parse: (d) => SmsTemplate.fromJson(d as Map<String, dynamic>));

  Future<void> deleteTemplate(String id) => _api.delete('/sms/templates/$id');

  // ---- order-notification message templates (per-feature customer SMS) ----
  /// All customer-notification message templates, keyed by type. Each carries the
  /// effective `content` (custom → default), the built-in `defaultContent`, and
  /// whether it `isCustomized`.
  Future<Map<String, OrderTemplate>> orderTemplates() =>
      _api.get<Map<String, OrderTemplate>>(
        '/sms/config/order-templates',
        parse: (d) => (d as Map<String, dynamic>).map(
          (k, v) =>
              MapEntry(k, OrderTemplate.fromJson(k, v as Map<String, dynamic>)),
        ),
      );

  /// Save a custom message for one notification type (owner-editable).
  Future<void> updateOrderTemplate(String type, String content) =>
      _api.put<void>(
        '/sms/config/order-templates/$type',
        body: {'content': content},
        parse: (_) {},
      );

  /// Reset one notification type back to its built-in default.
  Future<void> resetOrderTemplate(String type) =>
      _api.delete('/sms/config/order-templates/$type');

  // ---- segments ----
  Future<List<CustomerSegment>> segments() => _api.get<List<CustomerSegment>>(
        '/sms/segments',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(CustomerSegment.fromJson)
            .toList(),
      );

  // ---- campaigns ----
  Future<Paginated<SmsCampaign>> campaigns({int page = 1}) =>
      _api.getPaginated('/sms/campaigns',
          query: {'page': page, 'limit': 25}, parseItem: SmsCampaign.fromJson);

  /// A single campaign with its live totals (for the report screen).
  Future<SmsCampaign> getCampaign(String id) => _api.get<SmsCampaign>(
        '/sms/campaigns/$id',
        parse: (d) => SmsCampaign.fromJson(d as Map<String, dynamic>),
      );

  /// Per-recipient message ledger for a campaign (paginated).
  Future<Paginated<SmsMessage>> campaignMessages(String id,
          {int page = 1, String? status}) =>
      _api.getPaginated('/sms/campaigns/$id/messages',
          query: {
            'page': page,
            'limit': 50,
            if (status != null) 'status': status,
          },
          parseItem: SmsMessage.fromJson);

  /// On-demand Hubtel delivery poll — updates delivered/failed counts. Returns the
  /// server's `{ checked, delivered, failed, pending }`.
  Future<Map<String, dynamic>> checkDelivery(String id) =>
      _api.post<Map<String, dynamic>>('/sms/campaigns/$id/check-delivery',
          parse: (d) => (d as Map<String, dynamic>?) ?? const {});

  /// Link-click report for a campaign (totals, country, device, per-link).
  Future<SmsCampaignClicks> campaignClicks(String id) =>
      _api.get<SmsCampaignClicks>('/sms/campaigns/$id/clicks',
          parse: (d) => SmsCampaignClicks.fromJson(d as Map<String, dynamic>));

  /// Creates a campaign. Passing [scheduledAt] creates it already SCHEDULED (the
  /// server rejects a time in the past); omitting it creates a DRAFT.
  Future<SmsCampaign> createCampaign({
    required String name,
    required String message,
    List<String> segmentIds = const [],
    DateTime? scheduledAt,
    String channel = 'SMS',
  }) =>
      _api.post<SmsCampaign>('/sms/campaigns',
          body: {
            'name': name,
            'message': message,
            if (segmentIds.isNotEmpty) 'segmentIds': segmentIds,
            if (scheduledAt != null)
              'scheduledAt': scheduledAt.toUtc().toIso8601String(),
            'channel': channel,
          },
          parse: (d) => SmsCampaign.fromJson(d as Map<String, dynamic>));

  /// Edits a DRAFT campaign's content (name, message, audience, coupon). The
  /// server rejects edits to any campaign that has left DRAFT. Pass a null
  /// [couponId] to detach the coupon. Scheduling is a separate step
  /// ([scheduleCampaign]) — a plain update sets a send time but leaves the
  /// campaign a DRAFT, which would never actually send.
  Future<SmsCampaign> updateCampaign(
    String id, {
    required String name,
    required String message,
    required List<String> segmentIds,
    String? couponId,
    String? channel,
  }) =>
      _api.put<SmsCampaign>('/sms/campaigns/$id',
          body: {
            'name': name,
            'message': message,
            'segmentIds': segmentIds,
            'couponId': couponId,
            if (channel != null) 'channel': channel,
          },
          parse: (d) => SmsCampaign.fromJson(d as Map<String, dynamic>));

  /// Deletes a campaign that never went out (draft / scheduled / cancelled). The
  /// server refuses to delete one that is sending or has already sent.
  Future<void> deleteCampaign(String id) => _api.delete('/sms/campaigns/$id');

  /// Duplicates a campaign into a fresh draft (works for any source status) and
  /// returns the new draft.
  Future<SmsCampaign> duplicateCampaign(String id) =>
      _api.post<SmsCampaign>('/sms/campaigns/$id/duplicate',
          parse: (d) => SmsCampaign.fromJson(d as Map<String, dynamic>));

  /// Authoritative pre-send recipient/parts/cost preview + wallet balance.
  /// Used by the Send confirmation to show the bill and block on insufficient
  /// balance.
  Future<SmsCostPreview> costPreview(String id) => _api.post<SmsCostPreview>(
        '/sms/campaigns/$id/cost-preview',
        parse: (d) => SmsCostPreview.fromJson(d as Map<String, dynamic>),
      );

  /// Prices an UNSAVED draft, so the composer can show live recipients/parts/cost
  /// against the wallet balance while the message is still being typed. Same
  /// figures `send` will actually charge.
  Future<SmsCostPreview> previewCampaignCost({
    required String message,
    required List<String> segmentIds,
    String? couponId,
    String channel = 'SMS',
  }) =>
      _api.post<SmsCostPreview>(
        '/sms/campaigns/preview-cost',
        body: {
          'message': message,
          'segmentIds': segmentIds,
          if (couponId != null) 'couponId': couponId,
          'channel': channel,
        },
        parse: (d) => SmsCostPreview.fromJson(d as Map<String, dynamic>),
      );

  Future<void> sendCampaign(String id) =>
      _api.post<void>('/sms/campaigns/$id/send', parse: (_) {});

  /// Schedules a draft (or already-scheduled) campaign to send at [when].
  /// The server rejects times in the past.
  Future<void> scheduleCampaign(String id, DateTime when) =>
      _api.post<void>('/sms/campaigns/$id/schedule',
          body: {'scheduledAt': when.toUtc().toIso8601String()},
          parse: (_) {});

  Future<void> cancelCampaign(String id) =>
      _api.post<void>('/sms/campaigns/$id/cancel', parse: (_) {});
}

final smsRepositoryProvider =
    Provider<SmsRepository>((ref) => SmsRepository(ref.watch(apiClientProvider)));

final smsDashboardProvider = FutureProvider.autoDispose<SmsDashboardStats>(
  (ref) => ref.watch(smsRepositoryProvider).dashboard(),
);
final smsWalletProvider = FutureProvider.autoDispose<SmsWallet>(
  (ref) => ref.watch(smsRepositoryProvider).wallet(),
);
final smsWalletTxnsProvider =
    FutureProvider.autoDispose<Paginated<SmsWalletTransaction>>(
  (ref) => ref.watch(smsRepositoryProvider).walletTransactions(),
);
final smsConfigProvider = FutureProvider.autoDispose<SmsConfig>(
  (ref) => ref.watch(smsRepositoryProvider).smsConfig(),
);
final smsTemplatesProvider = FutureProvider.autoDispose<List<SmsTemplate>>(
  (ref) => ref.watch(smsRepositoryProvider).templates(),
);
final orderTemplatesProvider =
    FutureProvider.autoDispose<Map<String, OrderTemplate>>(
  (ref) => ref.watch(smsRepositoryProvider).orderTemplates(),
);
final smsSegmentsProvider = FutureProvider.autoDispose<List<CustomerSegment>>(
  (ref) => ref.watch(smsRepositoryProvider).segments(),
);
final smsCampaignsProvider =
    FutureProvider.autoDispose<Paginated<SmsCampaign>>(
  (ref) => ref.watch(smsRepositoryProvider).campaigns(),
);

/// A single campaign's live totals, keyed by id (for the report screen).
final smsCampaignProvider =
    FutureProvider.autoDispose.family<SmsCampaign, String>(
  (ref, id) => ref.watch(smsRepositoryProvider).getCampaign(id),
);

/// First page of a campaign's per-recipient messages, keyed by id.
final smsCampaignMessagesProvider =
    FutureProvider.autoDispose.family<Paginated<SmsMessage>, String>(
  (ref, id) => ref.watch(smsRepositoryProvider).campaignMessages(id),
);

/// A campaign's link-click report, keyed by id.
final smsCampaignClicksProvider =
    FutureProvider.autoDispose.family<SmsCampaignClicks, String>(
  (ref, id) => ref.watch(smsRepositoryProvider).campaignClicks(id),
);
