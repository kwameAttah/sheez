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
  /// The per-type matrix, which is now the source of truth. The two master switches
  /// are DERIVED from it by the server, so this page no longer edits them directly.
  late final Map<Fulfillment, PaymentModes> _modes = {
    ...widget.settings.storefrontPayments,
  };
  bool _saving = false;

  PaymentSettings get _s => widget.settings;

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? AppColors.danger : null,
    ));
  }

  PaymentModes _for(Fulfillment f) =>
      _modes[f] ?? const PaymentModes(online: true, payLater: true);

  void _set(Fulfillment f, {bool? online, bool? payLater}) => setState(() {
        _modes[f] = _for(f).copyWith(online: online, payLater: payLater);
      });

  /// Every order type that would be left with no way to pay.
  List<Fulfillment> get _dead => Fulfillment.values
      .where((f) => !_for(f).online && !_for(f).payLater)
      .toList();

  /// Every order type left on online-only. Those are the ones that break outright if
  /// the payment account can't actually take money — the 2026-07-11 outage.
  List<Fulfillment> get _onlineOnly => Fulfillment.values
      .where((f) => _for(f).online && !_for(f).payLater)
      .toList();

  /// The owner's save: the payment-mode matrix.
  ///
  /// It deliberately does NOT touch the collecting account (own Paystack keys vs
  /// GoFoodBase's central gateway) — that moved to the System Console, because it
  /// decides whose bank account the money lands in and picking it wrong takes
  /// checkout down. The server enforces this too: PUT /api/payment-settings/keys
  /// is SYSTEM_ADMIN-only.
  Future<void> _save() async {
    // Mirror the server's invariants so the admin gets an instant, specific message
    // instead of a 400. The server is still the authority — these are courtesies.
    final dead = _dead;
    if (dead.isNotEmpty) {
      _toast(
        '${dead.map((f) => f.label).join(', ')} would have no way to pay. '
        'Keep at least one method on for every order type.',
        error: true,
      );
      return;
    }
    final onlineOnly = _onlineOnly;
    if (onlineOnly.isNotEmpty && !_s.onlinePaymentsReady) {
      _toast(
        'Online payment is the only method left for '
        '${onlineOnly.map((f) => f.label).join(', ')}, but your payment account '
        'cannot take payments yet.',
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
      await ref
          .read(paymentConfigRepositoryProvider)
          .update(storefrontPayments: _modes);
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
              'Choose how customers pay, for each kind of order. You can require '
              'prepayment for delivery and still take cash at the counter. Keep at '
              'least one method on for every order type.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            if (!_s.onlinePaymentsReady) ...[
              const SizedBox(height: 12),
              _notice(
                'Your payment account cannot take online payments yet, so online '
                'payment is unavailable. Set it up in the System Console.',
              ),
            ],
            const SizedBox(height: 12),
            for (final f in Fulfillment.values) ...[
              _fulfillmentCard(f),
              const SizedBox(height: 12),
            ],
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

  /// One order type, and the two ways it can be paid for. The pay-later switch is
  /// named the way the customer sees it ("Pay on delivery" / "Pay at the counter"),
  /// because that is what the admin is actually turning off.
  Widget _fulfillmentCard(Fulfillment f) {
    final m = _for(f);
    final noneLeft = !m.online && !m.payLater;
    // Online-only, with an account that can't take money, is the exact shape of the
    // 2026-07-11 outage: the toggles look fine and the checkout takes nothing.
    final brokenOnlineOnly = m.online && !m.payLater && !_s.onlinePaymentsReady;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, top: 4),
            child: Text(f.label, style: AppTypography.display(size: 15)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Pay online (Paystack)'),
            subtitle: const Text(
              'Card / mobile money, paid before the order is placed.',
              style: TextStyle(fontSize: 12),
            ),
            value: m.online,
            activeThumbColor: AppColors.brand500,
            onChanged: (v) => _set(f, online: v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(f.payLaterLabel),
            subtitle: const Text(
              'Cash or mobile money, paid when the customer gets the food.',
              style: TextStyle(fontSize: 12),
            ),
            value: m.payLater,
            activeThumbColor: AppColors.brand500,
            onChanged: (v) => _set(f, payLater: v),
          ),
          if (noneLeft) ...[
            const SizedBox(height: 8),
            _notice('${f.label} customers would have no way to pay.', error: true),
          ] else if (brokenOnlineOnly) ...[
            const SizedBox(height: 8),
            _notice(
              'Online is the only method left for ${f.label.toLowerCase()}, but your '
              'payment account cannot take payments yet.',
              error: true,
            ),
          ],
        ],
      ),
    );
  }

  Widget _notice(String text, {bool error = false}) {
    final color = error ? AppColors.danger : AppColors.charcoal500;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            error ? Icons.error_outline_rounded : Icons.info_outline_rounded,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: TextStyle(fontSize: 12, color: color)),
          ),
        ],
      ),
    );
  }
}
