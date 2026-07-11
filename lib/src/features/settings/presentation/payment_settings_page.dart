import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../data/payment_config_repository.dart';

/// Admin config for accepting online payments (Paystack):
///   - the online-pay enable switch,
///   - the collecting account: the tenant's OWN Paystack keys, or GoFoodBase's
///     CENTRAL gateway (which enables the automatic-payout sweep),
///   - the online processing fee (%) added to the customer's charge.
class PaymentSettingsPage extends ConsumerWidget {
  const PaymentSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(paymentSettingsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Payments')),
      body: AsyncValueView<PaymentSettings>(
        value: status,
        onRetry: () => ref.invalidate(paymentSettingsProvider),
        data: (s) => _Editor(settings: s),
      ),
    );
  }
}

class _Editor extends ConsumerStatefulWidget {
  const _Editor({required this.settings});
  final PaymentSettings settings;

  @override
  ConsumerState<_Editor> createState() => _EditorState();
}

class _EditorState extends ConsumerState<_Editor> {
  late bool _enabled = widget.settings.onlinePayEnabled;
  late bool _payOnDelivery = widget.settings.payOnDeliveryEnabled;
  late String _mode = widget.settings.paystackMode; // 'OWN' | 'CENTRAL'
  late final _feeCtrl = TextEditingController(
      text: widget.settings.onlineProcessingFeePercent.toString());
  final _publicKeyCtrl = TextEditingController();
  final _secretKeyCtrl = TextEditingController();
  bool _saving = false;

  PaymentSettings get _s => widget.settings;

