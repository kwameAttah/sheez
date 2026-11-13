import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../pre_orders/data/pre_orders_models.dart';
import '../../pre_orders/data/pre_orders_repository.dart';
import '../data/payment_config_repository.dart';
import 'settings_shell.dart';

/// The single home for HOW customers pay this store:
///   - the storefront, per fulfilment type (delivery / pickup / dine-in),
///   - link-only pre-orders, when that module is on.
///
/// Deliberately NOT here: the collecting account (own Paystack keys vs GoFoodBase's
/// central gateway) and the online processing fee. Both decide whose bank account the
/// money lands in, and both are SYSTEM_ADMIN-only in the System Console.
class PaymentSettingsPage extends ConsumerWidget {
  const PaymentSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(paymentSettingsProvider);
    // Pre-order payment options live in a different doc, behind a different route and a
    // different permission (private_orders.manage). Only load them when the module is
    // actually entitled — otherwise the request 404s and there is nothing to configure.
    final entitled = ref.watch(privateOrderingEntitledProvider);
    final preOrder =
        entitled ? ref.watch(preOrdersConfigProvider) : const AsyncValue<PrivateOrderingConfig?>.data(null);

    return Scaffold(
      appBar: settingsAppBar('Payments'),
      body: AsyncValueView<PaymentSettings>(
        value: status,
        onRetry: () => ref.invalidate(paymentSettingsProvider),
        data: (s) => _Editor(
          settings: s,
          // A pre-order config that is still loading (or failed) simply doesn't render
          // its section — it must never block the storefront settings from being edited.
          preOrder: preOrder.valueOrNull,
        ),
      ),
    );
  }
}

class _Editor extends ConsumerStatefulWidget {
  const _Editor({required this.settings, this.preOrder});
  final PaymentSettings settings;
  final PrivateOrderingConfig? preOrder;

  @override
  ConsumerState<_Editor> createState() => _EditorState();
}

class _EditorState extends ConsumerState<_Editor> {
  /// The per-type matrix, which is now the source of truth. The two master switches
  /// are DERIVED from it by the server, so this page no longer edits them directly.
  late final Map<Fulfillment, PaymentModes> _modes = {
    ...widget.settings.storefrontPayments,
  };

  /// Pre-order payment options. Held separately because they live in a different doc
  /// behind a different route — and only PUT when the admin actually touches them, so
  /// a save that only changed the storefront can't 403 on a permission this admin may
  /// not hold, and can't clobber the config from a stale draft.
  late bool _preOrderPayLater = widget.preOrder?.payLaterEnabled ?? true;
  late bool _preOrderOnline = widget.preOrder?.onlinePayEnabled ?? false;
  bool _preOrderDirty = false;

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

    // Pre-orders carry the same "don't strand the customer" rule, in their own config.
    if (_preOrderDirty && !_preOrderPayLater && !_preOrderOnline) {
      _toast(
        'Keep at least one pre-order payment option on — pay later or online payment.',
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

      // Second doc, second route, second permission — and only touched if the admin
      // actually changed it. Sending only these two keys means an unrelated pre-order
      // setting (refund policy, checkout form) can never be overwritten from here.
      if (_preOrderDirty) {
        await ref.read(preOrdersRepositoryProvider).updateConfig({
          'payLaterEnabled': _preOrderPayLater,
          'onlinePayEnabled': _preOrderOnline,
        });
        ref.invalidate(preOrdersConfigProvider);
      }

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

            // Pre-orders are a separate flow with their own payment options; they used
            // to be configured on a different screen entirely, which meant "how my
            // customers pay" lived in two unrelated places.
            if (widget.preOrder != null) ...[
              const SizedBox(height: 12),
              Text('Pre-orders', style: AppTypography.display(size: 18)),
              const SizedBox(height: 4),
              const Text(
                'How customers pay on your link-only pre-order pages.',
                style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
              ),
              const SizedBox(height: 12),
              _preOrderCard(),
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

  /// Pre-order payment options. Same two questions as the storefront, but they live in
  /// their own config doc (`settings/private_ordering`) behind their own permission, so
  /// they are only PUT when actually changed.
  Widget _preOrderCard() {
    final noneLeft = !_preOrderPayLater && !_preOrderOnline;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Pay online (Paystack)'),
            subtitle: const Text(
              'Also needs online payment on for the storefront above.',
              style: TextStyle(fontSize: 12),
            ),
            value: _preOrderOnline,
            activeThumbColor: AppColors.brand500,
            onChanged: (v) => setState(() {
              _preOrderOnline = v;
              _preOrderDirty = true;
            }),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Pay later'),
            subtitle: const Text(
              'Customers pre-order now and pay on delivery or pickup.',
              style: TextStyle(fontSize: 12),
            ),
            value: _preOrderPayLater,
            activeThumbColor: AppColors.brand500,
            onChanged: (v) => setState(() {
              _preOrderPayLater = v;
              _preOrderDirty = true;
            }),
          ),
          if (noneLeft) ...[
            const SizedBox(height: 8),
            _notice('Pre-order customers would have no way to pay.', error: true),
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
