import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../data/pre_orders_models.dart';
import '../data/pre_orders_repository.dart';
import 'checkout_form_editor.dart';

/// When pre-orders auto-join the LIVE kitchen board, as (leadHours, label).
/// Day-granular — measured from the start of the delivery day.
const _leadPresets = <(int, String)>[
  (0, 'At the start of the delivery day'),
  (6, '6 hours before the day'),
  (12, '12 hours before the day'),
  (24, 'A day ahead (24h)'),
  (48, 'Two days ahead (48h)'),
  (72, 'Three days ahead (72h)'),
];

/// Pre-Orders → Settings: the module master switch, payment options, refund
/// policy and the default checkout form. Port of
/// `client/src/features/private-orders/PrivateOrderingSettingsPage.tsx`.
class PreOrdersSettingsPage extends ConsumerWidget {
  const PreOrdersSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final config = ref.watch(preOrdersConfigProvider);
    return Scaffold(
      body: AsyncValueView<PrivateOrderingConfig>(
        value: config,
        onRetry: () => ref.invalidate(preOrdersConfigProvider),
        data: (c) => _SettingsForm(config: c),
      ),
    );
  }
}

class _SettingsForm extends ConsumerStatefulWidget {
  const _SettingsForm({required this.config});
  final PrivateOrderingConfig config;

