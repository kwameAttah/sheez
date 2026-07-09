import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';

/// Tenant admin config for online payments: which Paystack account collects
/// (own vs GoFoodBase central) and the online processing fee. Backed by the
/// server's `/payment-settings` routes.

class PaymentSettings {
  const PaymentSettings({
    required this.onlinePayEnabled,
    required this.onlineProcessingFeePercent,
    required this.payOnDeliveryEnabled,
    required this.paystackMode,
    required this.onlinePaymentsOwnKeys,
    required this.hasOwnPaystackKeys,
    required this.onlinePaymentsReady,
    required this.paystackGatewayEnabled,
  });

  final bool onlinePayEnabled;
  final double onlineProcessingFeePercent;

  /// Whether the storefront offers pay-on-delivery / collection (cash). Default
  /// true; legacy tenants keep cash on until an admin turns it off.
  final bool payOnDeliveryEnabled;

  /// 'OWN' | 'CENTRAL'
  final String paystackMode;
  final bool onlinePaymentsOwnKeys;
  final bool hasOwnPaystackKeys;
  final bool onlinePaymentsReady;
  final bool paystackGatewayEnabled;

  bool get isOwn => paystackMode == 'OWN';

  factory PaymentSettings.fromJson(Map<String, dynamic> j) => PaymentSettings(
        onlinePayEnabled: j['onlinePayEnabled'] == true,
        onlineProcessingFeePercent:
            (j['onlineProcessingFeePercent'] as num?)?.toDouble() ?? 0,
        payOnDeliveryEnabled: j['payOnDeliveryEnabled'] != false,
        paystackMode: (j['paystackMode'] as String?) ?? 'CENTRAL',
        onlinePaymentsOwnKeys: j['onlinePaymentsOwnKeys'] == true,
        hasOwnPaystackKeys: j['hasOwnPaystackKeys'] == true,
        onlinePaymentsReady: j['onlinePaymentsReady'] == true,
        paystackGatewayEnabled: j['paystackGatewayEnabled'] == true,
      );
}

class PaymentConfigRepository {
  PaymentConfigRepository(this._api);
  final ApiClient _api;

  Future<PaymentSettings> getStatus() => _api.get(
        '/payment-settings',
        parse: (d) => PaymentSettings.fromJson(d as Map<String, dynamic>),
      );

  /// Update the online-pay switch and/or the processing fee. Returns the raw
  /// store settings (caller invalidates the status provider).
  Future<void> update({
    bool? onlinePayEnabled,
    double? onlineProcessingFeePercent,
    bool? payOnDeliveryEnabled,
  }) async {
    await _api.put<void>(
      '/payment-settings',
      body: {
        if (onlinePayEnabled != null) 'onlinePayEnabled': onlinePayEnabled,
        if (onlineProcessingFeePercent != null)
          'onlineProcessingFeePercent': onlineProcessingFeePercent,
        if (payOnDeliveryEnabled != null)
          'payOnDeliveryEnabled': payOnDeliveryEnabled,
      },
      parse: (_) {},
    );
  }

  /// Choose the collecting account. For OWN, pass both keys (or leave null to
  /// keep the keys already on file). For CENTRAL, keys are ignored.
  Future<void> setMode({
    required String mode,
    String? paystackPublicKey,
    String? paystackSecretKey,
  }) async {
    await _api.put<void>(
      '/payment-settings/keys',
      body: {
        'mode': mode,
        if (paystackPublicKey != null && paystackPublicKey.isNotEmpty)
          'paystackPublicKey': paystackPublicKey,
        if (paystackSecretKey != null && paystackSecretKey.isNotEmpty)
          'paystackSecretKey': paystackSecretKey,
      },
      parse: (_) {},
    );
  }
}

final paymentConfigRepositoryProvider = Provider<PaymentConfigRepository>(
  (ref) => PaymentConfigRepository(ref.watch(apiClientProvider)),
);

final paymentSettingsProvider = FutureProvider.autoDispose<PaymentSettings>(
  (ref) => ref.watch(paymentConfigRepositoryProvider).getStatus(),
);
