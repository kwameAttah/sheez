import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';
import '../../sms/presentation/paystack_checkout_page.dart';
import '../data/storefront_repository.dart';

enum PaystackStatus {
  /// Verified paid (mobile flow, callback intercepted + verified).
  paid,

  /// Web flow: checkout opened in a browser tab; the order already exists as
  /// PENDING and the server webhook reconciles. The caller should land on the
  /// confirmation screen in a "payment pending" state, offering a manual verify
  /// against [PaystackResult.reference].
  pendingWeb,

  /// Customer closed the checkout without paying.
  cancelled,

  /// Initialisation or opening the checkout failed.
  failed,
}

class PaystackResult {
  const PaystackResult(this.status, {this.reference, this.error});
  final PaystackStatus status;
  final String? reference;
  final String? error;
}

/// Runs Paystack for an **already-created** public order (mirrors the SMS
/// top-up flow). On mobile it shows [PaystackCheckoutPage] (an in-app WebView
/// that intercepts the callback redirect) and verifies the reference. On web —
/// where `webview_flutter` has no implementation — it opens the hosted checkout
/// in a browser tab and returns [PaystackStatus.pendingWeb] so the caller can
/// offer a manual verify; the order is already PENDING and reconciles via the
/// server webhook regardless.
class StorefrontPaystack {
  const StorefrontPaystack._();

  static Future<PaystackResult> pay(
    BuildContext context,
    WidgetRef ref, {
    required String slug,
    required String orderId,
    required double amount,
    String? email,
  }) async {
    final repo = ref.read(storefrontRepositoryProvider);
    final callbackUrl = AppConfig.publicOrderUrl(slug);
    try {
      final init = await repo.initializePayment(
        slug,
        orderId: orderId,
        amount: amount,
        email: email,
      );
      if (!context.mounted) {
        return const PaystackResult(PaystackStatus.cancelled);
      }

      if (kIsWeb) {
        final ok = await launchUrl(
          Uri.parse(init.authorizationUrl),
          webOnlyWindowName: '_blank',
        );
        return ok
            ? PaystackResult(PaystackStatus.pendingWeb, reference: init.reference)
            : const PaystackResult(
                PaystackStatus.failed,
                error: 'Could not open the Paystack checkout.',
              );
      }

      final paid = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => PaystackCheckoutPage(
            authorizationUrl: init.authorizationUrl,
            callbackUrl: callbackUrl,
          ),
        ),
      );
      if (paid != true) return const PaystackResult(PaystackStatus.cancelled);

      final verify = await repo.verifyPayment(slug, init.reference);
      return verify.verified
          ? PaystackResult(PaystackStatus.paid, reference: init.reference)
          : PaystackResult(PaystackStatus.pendingWeb, reference: init.reference);
    } on ApiException catch (e) {
      return PaystackResult(PaystackStatus.failed, error: e.message);
    }
  }
}