  @override
  void dispose() {
    _feeCtrl.dispose();
    _publicKeyCtrl.dispose();
    _secretKeyCtrl.dispose();
    super.dispose();
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? AppColors.danger : null,
    ));
  }

  /// ONE save for the whole page.
  ///
  /// This used to be two buttons: a prominent bottom "Save changes" that sent only
  /// the online-pay/fee/pay-on-delivery settings, and a smaller "Save payment
  /// account" that was the ONLY thing that persisted the collecting mode. Picking
  /// "Use GoFoodBase's account" and then hitting the obvious bottom button showed a
  /// "saved" toast, silently discarded the mode, refetched, and snapped the radio
  /// back — which read as "it keeps reverting to my own Paystack". Saving everything
  /// from one button makes that impossible.
  Future<void> _save() async {
    // Keep at least one payment method on — mirrors the server invariant so the
    // admin gets an instant, clear message instead of a 400.
    if (!_enabled && !_payOnDelivery) {
      _toast(
        'Keep at least one payment method on — enable online payments or pay on delivery.',
        error: true,
      );
      return;
    }
    final fee = double.tryParse(_feeCtrl.text.trim()) ?? 0;
    final modeChanged = _mode != _s.paystackMode;
    final keysEntered =
        _publicKeyCtrl.text.trim().isNotEmpty || _secretKeyCtrl.text.trim().isNotEmpty;

    setState(() => _saving = true);
    try {
      // The account (mode + own keys) first: switching to OWN without keys is
      // rejected server-side, and we'd rather fail before touching anything else.
      if (modeChanged || keysEntered) {
        await ref.read(paymentConfigRepositoryProvider).setMode(
              mode: _mode,
              paystackPublicKey: _publicKeyCtrl.text.trim(),
              paystackSecretKey: _secretKeyCtrl.text.trim(),
            );
        _publicKeyCtrl.clear();
        _secretKeyCtrl.clear();
      }

      await ref.read(paymentConfigRepositoryProvider).update(
            onlinePayEnabled: _enabled,
            onlineProcessingFeePercent: fee,
            payOnDeliveryEnabled: _payOnDelivery,
          );

      ref.invalidate(paymentSettingsProvider);
      _toast(modeChanged
          ? (_mode == 'OWN'
              ? 'Saved — now collecting into your own Paystack account'
              : 'Saved — now collecting through the GoFoodBase account')
          : 'Payment settings saved');
    } on ApiException catch (e) {
      _toast(e.message, error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
          children: [
            Text('Payment methods', style: AppTypography.display(size: 18)),
            const SizedBox(height: 4),
            const Text(
              'Choose how customers pay on your storefront. Keep at least one '
              'method on so customers can always check out.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            AppCard(
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Enable online payments (Paystack)'),
                subtitle: Text(
                  _s.onlinePaymentsReady
                      ? 'Card / mobile money. Payment keys are configured below.'
                      : 'Card / mobile money. Set up a payment account below first.',
                  style: const TextStyle(fontSize: 12),
                ),
                value: _enabled,
                activeThumbColor: AppColors.brand500,
                onChanged: (v) => setState(() => _enabled = v),
              ),
            ),
            const SizedBox(height: 12),
            AppCard(
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Accept pay on delivery / collection'),
                subtitle: const Text(
                  'Customers pay with cash or mobile money when they collect '
                  '(delivery, pickup, or at the counter). Turn off to require '
                  'online payment.',
                  style: TextStyle(fontSize: 12),
                ),
                value: _payOnDelivery,
                activeThumbColor: AppColors.brand500,
                onChanged: (v) => setState(() => _payOnDelivery = v),
              ),
            ),
            const SizedBox(height: 24),

            // ---- Collecting account (own vs central) ----
            Text('Payment account', style: AppTypography.display(size: 18)),
            const SizedBox(height: 4),
            const Text(
              'Where your online payments are collected.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            _modeCard(
              value: 'CENTRAL',
              title: "Use GoFoodBase's account",
              subtitle:
                  'We collect the payment and automatically transfer it to your mobile-money '
                  'account on your schedule (see Automatic payouts).',
            ),
            const SizedBox(height: 10),
            _modeCard(
              value: 'OWN',
              title: 'Use my own Paystack account',
              subtitle:
                  'Money lands directly in your Paystack account. No automatic payout is needed.',
            ),
            if (_mode == 'OWN') ...[
              const SizedBox(height: 12),
              AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_s.hasOwnPaystackKeys)
                      const Text(
                        'Your keys are on file. Leave the fields blank to keep them, or paste new '
                        'keys to replace.',
                        style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
                      )
                    else
                      const Text(
                        'Paste your Paystack public and secret keys (from your Paystack dashboard).',
                        style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
                      ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _publicKeyCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Public key (pk_...)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _secretKeyCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'Secret key (sk_...)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            // Choosing the central account is what makes Automatic payouts possible,
            // so give people a way to actually get there — this used to name the
            // screen in plain text with no way to reach it.
            if (_mode == 'CENTRAL') ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => context.go('/settings/payouts'),
                  icon: const Icon(Icons.account_balance_wallet_rounded, size: 18),
                  label: const Text('Set up automatic payouts'),
                ),
              ),
            ],
            const SizedBox(height: 24),

            // ---- Online processing fee ----
            Text('Online processing fee', style: AppTypography.display(size: 18)),
            const SizedBox(height: 4),
            const Text(
              'A percentage added on top of the cart total when the customer pays online. '
              'The customer sees a notice and the fee at checkout.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            AppCard(
              child: TextField(
                controller: _feeCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Processing fee (%)',
                  helperText: 'e.g. 1 for 1%. Use 0 for no fee.',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
          ],
        ),

        Positioned(
          left: 16,
          right: 16,
          bottom: 16,
          child: SizedBox(
            height: 50,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Text('Save changes'),
            ),
          ),
        ),
      ],
    );
  }

  Widget _modeCard({
    required String value,
    required String title,
    required String subtitle,
  }) {
    final selected = _mode == value;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => setState(() => _mode = value),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: selected ? AppColors.brand500.withValues(alpha: 0.06) : null,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? AppColors.brand500 : AppColors.charcoal200,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
              color: selected ? AppColors.brand500 : AppColors.charcoal400,
              size: 20,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: const TextStyle(fontSize: 12, color: AppColors.charcoal500)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
