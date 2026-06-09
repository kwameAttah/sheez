import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../core/theme/app_colors.dart';

/// Full-screen in-app Paystack hosted checkout.
///
/// Loads [authorizationUrl] (returned by `POST /sms/wallet/top-up`) and watches
/// for the post-payment redirect back to [callbackUrl]. When that redirect is
/// seen the page pops `true`, signalling the caller to verify the transaction;
/// closing it any other way pops `false`/`null` (treated as cancelled — the
/// server leaves the transaction `PENDING`, which is hidden from history).
///
/// Mobile only: `webview_flutter` has no web implementation, so callers must
/// guard with `kIsWeb` and fall back to a browser tab on Flutter web.
class PaystackCheckoutPage extends StatefulWidget {
  const PaystackCheckoutPage({
    super.key,
    required this.authorizationUrl,
    required this.callbackUrl,
  });

  /// Paystack-hosted checkout URL to display.
  final String authorizationUrl;

  /// The redirect URL Paystack returns to once payment completes; reaching it
  /// (with any query string) closes the WebView successfully.
  final String callbackUrl;

  @override
  State<PaystackCheckoutPage> createState() => _PaystackCheckoutPageState();
}

class _PaystackCheckoutPageState extends State<PaystackCheckoutPage> {
  late final WebViewController _controller;
  bool _loading = true;
  bool _closed = false; // guards against popping more than once

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            if (_isCallback(request.url)) {
              _finish();
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
          onPageStarted: (url) {
            if (_isCallback(url)) {
              _finish();
            } else if (mounted) {
              setState(() => _loading = true);
            }
          },
          onPageFinished: (_) {
            if (mounted) setState(() => _loading = false);
          },
          onWebResourceError: (_) {
            if (mounted) setState(() => _loading = false);
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.authorizationUrl));
  }

  bool _isCallback(String url) => url.startsWith(widget.callbackUrl);

  void _finish() {
    if (_closed || !mounted) return;
    _closed = true;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: const Text('Paystack checkout'),
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          tooltip: 'Cancel',
          onPressed: () => Navigator.of(context).maybePop(false),
        ),
      ),
      body: Stack(
        children: [
          WebViewWidget(controller: _controller),
          if (_loading)
            const Center(
              child: CircularProgressIndicator(color: AppColors.brand500),
            ),
        ],
      ),
    );
  }
}
