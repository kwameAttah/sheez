import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../models/sms.dart';
import '../../../models/store_settings.dart';
import '../../sms/data/sms_repository.dart';
import '../../sms/presentation/whatsapp_connection_card.dart';
import '../data/settings_repository.dart';
import 'tag_message_field.dart';
import 'settings_shell.dart';

// Merge-tag sets per feature — mirror the server's resolveOrderVariables.
const List<(String, String)> _orderTags = [
  ('{{first_name}}', 'First name'),
  ('{{customer_name}}', 'Full name'),
  ('{{order_number}}', 'Order #'),
  ('{{item_count}}', 'Items'),
  ('{{currency}}', 'Currency'),
  ('{{total}}', 'Total'),
  ('{{store_name}}', 'Store'),
  ('{{track_url}}', 'Track link'),
];
const List<(String, String)> _giftTags = [
  ('{{first_name}}', 'First name'),
  ('{{recipient_name}}', 'Recipient'),
  ('{{order_number}}', 'Order #'),
  ('{{item_count}}', 'Items'),
  ('{{currency}}', 'Currency'),
  ('{{total}}', 'Total'),
  ('{{store_name}}', 'Store'),
  ('{{track_url}}', 'Track link'),
];
const List<(String, String)> _preOrderTags = [
  ('{{first_name}}', 'First name'),
  ('{{order_number}}', 'Order #'),
  ('{{delivery_date}}', 'Delivery date'),
  ('{{item_count}}', 'Items'),
  ('{{currency}}', 'Currency'),
  ('{{total}}', 'Total'),
  ('{{track_url}}', 'Track link'),
  ('{{store_name}}', 'Store'),
];
const List<(String, String)> _preOrderCancelTags = [
  ('{{first_name}}', 'First name'),
  ('{{order_number}}', 'Order #'),
  ('{{delivery_date}}', 'Delivery date'),
  ('{{refund_amount}}', 'Refund'),
  ('{{currency}}', 'Currency'),
  ('{{store_name}}', 'Store'),
];
const List<(String, String)> _deliveryTags = [
  ('{{first_name}}', 'First name'),
  ('{{order_number}}', 'Order #'),
  ('{{track_url}}', 'Track link'),
  ('{{store_name}}', 'Store'),
];
const List<(String, String)> _receiptTags = [
  ('{{store_name}}', 'Store'),
  ('{{receipt_number}}', 'Receipt #'),
  ('{{date}}', 'Date'),
  ('{{items}}', 'Items block'),
  ('{{totals}}', 'Totals block'),
  ('{{currency}}', 'Currency'),
  ('{{total}}', 'Total'),
];

/// Owner-facing editor for every customer-notification SMS, grouped by feature.
/// Each message has a tap-to-insert tag helper, a default preview, and a reset.
class CustomerNotificationsPage extends ConsumerWidget {
  const CustomerNotificationsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final templates = ref.watch(orderTemplatesProvider);
    return Scaffold(
      appBar: settingsAppBar('Customer notifications'),
      body: templates.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Could not load messages.\n$e', textAlign: TextAlign.center),
          ),
        ),
        data: (map) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
          children: [
            const Text(
              'Customize the SMS your customers get for each event. Leave a message '
              'blank to use the built-in default; tap a tag to insert it.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 20),
            // WhatsApp pairing sits beside the messages it sends: connect the
            // shop's number by QR and choose to send order messages over
            // WhatsApp. Only once the platform gateway is enabled.
            if (ref.watch(smsConfigProvider).valueOrNull?.whatsappPlatformEnabled ??
                false) ...[
              const WhatsappConnectionCard(),
              const SizedBox(height: 20),
            ],

            _group('Storefront orders'),
            const _SettingsToggle(
              settingKey: 'orderSmsEnabled',
              title: 'Send order-confirmation SMS',
              subtitle: 'Texts the customer when a storefront order is placed.',
            ),
            const SizedBox(height: 12),
            _card(map, 'ORDER_CASH', 'Order — pay on delivery',
                'When the customer chooses to pay on delivery/pickup.', _orderTags),
            _card(map, 'ORDER_PAID', 'Order — paid online',
                'When the customer pays online at checkout.', _orderTags),
            _card(map, 'GIFT', 'Gift order',
                'Sent to the buyer for a gift order.', _giftTags),

            _group('Pre-orders'),
            _card(map, 'PRIVATE_ORDER_PAY_LATER', 'Pre-order — pay later',
                'Pre-order confirmed, payment on the day.', _preOrderTags),
            _card(map, 'PRIVATE_ORDER_PAID', 'Pre-order — paid',
                'Pre-order confirmed and paid.', _preOrderTags),
            _card(map, 'PRIVATE_ORDER_CANCELLED', 'Pre-order — cancelled',
                'When a pre-order is cancelled and refunded.', _preOrderCancelTags),
            const Padding(
              padding: EdgeInsets.only(top: 2, bottom: 8),
              child: Text('Turn pre-order SMS on/off on the Pre-Orders settings page.',
                  style: TextStyle(fontSize: 11.5, color: AppColors.charcoal400)),
            ),

            _group('Delivery updates'),
            const _SettingsToggle(
              settingKey: 'deliveryStatusSmsEnabled',
              title: 'Send delivery-status SMS',
              subtitle: 'Texts the customer when an order is dispatched or delivered.',
            ),
            const SizedBox(height: 12),
            _card(map, 'DELIVERY_DISPATCHED', 'On the way',
                'When the order is dispatched.', _deliveryTags),
            _card(map, 'DELIVERY_DELIVERED', 'Delivered',
                'When the order is delivered.', _deliveryTags),

            _group('POS SMS receipt'),
            const _SettingsToggle(
              settingKey: 'posShowSmsReceipt',
              title: 'Offer SMS receipt at checkout',
              subtitle: 'Lets the cashier text the receipt to the customer.',
            ),
            const SizedBox(height: 12),
            _card(map, 'POS_RECEIPT', 'POS receipt',
                '{{items}} and {{totals}} are built for you — customize the rest.',
                _receiptTags),
          ],
        ),
      ),
    );
  }

  Widget _group(String label) => Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 10),
        child: Text(label.toUpperCase(),
            style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.1,
                color: AppColors.charcoal400)),
      );

  Widget _card(Map<String, OrderTemplate> map, String type, String title,
          String desc, List<(String, String)> tags) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: _MessageCard(
          template: map[type] ??
              OrderTemplate(
                  type: type, content: '', defaultContent: '', isCustomized: false),
          title: title,
          description: desc,
          tags: tags,
        ),
      );
}

