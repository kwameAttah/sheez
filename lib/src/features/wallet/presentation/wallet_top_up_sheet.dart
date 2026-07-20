import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../auth/application/auth_controller.dart';
import '../../sms/data/sms_repository.dart';
import '../../sms/presentation/paystack_checkout_page.dart';

/// Wallet top-up bottom sheet, parameterized by [walletKey] so the same flow
/// funds the shared messaging wallet or (in separate walletMode) the email/AI
/// wallets. Same shape as the SMS page's top-up: initialise a Paystack charge,
/// run the hosted checkout (in-app WebView on mobile, browser tab on web with a
/// pending-verify step), then verify and refresh via [onDone]. The server
/// webhook is the backstop, so a missed verify still reconciles later.
class WalletTopUpSheet extends ConsumerStatefulWidget {
  const WalletTopUpSheet({
    super.key,
    required this.walletKey,
    required this.walletLabel,
    required this.minAmount,
    required this.testMode,
    this.onDone,
  });

  final String walletKey; // wallet | email | ai
  final String walletLabel;
  final double minAmount;

  /// The central gateway holds Paystack TEST keys — the credit is spendable
  /// but no real money moves. Surfaced loudly rather than only on Paystack's page.
  final bool testMode;

  final VoidCallback? onDone;

  @override
  ConsumerState<WalletTopUpSheet> createState() => _WalletTopUpSheetState();
}

class _WalletTopUpSheetState extends ConsumerState<WalletTopUpSheet> {
  final _amount = TextEditingController();
  final _email = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _pendingReference; // web: checkout opened in a tab, awaiting verify

  @override
  void initState() {
    super.initState();
    _email.text =
        ref.read(authControllerProvider).valueOrNull?.user?.email ?? '';
  }

  @override
  void dispose() {
    _amount.dispose();
    _email.dispose();
    super.dispose();
  }

  double? get _parsedAmount => double.tryParse(_amount.text.trim());

  Future<void> _pay() async {
    final amount = _parsedAmount;
    final email = _email.text.trim();
    if (amount == null || amount < widget.minAmount) {
      setState(() => _error =
          'Enter an amount of at least ${Formatters.money(widget.minAmount)}.');
      return;
    }
    if (!email.contains('@')) {
      setState(() => _error = 'Enter a valid email for the Paystack receipt.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final callbackUrl = '${AppConfig.publicSiteBaseUrl}/settings/wallet';
    try {
      final init = await ref.read(smsRepositoryProvider).topUp(
            amount: amount,
            email: email,
            callbackUrl: callbackUrl,
            walletKey: widget.walletKey == 'wallet' ? null : widget.walletKey,
          );
      if (!mounted) return;
      if (kIsWeb) {
        final ok = await launchUrl(Uri.parse(init.authorizationUrl),
            webOnlyWindowName: '_blank');
        if (!mounted) return;
        setState(() {
          _busy = false;
          if (ok) {
            _pendingReference = init.reference;
          } else {
            _error = 'Could not open the Paystack checkout.';
          }
        });
      } else {
        final paid = await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => PaystackCheckoutPage(
              authorizationUrl: init.authorizationUrl,
              callbackUrl: callbackUrl,
            ),
          ),
        );
        if (!mounted) return;
        if (paid == true) {
          await _verify(init.reference);
        } else {
          setState(() => _busy = false);
        }
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _busy = false;
        });
      }
    }
  }

  Future<void> _verify(String reference) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final message =
          await ref.read(smsRepositoryProvider).verifyTopUp(reference);
      widget.onDone?.call();
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final awaitingVerify = _pendingReference != null;
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Top up ${widget.walletLabel}',
                style: AppTypography.display(size: 22)),
            const SizedBox(height: 4),
            Text(
              'Pay with Paystack (mobile money or card). '
              'Minimum ${Formatters.money(widget.minAmount)}.',
              style:
                  const TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            if (widget.testMode) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFBF1DD),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: AppColors.warning.withValues(alpha: 0.45)),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.science_outlined,
                        size: 18, color: AppColors.warning),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'TEST MODE — the GoFoodBase gateway is on Paystack test '
                        'keys. No real money is taken, and the credit you get is '
                        'not paid for.',
                        style: TextStyle(
                            fontSize: 12, color: AppColors.charcoal700),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _amount,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              enabled: !_busy && !awaitingVerify,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Amount (GHS)',
                prefixIcon: Icon(Icons.payments_outlined),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              enabled: !_busy && !awaitingVerify,
              decoration: const InputDecoration(
                labelText: 'Email (for Paystack receipt)',
                prefixIcon: Icon(Icons.email_outlined),
              ),
            ),
            const SizedBox(height: 20),
            if (awaitingVerify) ...[
              const Text(
                'Complete the payment in the Paystack tab, then tap Verify.',
                style:
                    TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
              ),
              const SizedBox(height: 10),
              SizedBox(
                height: 50,
                child: FilledButton.icon(
                  onPressed: _busy ? null : () => _verify(_pendingReference!),
                  icon: _busy
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.verified_outlined),
                  label: const Text("I've paid — verify"),
                ),
              ),
            ] else
              SizedBox(
                height: 50,
                child: FilledButton.icon(
                  onPressed: _busy ? null : _pay,
                  icon: _busy
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.lock_outline_rounded),
                  label: Text(_parsedAmount != null && _parsedAmount! > 0
                      ? 'Pay ${Formatters.money(_parsedAmount!)}'
                      : 'Pay with Paystack'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
