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
  late final _feeCtrl = TextEditingController(
      text: widget.settings.onlineProcessingFeePercent.toString());
  bool _saving = false;

  PaymentSettings get _s => widget.settings;

  @override
  void dispose() {
    _feeCtrl.dispose();
    super.dispose();
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? AppColors.danger : null,
    ));
  }

  /// The owner's save: online-pay / pay-on-delivery / processing fee.
  ///
  /// It deliberately does NOT touch the collecting account (own Paystack keys vs
  /// GoFoodBase's central gateway) — that moved to the System Console, because it
  /// decides whose bank account the money lands in and picking it wrong takes
  /// checkout down. The server enforces this too: PUT /api/payment-settings/keys
  /// is SYSTEM_ADMIN-only.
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
    setState(() => _saving = true);
    try {
      await ref.read(paymentConfigRepositoryProvider).update(
            onlinePayEnabled: _enabled,
            onlineProcessingFeePercent: fee,
            payOnDeliveryEnabled: _payOnDelivery,
          );
      ref.invalidate(paymentSettingsProvider);
      _toast('Payment settings saved');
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

            // The collecting account (this store's own Paystack keys vs GoFoodBase's
            // central gateway) is NOT a shop-owner decision and is no longer shown
            // here — it decides whose bank account the takings land in, and picking
            // it wrong takes checkout down. It moved to the System Console
            // (platform staff only); PUT /api/payment-settings/keys is role-gated to
            // match, so this isn't just a hidden button.
            //
            // Automatic payouts stay self-service: when the platform has this store
            // collecting centrally, the owner still enters their own momo number.
            if (_s.paystackMode == 'CENTRAL') ...[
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
}
