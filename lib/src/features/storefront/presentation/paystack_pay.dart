import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/web/hosted_checkout_redirect.dart';
import '../../sms/presentation/paystack_checkout_page.dart';
import '../data/storefront_repository.dart';

enum PaystackStatus {
  /// Verified paid (mobile flow, callback intercepted + verified).
  paid,

  /// Payment initiated but not confirmed yet; the order already exists as
  /// PENDING and the server webhook reconciles. Reached when the mobile
  /// WebView's post-checkout verify is inconclusive — the caller lands on the
  /// confirmation screen in a "payment pending" state, offering a manual verify
  /// against [PaystackResult.reference]. (On web the redirect return is handled
  /// by a fresh boot via `?payref=`, not by this result.)
  pendingWeb,

  /// Customer backed out of the checkout without paying.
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
/// that intercepts the callback redirect) and verifies the reference. On web it
/// navigates THIS tab to the hosted checkout — never `window.open`: after the
/// initialize await we are outside the tap's user gesture, so iOS Safari held
/// the popup behind an "allow pop-ups" prompt (and WhatsApp/Instagram in-app
/// browsers dropped it silently), losing customers at the pay step. Paystack
/// then redirects the tab back to `/order/:slug?payref=REF`, where a fresh
/// boot verifies + confirms (`StorefrontPage._handlePayRef`); the PENDING
/// order reconciles via the server webhook even if the customer never returns.
/// The web call resolves only to [PaystackStatus.cancelled], and only when the
/// customer backs out of the checkout into the browser's revived page.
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
        if (init.authorizationUrl.isEmpty) {
          return const PaystackResult(
            PaystackStatus.failed,
            error: 'Could not open the Paystack checkout.',
          );
        }
        // Same-tab redirect; completes only if the customer backs out of the
        // checkout and the browser revives this page — i.e. cancelled. The
        // caller keeps the created order and offers pay-again.
        await redirectToHostedCheckout(init.authorizationUrl);
        return PaystackResult(PaystackStatus.cancelled, reference: init.reference);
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
