import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';

/// Tenant admin config for online payments: which Paystack account collects
/// (own vs GoFoodBase central) and the online processing fee. Backed by the
/// server's `/payment-settings` routes.

/// The fulfilment types the storefront offers. Always all three — nothing hides one,
/// so each must keep a payment method the customer can actually use.
enum Fulfillment {
  delivery('DELIVERY', 'Delivery', 'Pay on delivery'),
  pickup('PICKUP', 'Pickup', 'Pay on pickup'),
  dineIn('DINE_IN', 'Dine-in', 'Pay at the counter');

  const Fulfillment(this.wire, this.label, this.payLaterLabel);

  final String wire;
  final String label;

  /// What the cash option is called for this type — the same words the customer sees
  /// on the checkout button, so the admin is configuring the thing they can picture.
  final String payLaterLabel;
}

/// What one fulfilment type accepts.
class PaymentModes {
  const PaymentModes({required this.online, required this.payLater});

  final bool online;
  final bool payLater;

  /// Absent = enabled, matching the server (a settings doc predating per-type modes
  /// has no matrix and must keep behaving as it did).
  factory PaymentModes.fromJson(Map<String, dynamic>? j) => PaymentModes(
        online: j?['online'] != false,
        payLater: j?['payLater'] != false,
      );

  PaymentModes copyWith({bool? online, bool? payLater}) => PaymentModes(
        online: online ?? this.online,
        payLater: payLater ?? this.payLater,
      );

  Map<String, dynamic> toJson() => {'online': online, 'payLater': payLater};
}

class PaymentSettings {
  const PaymentSettings({
    required this.onlinePayEnabled,
    required this.onlineProcessingFeePercent,
    required this.payOnDeliveryEnabled,
    required this.storefrontPayments,
    required this.paystackMode,
    required this.onlinePaymentsOwnKeys,
    required this.hasOwnPaystackKeys,
    required this.onlinePaymentsReady,
    required this.paystackGatewayEnabled,
  });

  final bool onlinePayEnabled;
  final double onlineProcessingFeePercent;

  /// Whether the storefront offers pay-on-delivery / collection (cash) AT ALL. The
  /// server DERIVES this from [storefrontPayments], so it is read-only here.
  final bool payOnDeliveryEnabled;

  /// What each fulfilment type accepts — the thing this page edits.
  final Map<Fulfillment, PaymentModes> storefrontPayments;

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
        storefrontPayments: {
          for (final f in Fulfillment.values)
            f: PaymentModes.fromJson(
              (j['storefrontPayments'] as Map<String, dynamic>?)?[f.wire]
                  as Map<String, dynamic>?,
            ),
        },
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

  /// Update the payment modes and/or the processing fee.
  ///
  /// Sending [storefrontPayments] is enough: the server DERIVES the two master
  /// switches from it, so they can never disagree with the matrix. The masters are
  /// still accepted on their own for older clients.
  Future<void> update({
    bool? onlinePayEnabled,
    double? onlineProcessingFeePercent,
    bool? payOnDeliveryEnabled,
    Map<Fulfillment, PaymentModes>? storefrontPayments,
  }) async {
    await _api.put<void>(
      '/payment-settings',
      body: {
        if (onlinePayEnabled != null) 'onlinePayEnabled': onlinePayEnabled,
        if (onlineProcessingFeePercent != null)
          'onlineProcessingFeePercent': onlineProcessingFeePercent,
        if (payOnDeliveryEnabled != null)
          'payOnDeliveryEnabled': payOnDeliveryEnabled,
        if (storefrontPayments != null)
          'storefrontPayments': {
            for (final e in storefrontPayments.entries) e.key.wire: e.value.toJson(),
          },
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