  @override
  ConsumerState<_SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends ConsumerState<_SettingsForm> {
  late PrivateOrderingConfig _draft = widget.config;
  bool _saving = false;
  late final TextEditingController _smsMsg =
      TextEditingController(text: widget.config.notifications.sms.template ?? '');
  late final TextEditingController _emailMsg =
      TextEditingController(text: widget.config.notifications.email.template ?? '');

  @override
  void dispose() {
    _smsMsg.dispose();
    _emailMsg.dispose();
    super.dispose();
  }

  void _update(PrivateOrderingConfig next) => setState(() => _draft = next);

  Future<void> _save() async {
    // Gate on the form builder's own validator so a broken custom field can't be
    // saved (empty label / dropdown with no options).
    final problem = checkoutFormProblem(_draft.checkoutForm);
    if (problem != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(problem), backgroundColor: AppColors.danger),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      // payLaterEnabled / onlinePayEnabled are DELIBERATELY not sent. They are owned by
      // Settings → Payments now, and the server patches only the keys it receives — so
      // omitting them means saving a refund policy here can never silently rewrite the
      // payment options from a draft that was loaded before someone changed them.
      await ref.read(preOrdersRepositoryProvider).updateConfig({
        'enabled': _draft.enabled,
        'preorderKitchenLeadHours': _draft.preorderKitchenLeadHours,
        'refundPolicy': _draft.refundPolicy.toJson(),
        'checkoutForm': _draft.checkoutForm.toJson(),
        'notifications': _draft.notifications
            .copyWith(
              sms: _draft.notifications.sms.copyWith(template: _smsMsg.text),
              email: _draft.notifications.email.copyWith(template: _emailMsg.text),
            )
            .toJson(),
      });
      ref.invalidate(preOrdersConfigProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Pre-order settings saved')),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message), backgroundColor: AppColors.danger),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rp = _draft.refundPolicy;
    return Stack(
      children: [
        ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
          children: [
            Text('Pre-order settings', style: AppTypography.display(size: 26)),
            const SizedBox(height: 4),
            const Text(
              'Link-only pre-orders: the module switch, payment options, refund '
              'policy and the default checkout form.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 16),

            // ── Master switch (prominent) ──────────────────────────────────
            _masterToggleCard(),
            const SizedBox(height: 16),

            // Payment options moved to Settings → Payments, so that "how my customers
            // pay" is answered in ONE place instead of two unrelated screens. This page
            // no longer sends those fields either (see _save), so editing anything here
            // can never overwrite them from a stale draft.
            _section('Payment options', null, [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.account_balance_wallet_outlined),
                title: const Text('Moved to Settings → Payments'),
                subtitle: Text(
                  'Pay later: ${_draft.payLaterEnabled ? 'on' : 'off'}   ·   '
                  'Online payment: ${_draft.onlinePayEnabled ? 'on' : 'off'}',
                  style: const TextStyle(fontSize: 12),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => context.go('/settings/payments'),
              ),
            ]),
            const SizedBox(height: 16),

            // ── Refund policy ──────────────────────────────────────────────
            _section(
              'Refund policy',
              'Applies when a customer cancels a PAID pre-order from their '
                  'tracking page. Refunds are sent back automatically through '
                  'Paystack.',
              [
                _percentField(
                  label: "Refund when cancelling BEFORE the day's cancel cutoff",
                  value: rp.beforeCutoffPct,
                  onChanged: (v) => _update(
                    _draft.copyWith(
                      refundPolicy: rp.copyWith(beforeCutoffPct: v),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                _percentField(
                  label: 'Refund when cancelling AFTER the cutoff',
                  value: rp.afterCutoffPct,
                  onChanged: (v) => _update(
                    _draft.copyWith(
                      refundPolicy: rp.copyWith(afterCutoffPct: v),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  'Customers may self-cancel until',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.charcoal700,
                  ),
                ),
                const SizedBox(height: 8),
                _cutoffField(
                  rp.selfCancelUntil,
                  (v) => _update(
                    _draft.copyWith(refundPolicy: rp.copyWith(selfCancelUntil: v)),
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Relative to the delivery day. E.g. 0 days before at 00:00 = '
                  'until midnight going into the delivery day. After this, only '
                  'staff can cancel.',
                  style: TextStyle(fontSize: 11.5, color: AppColors.charcoal400),
                ),
                const Divider(height: 24),
                _switchTile(
                  title: 'Offer store credit instead of a refund',
                  subtitle:
                      'Lets a cancelling customer keep their money as credit for a '
                      'later order — no cash refund, no penalty. You manage the '
                      'credit under "Store credit".',
                  value: rp.storeCreditEnabled,
                  onChanged: (v) => _update(
                    _draft.copyWith(
                      refundPolicy: rp.copyWith(storeCreditEnabled: v),
                    ),
                  ),
                ),
                if (rp.storeCreditEnabled) ...[
                  const SizedBox(height: 8),
                  _percentField(
                    label: 'Store credit granted (% of the amount paid)',
                    value: rp.storeCreditPct,
                    onChanged: (v) => _update(
                      _draft.copyWith(
                        refundPolicy: rp.copyWith(storeCreditPct: v),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () => context.go('/store-credit'),
                    icon: const Icon(Icons.card_giftcard_rounded, size: 18),
                    label: const Text('View store credit'),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 16),

            // ── Kitchen ────────────────────────────────────────────────────
            _section(
              'Kitchen',
              'When pre-orders appear on the live Kitchen Display board. They are '
                  'always visible in the Kitchen Display → Scheduled view by day; '
                  'this only controls when they also join the live board (with the '
                  'new-order sound).',
              [
                DropdownButtonFormField<int>(
                  initialValue: _leadPresets
                          .map((p) => p.$1)
                          .contains(_draft.preorderKitchenLeadHours)
                      ? _draft.preorderKitchenLeadHours
                      : 0,
                  decoration: const InputDecoration(
                    labelText: 'Send to the live board',
                    isDense: true,
                  ),
                  items: [
                    for (final p in _leadPresets)
                      DropdownMenuItem(value: p.$1, child: Text(p.$2)),
                  ],
                  onChanged: (v) => _update(
                      _draft.copyWith(preorderKitchenLeadHours: v ?? 0)),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // ── Kitchen ────────────────────────────────────────────────────
            _section(
              'Kitchen',
              'When pre-orders appear on the live Kitchen Display board. They are '
                  'always visible in the Kitchen Display → Scheduled view by day; '
                  'this only controls when they also join the live board (with the '
                  'new-order sound).',
              [
                DropdownButtonFormField<int>(
                  initialValue: _leadPresets
                          .map((p) => p.$1)
                          .contains(_draft.preorderKitchenLeadHours)
                      ? _draft.preorderKitchenLeadHours
                      : 0,
                  decoration: const InputDecoration(
                    labelText: 'Send to the live board',
                    isDense: true,
                  ),
                  items: [
                    for (final p in _leadPresets)
                      DropdownMenuItem(value: p.$1, child: Text(p.$2)),
                  ],
                  onChanged: (v) => _update(
                      _draft.copyWith(preorderKitchenLeadHours: v ?? 0)),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // ── Default checkout form ──────────────────────────────────────
            _section(
              'Default checkout form',
              'What customers fill in at checkout. Name and phone are always '
                  'collected (the phone receives the tracking SMS) and the '
                  'address is required for delivery — everything else is up to '
                  'you. Individual links can override this from the Links page.',
              [
                const SizedBox(height: 4),
                CheckoutFormEditor(
                  value: _draft.checkoutForm,
                  onChanged: (f) => _update(_draft.copyWith(checkoutForm: f)),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // ── Customer notifications ─────────────────────────────────────
            _section(
              'Customer notifications',
              'Message the customer after they order, with a link to track it. '
                  'Sends are billed from your messaging wallet and skipped when '
                  'the balance is too low.',
              [
                _switchTile(
                  title: 'Send SMS confirmation',
                  subtitle: 'Texts the customer their order number + tracking link.',
                  value: _draft.notifications.sms.enabled,
                  onChanged: (v) => _update(_draft.copyWith(
                    notifications: _draft.notifications
                        .copyWith(sms: _draft.notifications.sms.copyWith(enabled: v)),
                  )),
                ),
                if (_draft.notifications.sms.enabled) ...[
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: AppColors.charcoal500.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Text(
                      'Customize the pre-order SMS wording in Settings → Customer '
                      'notifications (pay-later, paid & cancelled messages).',
                      style: TextStyle(fontSize: 12, color: AppColors.charcoal700),
                    ),
                  ),
                ],
                const Divider(height: 24),
                _switchTile(
                  title: 'Send email confirmation',
                  subtitle: 'Emails the customer their confirmation + tracking link.',
                  value: _draft.notifications.email.enabled,
                  onChanged: (v) => _update(_draft.copyWith(
                    notifications: _draft.notifications
                        .copyWith(email: _draft.notifications.email.copyWith(enabled: v)),
                  )),
                ),
                if (_draft.notifications.email.enabled) ...[
                  const SizedBox(height: 6),
                  _messageField(_emailMsg),
                  const _VariableHints(),
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: AppColors.warning.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Text(
                      'Email sending needs your Resend email keys configured under '
                      'API settings. Until then, emails are skipped (SMS still works).',
                      style: TextStyle(fontSize: 12, color: AppColors.charcoal700),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),

        // Save bar.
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
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Text('Save changes'),
            ),
          ),
        ),
      ],
    );
  }

  // ── Building blocks ──────────────────────────────────────────────────────

  /// The tenant on/off switch — deliberately its own card, above the rest, so
  /// it reads as the master control. When off, private links are dead.
  Widget _masterToggleCard() {
    final on = _draft.enabled;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: on ? AppColors.sage50 : AppColors.cream100,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  on
                      ? Icons.event_available_rounded
                      : Icons.event_busy_rounded,
                  color: on ? AppColors.sage500 : AppColors.charcoal400,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Enable pre-ordering',
                        style: AppTypography.display(size: 18)),
                    const SizedBox(height: 2),
                    const Text(
                      'The master switch for this store. Private links only '
                      'work while this is on — the public storefront is '
                      'unaffected.',
                      style:
                          TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
                    ),
                  ],
                ),
              ),
              Switch(
                value: on,
                activeThumbColor: AppColors.brand500,
                onChanged: (v) => _update(_draft.copyWith(enabled: v)),
              ),
            ],
          ),
          if (!on) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.warning.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Text(
                'Pre-ordering is off — existing customer links are inactive and '
                'show a “closed” message.',
                style: TextStyle(fontSize: 12, color: AppColors.charcoal700),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _section(String title, String? subtitle, List<Widget> children) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: AppTypography.display(size: 18)),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(subtitle,
                style: const TextStyle(
                    fontSize: 12.5, color: AppColors.charcoal500)),
          ],
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }

  Widget _switchTile({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
      value: value,
      activeThumbColor: AppColors.brand500,
      onChanged: onChanged,
    );
  }

  /// Multiline editor for a custom confirmation message (blank = default).
  Widget _messageField(TextEditingController controller) {
    return TextField(
      controller: controller,
      minLines: 3,
      maxLines: 6,
      maxLength: 640,
      textCapitalization: TextCapitalization.sentences,
      decoration: const InputDecoration(
        hintText: 'Leave blank to use the default message.',
        alignLabelWithHint: true,
        border: OutlineInputBorder(),
      ),
    );
  }

  /// A 0–100 refund percentage as a slider with a live readout pill.
  Widget _percentField({
    required String label,
    required num value,
    required ValueChanged<num> onChanged,
  }) {
    final pct = value.clamp(0, 100).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(label,
                  style: const TextStyle(
                      fontSize: 12.5, color: AppColors.charcoal700)),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.brand50,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text('${pct.round()}%',
                  style: AppTypography.mono(size: 12.5, color: AppColors.brand700)),
            ),
          ],
        ),
        Slider(
          value: pct,
          min: 0,
          max: 100,
          divisions: 100,
          label: '${pct.round()}%',
          activeColor: AppColors.brand500,
          onChanged: (v) => onChanged(v.round()),
        ),
      ],
    );
  }

  /// `daysBefore` stepper + a time button, editing a [CutoffRule]. Wraps so it
  /// never overflows on a narrow phone.
  Widget _cutoffField(CutoffRule value, ValueChanged<CutoffRule> onChanged) {
    return Wrap(
      spacing: 10,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _stepper(
          value: value.daysBefore,
          onChanged: (v) => onChanged(value.copyWith(daysBefore: v)),
        ),
        const Text('day(s) before, at',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal600)),
        OutlinedButton.icon(
          onPressed: () => _pickTime(
            value.time,
            (t) => onChanged(value.copyWith(time: t)),
          ),
          icon: const Icon(Icons.schedule_rounded, size: 16),
          label: Text(value.time),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            foregroundColor: AppColors.charcoal700,
          ),
        ),
      ],
    );
  }

  Widget _stepper({
    required int value,
    required ValueChanged<int> onChanged,
    int min = 0,
    int max = 30,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: AppColors.cream300),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: value > min ? () => onChanged(value - 1) : null,
            icon: const Icon(Icons.remove_rounded, size: 18),
          ),
          SizedBox(
            width: 22,
            child: Text('$value',
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: value < max ? () => onChanged(value + 1) : null,
            icon: const Icon(Icons.add_rounded, size: 18),
          ),
        ],
      ),
    );
  }

  Future<void> _pickTime(String current, ValueChanged<String> onPicked) async {
    final picked =
        await showTimePicker(context: context, initialTime: _parseHm(current));
    if (picked == null || !mounted) return;
    final hh = picked.hour.toString().padLeft(2, '0');
    final mm = picked.minute.toString().padLeft(2, '0');
    onPicked('$hh:$mm');
  }

  /// Parse an `HH:mm` wire string into a [TimeOfDay], clamped to valid ranges.
  static TimeOfDay _parseHm(String hm) {
    int clamp(int v, int max) => v < 0 ? 0 : (v > max ? max : v);
    final parts = hm.split(':');
    final h = clamp(int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? 18, 23);
    final m = clamp(parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0, 59);
    return TimeOfDay(hour: h, minute: m);
  }
}

/// The message variables the tenant can drop into a custom template. These map
/// to the placeholders resolved server-side (sms-template.service.ts).
class _VariableHints extends StatelessWidget {
  const _VariableHints();

  static const _vars = [
    '{{first_name}}',
    '{{order_number}}',
    '{{delivery_date}}',
    '{{currency}}',
    '{{total}}',
    '{{track_url}}',
    '{{store_name}}',
  ];

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        const Text('Variables:',
            style: TextStyle(fontSize: 11.5, color: AppColors.charcoal500)),
        for (final v in _vars)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: AppColors.cream100,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(v, style: AppTypography.mono(size: 11)),
          ),
      ],
    );
  }
}