class _SettingsToggle extends ConsumerStatefulWidget {
  const _SettingsToggle({
    required this.settingKey,
    required this.title,
    required this.subtitle,
  });

  final String settingKey;
  final String title;
  final String subtitle;

  @override
  ConsumerState<_SettingsToggle> createState() => _SettingsToggleState();
}

class _SettingsToggleState extends ConsumerState<_SettingsToggle> {
  bool _saving = false;

  bool _read(StoreSettings s) {
    switch (widget.settingKey) {
      case 'orderSmsEnabled':
        return s.orderSmsEnabled;
      case 'deliveryStatusSmsEnabled':
        return s.deliveryStatusSmsEnabled;
      case 'posShowSmsReceipt':
        // This switch saves store-wide, so show the store's value, not a
        // branch's own (Settings → POS, "this branch only").
        return s.storeWide.posShowSmsReceipt;
      default:
        return false;
    }
  }

  Future<void> _set(bool v) async {
    setState(() => _saving = true);
    try {
      await ref.read(settingsRepositoryProvider).update({widget.settingKey: v});
      ref.invalidate(storeSettingsProvider);
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.detailedMessage)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(storeSettingsProvider);
    final value = settings.valueOrNull;
    return AppCard(
      child: SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: value != null && _read(value),
        activeThumbColor: AppColors.brand500,
        title: Text(widget.title,
            style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(widget.subtitle,
            style: const TextStyle(fontSize: 12, color: AppColors.charcoal500)),
        onChanged: (value == null || _saving) ? null : _set,
      ),
    );
  }
}

class _MessageCard extends ConsumerStatefulWidget {
  const _MessageCard({
    required this.template,
    required this.title,
    required this.description,
    required this.tags,
  });

  final OrderTemplate template;
  final String title;
  final String description;
  final List<(String, String)> tags;

  @override
  ConsumerState<_MessageCard> createState() => _MessageCardState();
}

class _MessageCardState extends ConsumerState<_MessageCard> {
  late final TextEditingController _ctrl;
  bool _saving = false;
  bool _showDefault = false;

  @override
  void initState() {
    super.initState();
    // Seed with the custom text when overridden; blank = "use the default".
    _ctrl = TextEditingController(
        text: widget.template.isCustomized ? widget.template.content : '');
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _snack(String m, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(m), backgroundColor: danger ? AppColors.danger : null),
    );
  }

  Future<void> _save() async {
    final content = _ctrl.text.trim();
    setState(() => _saving = true);
    try {
      final repo = ref.read(smsRepositoryProvider);
      if (content.isEmpty) {
        await repo.resetOrderTemplate(widget.template.type);
      } else {
        await repo.updateOrderTemplate(widget.template.type, content);
      }
      ref.invalidate(orderTemplatesProvider);
      _snack(content.isEmpty ? 'Reset to default' : 'Message saved');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _reset() async {
    _ctrl.clear();
    await _save();
  }

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(
                child:
                    Text(widget.title, style: AppTypography.display(size: 16))),
            if (widget.template.isCustomized)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.brand500.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Text('Customized',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.brand700)),
              ),
          ]),
          const SizedBox(height: 2),
          Text(widget.description,
              style: const TextStyle(fontSize: 12, color: AppColors.charcoal500)),
          const SizedBox(height: 12),
          TagMessageField(
            controller: _ctrl,
            tags: widget.tags,
            hint: 'Leave blank to use the default message',
          ),
          Row(children: [
            TextButton(
              onPressed: () => setState(() => _showDefault = !_showDefault),
              child: Text(_showDefault ? 'Hide default' : 'Show default'),
            ),
            const Spacer(),
            TextButton(
              onPressed: _saving ? null : _reset,
              child: const Text('Reset'),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Text('Save'),
            ),
          ]),
          if (_showDefault) ...[
            const SizedBox(height: 4),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.charcoal500.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(widget.template.defaultContent,
                  style:
                      const TextStyle(fontSize: 12, color: AppColors.charcoal600)),
            ),
          ],
        ],
      ),
    );
  }
}
