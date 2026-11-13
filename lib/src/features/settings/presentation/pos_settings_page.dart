import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/enums.dart';
import '../../../models/pos_design.dart';
import '../../../models/store_settings.dart';
import 'customer_display_preview.dart';
import 'customer_display_setup.dart';
import 'pos_design_section.dart';
import 'settings_fields.dart';
import 'settings_shell.dart';

/// Settings → POS: everything about the till in one place.
class PosSettingsPage extends StatelessWidget {
  const PosSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsAreaPage(
      title: 'POS',
      builder: (s, discard) => _PosForm(settings: s, onDiscard: discard),
    );
  }
}

class _PosForm extends ConsumerStatefulWidget {
  const _PosForm({required this.settings, required this.onDiscard});
  final StoreSettings settings;
  final VoidCallback onDiscard;

  @override
  ConsumerState<_PosForm> createState() => _PosFormState();
}

class _PosFormState extends ConsumerState<_PosForm> with SettingsAreaFormState {
  late OrderType _defaultOrderType = widget.settings.posDefaultOrderType;
  late PaymentMethod _defaultPayment = widget.settings.posDefaultPayment;
  late String _soundName = widget.settings.posOnlineOrderSoundName;

  // POS design keys are written only once the look differs from what is
  // stored: a shop that never touched it keeps no keys, and absent means the
  // original look.
  late PosDesign _savedDesign = widget.settings.posDesign;
  late PosDesign _posDesign = widget.settings.posDesign;

  late final Map<String, bool> _toggles = {
    'posShowOrderType': widget.settings.posShowOrderType,
    'posShowTableSelect': widget.settings.posShowTableSelect,
    'posShowKitchenNotes': widget.settings.posShowKitchenNotes,
    'posShowCustomer': widget.settings.posShowCustomer,
    'posShowPaymentMethod': widget.settings.posShowPaymentMethod,
    'posShowSplitPayment': widget.settings.posShowSplitPayment,
    'posShowCoupon': widget.settings.posShowCoupon,
    'posGroupedMenu': widget.settings.posGroupedMenu,
    'posShowSalesTotal': widget.settings.posShowSalesTotal,
    'posPrintReceipt': widget.settings.posPrintReceipt,
    'posShowSmsReceipt': widget.settings.posShowSmsReceipt,
    'posShowSessionCloseTotal': widget.settings.posShowSessionCloseTotal,
    'offlineModeEnabled': widget.settings.offlineModeEnabled,
    'posOnlineOrderSound': widget.settings.posOnlineOrderSound,
    'customerDisplayEnabled': widget.settings.customerDisplayEnabled,
  };

  @override
  void initState() {
    super.initState();
    captureBaseline();
  }

  @override
  Map<String, Object?> buildPatch() => {
    'posDefaultOrderType': _defaultOrderType.wire,
    'posDefaultPayment': _defaultPayment.wire,
    'posOnlineOrderSoundName': _soundName,
    if (_posDesign != _savedDesign) ..._posDesign.toJson(),
    ..._toggles,
  };

  @override
  void afterSave() => _savedDesign = _posDesign;

  Widget _switch(String key, String title, {String? subtitle}) {
    return SettingsSwitch(
      title: title,
      subtitle: subtitle,
      value: _toggles[key] ?? false,
      onChanged: (v) {
        _toggles[key] = v;
        changed();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    return SettingsAreaBody(
      intro:
          'How the till works and looks. Changes reach every till the next time '
          'it loads the settings.',
      dirty: dirty,
      saving: saving,
      justSaved: justSaved,
      onSave: save,
      onDiscard: widget.onDiscard,
      children: [
        SettingsSection(
          title: 'Defaults',
          description: 'What a new sale starts with. Cashiers can change both.',
          children: [
            const SizedBox(height: 8),
            SettingsDropdown<OrderType>(
              label: 'Default order type',
              value: _defaultOrderType,
              options: OrderType.values,
              labelOf: (t) => t.label,
              onChanged: (t) {
                _defaultOrderType = t;
                changed();
              },
            ),
            const SizedBox(height: 16),
            SettingsDropdown<PaymentMethod>(
              label: 'Default payment',
              value: _defaultPayment,
              options: PaymentMethod.values,
              labelOf: (t) => t.label,
              onChanged: (t) {
                _defaultPayment = t;
                changed();
              },
            ),
            const SizedBox(height: 4),
          ],
        ),
        SettingsSection(
          title: 'POS design',
          children: [
            PosDesignSection(
              value: _posDesign,
              onChanged: (d) {
                _posDesign = d;
                changed();
              },
            ),
          ],
        ),
        SettingsSection(
          title: 'On the selling screen',
          description: 'What the cashier sees while ringing up a sale.',
          children: [
            _switch('posShowOrderType', 'Show order type on POS'),
            _switch('posShowTableSelect', 'Show table selector'),
            _switch('posShowKitchenNotes', 'Show kitchen notes'),
            _switch('posShowCustomer', 'Show customer field'),
            _switch('posShowPaymentMethod', 'Show payment method'),
            _switch('posShowSplitPayment', 'Allow split payments'),
            _switch('posShowCoupon', 'Enable coupons in POS'),
            _switch(
              'posGroupedMenu',
              'Grouped menu',
              subtitle:
                  'Show main categories first, then the categories inside them.',
            ),
            _switch(
              'posShowSalesTotal',
              'Show running sales total on POS header',
            ),
          ],
        ),
        SettingsSection(
          title: 'Receipts at checkout',
          children: [
            _switch('posPrintReceipt', 'Show print receipt button'),
            _switch('posShowSmsReceipt', 'Offer SMS receipts'),
            const SizedBox(height: 4),
            const SettingsLinkTile(
              icon: Icons.receipt_long_rounded,
              title: 'Receipts & printing',
              subtitle: 'Printer type, paper size and what each receipt shows',
              path: '/settings/receipt',
            ),
          ],
        ),
        SettingsSection(
          title: 'Register',
          children: [
            _switch(
              'posShowSessionCloseTotal',
              'Show money totals when opening/closing register',
            ),
            _switch(
              'offlineModeEnabled',
              'Offline mode',
              subtitle: 'Keep the POS and Sales working without internet.',
            ),
          ],
        ),
        SettingsSection(
          title: 'New-order alerts',
          children: [
            _switch(
              'posOnlineOrderSound',
              'Play sound for new orders',
              subtitle: 'On the POS and the kitchen display.',
            ),
            if (_toggles['posOnlineOrderSound'] == true)
              AlertSoundPicker(
                value: _soundName,
                onChanged: (k) {
                  _soundName = k;
                  changed();
                },
              ),
          ],
        ),
        SettingsSection(
          title: 'Customer display',
          description:
              'Show a customer-facing screen on a dual-screen POS terminal: the '
              'order and total mirror live on the second display as you ring '
              'up items. Available on the Android terminal build.',
          children: [
            _switch('customerDisplayEnabled', 'Enable customer display screen'),
            if (_toggles['customerDisplayEnabled'] == true) ...[
              const SizedBox(height: 8),
              CustomerDisplayPreview(
                storeName: s.name,
                logo: s.logo,
                currencySymbol: s.currencySymbol,
              ),
              const SizedBox(height: 14),
              const CustomerDisplaySetup(),
            ],
          ],
        ),
      ],
    );
  }
}
