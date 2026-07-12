import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
  bool _saving = false;

  PaymentSettings get _s => widget.settings;

  @override
  void dispose() {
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
    setState(() => _saving = true);
    try {
      // The online processing fee is NOT sent: it is platform revenue (a surcharge on
      // the customer's bill) and moved to the System Console. The server rejects it
      // from a non-admin rather than silently dropping it, so sending it here would
      // make the owner's save fail outright.
      await ref.read(paymentConfigRepositoryProvider).update(
            onlinePayEnabled: _enabled,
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

            const SizedBox(height: 24),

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
