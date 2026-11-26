import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../models/enums.dart';
import '../../../models/store_settings.dart';
import 'alert_style_picker.dart';
import 'customer_display_preview.dart';
import 'customer_display_setup.dart';
import 'pos_branch_scope.dart';
import 'pos_design_settings_page.dart';
import 'settings_fields.dart';
import 'settings_shell.dart';

/// Settings → POS: everything about the till in one place.
class PosSettingsPage extends StatelessWidget {
  const PosSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsAreaPage(
      title: 'POS',
      // A store with branches chooses who the change is for; the form then
      // edits the store's own settings or the active branch's.
      builder: (s, discard) => PosScopedSettings(
        settings: s,
        builder: (editing, scope) =>
            _PosForm(settings: editing, scope: scope, onDiscard: discard),
      ),
    );
  }
}

class _PosForm extends ConsumerStatefulWidget {
  const _PosForm({
    required this.settings,
    required this.scope,
    required this.onDiscard,
  });
  final StoreSettings settings;
  final PosSettingsScope? scope;
  final VoidCallback onDiscard;

  @override
  ConsumerState<_PosForm> createState() => _PosFormState();
}

class _PosFormState extends ConsumerState<_PosForm> with SettingsAreaFormState {
  late OrderType _defaultOrderType = widget.settings.posDefaultOrderType;
  late PaymentMethod _defaultPayment = widget.settings.posDefaultPayment;
  late String _soundName = widget.settings.posOnlineOrderSoundName;
  late OnlineOrderAlertStyle _alertStyle =
      widget.settings.posOnlineOrderAlertStyle;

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
    'posOnlineOrderReminders': widget.settings.posOnlineOrderReminders,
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
    'posOnlineOrderAlertStyle': _alertStyle.wire,
    ..._toggles,
  };

  @override
  Future<void> persist(Map<String, Object?> patch) =>
      persistPosSettings(ref, widget.scope, patch);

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
        PosBranchScopeCard(scope: widget.scope),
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
        // The look has its own page, with a live preview beside the choices.
        SettingsSection(
          title: 'POS design',
          children: [
            SettingsLinkTile(
              icon: Icons.palette_outlined,
              title: posDesignSummary(s.posDesign),
              subtitle:
                  'Change how the selling screen looks, with a live '
                  'preview',
              path: '/settings/pos/design',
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
          description:
              'How the till tells you an online order has come in, so none '
              'is missed.',
          children: [
            _switch(
              'posOnlineOrderSound',
              'Alert the till about new online orders',
              subtitle:
                  'A sound on the POS and the kitchen display, plus a banner '
                  'or pop-up on the POS.',
            ),
            if (_toggles['posOnlineOrderSound'] == true) ...[
              const SizedBox(height: 10),
              AlertStylePicker(
                value: _alertStyle,
                currencySymbol: s.currencySymbol,
                onChanged: (v) {
                  _alertStyle = v;
                  changed();
                },
              ),
              const SizedBox(height: 6),
              AlertSoundPicker(
                value: _soundName,
                onChanged: (k) {
                  _soundName = k;
                  changed();
                },
              ),
              const Padding(
                padding: EdgeInsets.only(top: 2, bottom: 4),
                child: Text(
                  'Ding-dong, Bell and Chime are soft. In a busy or noisy shop, '
                  'pick Alarm or Classic, and turn up the media volume on the '
                  'tablet.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
                ),
              ),
              _switch(
                'posOnlineOrderReminders',
                'Keep reminding until someone accepts it',
                subtitle:
                    'Rings again every 2 minutes while an order is waiting. '
                    'Orders more than 12 hours old are left alone.',
              ),
            ],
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
