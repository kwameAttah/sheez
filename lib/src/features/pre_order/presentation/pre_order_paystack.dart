import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';
import '../../sms/presentation/paystack_checkout_page.dart';
import '../../storefront/presentation/paystack_pay.dart';
import '../application/pre_order_providers.dart';
import '../data/pre_order_models.dart';
import '../data/pre_order_repository.dart';

/// Runs the Paystack checkout for an **already-created** pre-order or batch.
///
/// Never throws: any failure (including a failed initialize) comes back as a
/// non-paid [PaystackResult] so the caller keeps the order(s) intact and can
/// tell the customer what happened.
///
/// On mobile this pushes the in-app WebView and verifies the reference; on web —
/// where `webview_flutter` has no implementation — it opens the hosted checkout
/// in a browser tab and returns [PaystackStatus.pendingWeb]. Either way the
/// server reconciles from the Paystack webhook, so a customer who closes the tab
/// still gets their order.
///
/// Shared deliberately by the checkout (pay when you order) and the tracking page
/// (finish a payment you walked away from) — two copies of a payment path is how
/// they drift apart.
class PreOrderPaystack {
  const PreOrderPaystack._();

  static Future<PaystackResult> run(
    BuildContext context,
    PreOrderRepository repo,
    PreOrderCreds creds,
    Future<PaymentInitResult> Function() initFn,
  ) async {
    try {
      final init = await initFn();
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

      if (!context.mounted) {
        return const PaystackResult(PaystackStatus.cancelled);
      }
      final paid = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => PaystackCheckoutPage(
            authorizationUrl: init.authorizationUrl,
            callbackUrl: AppConfig.preOrderUrl(creds.slug, creds.token),
          ),
        ),
      );
      if (paid != true) return const PaystackResult(PaystackStatus.cancelled);

      // Best-effort verify; the server webhook reconciles regardless.
      try {
        final verify = await repo.verifyPayment(init.reference);
        return verify.verified
            ? PaystackResult(PaystackStatus.paid, reference: init.reference)
            : PaystackResult(PaystackStatus.pendingWeb, reference: init.reference);
      } on ApiException {
        return PaystackResult(PaystackStatus.pendingWeb, reference: init.reference);
      }
    } on ApiException catch (e) {
      return PaystackResult(PaystackStatus.failed, error: e.message);
    }
  }
}
