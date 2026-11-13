import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/config/app_config.dart';
import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/enums.dart';
import '../../../models/pos_design.dart';
import '../../../models/store_settings.dart';
import '../../../core/audio/sound_player.dart';
import '../../auth/application/auth_controller.dart';
import '../../custom_domain/presentation/custom_domain_card.dart';
import '../../media/presentation/media_picker.dart';
import '../../pos/application/online_order_sounds.dart';
import '../../sms/data/sms_repository.dart';
import '../../sms/presentation/whatsapp_connection_card.dart';
import '../../system_update/application/app_update_provider.dart';
import '../../system_update/presentation/update_flow.dart';
import '../data/settings_repository.dart';
import 'customer_display_preview.dart';
import 'customer_display_setup.dart';
import 'pos_design_section.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(storeSettingsProvider);
    return Scaffold(
      body: AsyncValueView<StoreSettings>(
        value: settings,
        onRetry: () => ref.invalidate(storeSettingsProvider),
        data: (s) => _SettingsForm(settings: s),
      ),
    );
  }
}

class _SettingsForm extends ConsumerStatefulWidget {
  const _SettingsForm({required this.settings});
  final StoreSettings settings;

  @override
  ConsumerState<_SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends ConsumerState<_SettingsForm> {
  late final _name = TextEditingController(text: widget.settings.name);
  late final _address = TextEditingController(
    text: widget.settings.address ?? '',
  );
  late final _phone = TextEditingController(text: widget.settings.phone ?? '');
  late final _email = TextEditingController(text: widget.settings.email ?? '');
  late final _wifiName = TextEditingController(
    text: widget.settings.wifiName ?? '',
  );
  late final _wifiPassword = TextEditingController(
    text: widget.settings.wifiPassword ?? '',
  );
  late final _symbol = TextEditingController(
    text: widget.settings.currencySymbol,
  );
  late final _taxRate = TextEditingController(
    text: widget.settings.taxRate.toString(),
  );
  // Password-expiry policy (days; 0 = never). Admin-only.
  late final _passwordExpiryDays = TextEditingController(
    text: widget.settings.passwordExpiryDays.toString(),
  );

  late bool _taxEnabled = widget.settings.taxEnabled;
  // Brand colour for the public storefront ('#RRGGBB', or null = default look).
  late String? _primaryColor = widget.settings.primaryColor;
  // Landing-page background image URL (or null = flat default background).
  late String? _bgUrl = widget.settings.storefrontBackgroundUrl;
  // Store logo URL (receipts, customer display, storefront). Null = none.
  late String? _logoUrl = widget.settings.logo;
  // How sales consume kitchen ingredient stock. Wire enum
  // 'OFF' | 'PREPARATION' | 'FRACTIONAL'; a legacy/unknown value reads as OFF.
  late String _deductionMode =
      (widget.settings.ingredientDeductionMode == 'PREPARATION' ||
          widget.settings.ingredientDeductionMode == 'FRACTIONAL')
      ? widget.settings.ingredientDeductionMode
      : 'OFF';
  late OrderType _defaultOrderType = widget.settings.posDefaultOrderType;
  late PaymentMethod _defaultPayment = widget.settings.posDefaultPayment;
  late String _soundName = widget.settings.posOnlineOrderSoundName;
  // How the till's selling screen looks (the "POS design" section).
  late PosDesign _posDesign = widget.settings.posDesign;

  /// Short-lived player for the "Test" button — plays the chosen tone once.
  /// Separate from the POS alarm player so previewing never touches alarm state.
  final SoundPlayer _preview = createSoundPlayer('online-order-sound-preview');
  late final Map<String, bool> _toggles = {
    'posShowOrderType': widget.settings.posShowOrderType,
    'posShowTableSelect': widget.settings.posShowTableSelect,
    'posShowKitchenNotes': widget.settings.posShowKitchenNotes,
    'posShowCustomer': widget.settings.posShowCustomer,
    'posShowPaymentMethod': widget.settings.posShowPaymentMethod,
    'posShowSplitPayment': widget.settings.posShowSplitPayment,
    'posShowSmsReceipt': widget.settings.posShowSmsReceipt,
    'posPrintReceipt': widget.settings.posPrintReceipt,
    'posShowSalesTotal': widget.settings.posShowSalesTotal,
    'posShowSessionCloseTotal': widget.settings.posShowSessionCloseTotal,
    'posShowCoupon': widget.settings.posShowCoupon,
    'offlineModeEnabled': widget.settings.offlineModeEnabled,
    'posOnlineOrderSound': widget.settings.posOnlineOrderSound,
    'posGroupedMenu': widget.settings.posGroupedMenu,
    'modifiersEnabled': widget.settings.modifiersEnabled,
    'kitchenRecipesEnabled': widget.settings.kitchenRecipesEnabled,
    'financeModuleEnabled': widget.settings.financeModuleEnabled,
    // Persisted with the rest, but rendered in their own dedicated sections
    // (with subtitles / preview) rather than the generic toggle list.
    'customerDisplayEnabled': widget.settings.customerDisplayEnabled,
    'stockTrackingEnabled': widget.settings.stockTrackingEnabled,
  };

  static const _toggleLabels = {
    'posShowOrderType': 'Show order type on POS',
    'posShowTableSelect': 'Show table selector',
    'posShowKitchenNotes': 'Show kitchen notes',
    'posShowCustomer': 'Show customer field',
    'posShowPaymentMethod': 'Show payment method',
    'posShowSplitPayment': 'Allow split payments',
    'posShowSmsReceipt': 'Offer SMS receipts',
    'posPrintReceipt': 'Show print receipt button',
    'posShowSalesTotal': 'Show running sales total on POS header',
    'posShowSessionCloseTotal': 'Show money totals when opening/closing register',
    'posShowCoupon': 'Enable coupons in POS',
    'offlineModeEnabled':
        'Offline mode — keep POS & Sales working without internet',
    'posOnlineOrderSound': 'Play sound for new orders (POS & kitchen display)',
    'posGroupedMenu': 'Grouped menu (main-category drill-down)',
    'modifiersEnabled': 'Enable product modifiers',
    'kitchenRecipesEnabled': 'Enable kitchen recipes',
    'financeModuleEnabled':
        'Expenses module — track expenses, daily cash, budgets & vendors',
  };

  bool _saving = false;

  @override
  void dispose() {
    for (final c in [
      _name,
      _address,
      _phone,
      _email,
      _wifiName,
      _wifiPassword,
      _symbol,
      _taxRate,
      _passwordExpiryDays,
    ]) {
      c.dispose();
    }
    _preview.dispose();
    super.dispose();
  }

  /// Play the currently-selected tone once so the admin can hear their choice.
  Future<void> _testSound() async {
    try {
      await _preview.play(soundForKey(_soundName).asset);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't play the sound.")),
        );
      }
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final patch = {
      'name': _name.text.trim(),
      'address': _address.text.trim(),
      'phone': _phone.text.trim(),
      'email': _email.text.trim(),
      'wifiName': _wifiName.text.trim(),
      'wifiPassword': _wifiPassword.text.trim(),
      'currencySymbol': _symbol.text.trim(),
      'primaryColor': _primaryColor,
      'storefrontBackgroundUrl': _bgUrl,
      'logo': _logoUrl,
      'taxRate': double.tryParse(_taxRate.text.trim()) ?? 0,
      'taxEnabled': _taxEnabled,
      'passwordExpiryDays': int.tryParse(_passwordExpiryDays.text.trim()) ?? 0,
      'posDefaultOrderType': _defaultOrderType.wire,
      'posDefaultPayment': _defaultPayment.wire,
      'posOnlineOrderSoundName': _soundName,
      'ingredientDeductionMode': _deductionMode,
      // Only written once the shop actually chose a look: a store that never
      // touched POS design keeps no keys for it, and absent means the original.
      if (_posDesign != widget.settings.posDesign) ..._posDesign.toJson(),
      ..._toggles,
    };
    try {
      await ref.read(settingsRepositoryProvider).update(patch);
      ref.invalidate(storeSettingsProvider);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Settings saved.')));
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final role = ref.watch(authControllerProvider).valueOrNull?.user?.role;
    final isAdmin =
        ref.watch(authControllerProvider).valueOrNull?.user?.isAdmin ?? false;
    // Platform staff run the shop-facing tiles from the System console instead, so
    // the ones that would be the same page twice are dropped for them.
    final isPlatformStaff = role == UserRole.systemAdmin;
    return Stack(
      children: [
        ListView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
          children: [
            Text('Settings', style: AppTypography.display(size: 26)),
            const SizedBox(height: 20),
            _section('Store details', [
              _field('Store name', _name),
              _field('Address', _address),
              _field('Phone', _phone, keyboard: TextInputType.phone),
              _field('Email', _email, keyboard: TextInputType.emailAddress),
              const SizedBox(height: 18),
              _StoreLogoField(
                initial: _logoUrl,
                onChanged: (v) => setState(() => _logoUrl = v),
              ),
            ]),
            const SizedBox(height: 16),
            _section('Storefront branding', [
              _BrandColorField(
                initial: _primaryColor,
                onChanged: (v) => _primaryColor = v,
              ),
              const SizedBox(height: 20),
              _StorefrontBackgroundField(
                initial: _bgUrl,
                onChanged: (v) => _bgUrl = v,
              ),
            ]),
            const SizedBox(height: 16),
            _section('Customer Wi-Fi', [
              const Padding(
                padding: EdgeInsets.only(bottom: 4),
                child: Text(
                  'Printed on receipts once you enable the “Wi-Fi password” block '
                  'in Receipt layout. Leave blank to hide.',
                  style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
                ),
              ),
              _field('Network name (optional)', _wifiName),
              _field('Wi-Fi password', _wifiPassword),
            ]),
            const SizedBox(height: 16),
            _section('Tax & currency', [
              Row(
                children: [
                  Expanded(child: _field('Currency symbol', _symbol)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _field(
                      'Tax rate (%)',
                      _taxRate,
                      keyboard: TextInputType.number,
                    ),
                  ),
                ],
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Charge tax on sales'),
                value: _taxEnabled,
                activeThumbColor: AppColors.brand500,
                onChanged: (v) => setState(() => _taxEnabled = v),
              ),
            ]),
            const SizedBox(height: 16),
            _section('POS defaults', [
              _dropdown<OrderType>(
                'Default order type',
                _defaultOrderType,
                OrderType.values,
                (t) => t.label,
                (t) => setState(() => _defaultOrderType = t),
              ),
              const SizedBox(height: 8),
              _dropdown<PaymentMethod>(
                'Default payment',
                _defaultPayment,
                PaymentMethod.values,
                (t) => t.label,
                (t) => setState(() => _defaultPayment = t),
              ),
            ]),
            const SizedBox(height: 16),
            _section('POS design', [
              PosDesignSection(
                value: _posDesign,
                onChanged: (d) => setState(() => _posDesign = d),
              ),
            ]),
            const SizedBox(height: 16),
            InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => context.go('/settings/receipt'),
              child: AppCard(
                child: Row(
                  children: [
                    const Icon(
                      Icons.receipt_long_rounded,
                      color: AppColors.brand600,
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Receipt layout & printing',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Printer type, content, order & live preview',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppColors.charcoal500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      color: AppColors.charcoal400,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => context.go('/settings/customer-notifications'),
              child: AppCard(
                child: Row(
                  children: [
                    const Icon(Icons.sms_outlined, color: AppColors.brand600),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Customer notifications',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Customize the SMS for orders, pre-orders, receipts & delivery',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppColors.charcoal500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      color: AppColors.charcoal400,
                    ),
                  ],
                ),
              ),
            ),
            // WhatsApp pairing lives here (not on the SMS page): connect the
            // shop's number by QR and choose to send order messages over WhatsApp.
            // Only shown once the platform gateway is enabled.
            if (ref.watch(smsConfigProvider).valueOrNull?.whatsappPlatformEnabled ??
                false) ...[
              const SizedBox(height: 16),
              const WhatsappConnectionCard(),
            ],
            const SizedBox(height: 16),
            InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => context.go('/settings/subscription'),
              child: AppCard(
                child: Row(
                  children: [
                    const Icon(
                      Icons.workspace_premium_rounded,
                      color: AppColors.brand600,
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Subscription & billing',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Plan, renewal status & payments',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppColors.charcoal500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      color: AppColors.charcoal400,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => context.go('/settings/wallet'),
              child: AppCard(
                child: Row(
                  children: [
                    const Icon(
                      Icons.account_balance_wallet_outlined,
                      color: AppColors.brand600,
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Wallet',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Balance, service prices & top-up',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppColors.charcoal500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      color: AppColors.charcoal400,
                    ),
                  ],
                ),
              ),
            ),
            if (isAdmin) ...[
              // No "Branches & locations" tile here on purpose. Branch setup is
              // provisioning, not a shop setting — it lives in the System console
              // (platform staff only). See branches_settings_page.dart.
              const SizedBox(height: 16),
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => context.go('/settings/online-ordering'),
                child: AppCard(
                  child: Row(
                    children: [
                      const Icon(
                        Icons.shopping_bag_rounded,
                        color: AppColors.brand600,
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Online ordering',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Order form fields & branch routing for the public page',
                              style: TextStyle(
                                fontSize: 12,
                                color: AppColors.charcoal500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(
                        Icons.chevron_right_rounded,
                        color: AppColors.charcoal400,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => context.go('/settings/terms'),
                child: AppCard(
                  child: Row(
                    children: [
                      const Icon(
                        Icons.policy_rounded,
                        color: AppColors.brand600,
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Terms & refund policy',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Shown at storefront checkout; customers accept before paying',
                              style: TextStyle(
                                fontSize: 12,
                                color: AppColors.charcoal500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(
                        Icons.chevron_right_rounded,
                        color: AppColors.charcoal400,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => context.go('/settings/payments'),
                child: AppCard(
                  child: Row(
                    children: [
                      const Icon(
                        Icons.credit_card_rounded,
                        color: AppColors.brand600,
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Payments',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'How customers pay, for each kind of order',
                              style: TextStyle(
                                fontSize: 12,
                                color: AppColors.charcoal500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(
                        Icons.chevron_right_rounded,
                        color: AppColors.charcoal400,
                      ),
                    ],
                  ),
                ),
              ),

              // The shop's own money: what is coming, what has been paid, when the
              // next one lands, and the momo account it all goes to.
              //
              // Shown to platform staff as well as owners. It used to be
              // owner-only, on the reasoning that staff have the System console's
              // Payouts tab and this would be the same page twice — but a tile that
              // silently vanishes for the person configuring the feature just reads
              // as "the payouts page is missing". Staff land on the staff version of
              // the page (the same widget, switching on role), so nothing is
              // duplicated and nothing is leaked; it is a shortcut, not a second UI.
              const SizedBox(height: 16),
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => context.go('/settings/payouts'),
                child: AppCard(
                  child: Row(
                    children: [
                      const Icon(
                        Icons.account_balance_wallet_rounded,
                        color: AppColors.brand600,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Payouts',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              isPlatformStaff
                                  ? 'Balance, payout history and the momo account money is sent to'
                                  : 'What you have been paid, what is still coming, and the momo account it goes to',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.charcoal500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(
                        Icons.chevron_right_rounded,
                        color: AppColors.charcoal400,
                      ),
                    ],
                  ),
                ),
              ),
              // Custom domain (white-label) — read-only status for the owner;
              // provisioning lives in the System console. Self-hides unless the
              // tenant is entitled or already has a domain on file.
              const CustomDomainCard(),
              const SizedBox(height: 16),
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => context.go('/settings/data-management'),
                child: AppCard(
                  child: Row(
                    children: [
                      const Icon(
                        Icons.cleaning_services_rounded,
                        color: AppColors.danger,
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Data management',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Archive / restore test data (admin only)',
                              style: TextStyle(
                                fontSize: 12,
                                color: AppColors.charcoal500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(
                        Icons.chevron_right_rounded,
                        color: AppColors.charcoal400,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => context.go('/settings/audit'),
                child: AppCard(
                  child: Row(
                    children: [
                      const Icon(
                        Icons.history_rounded,
                        color: AppColors.brand600,
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Audit log',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Monitor logins, page views & all actions',
                              style: TextStyle(
                                fontSize: 12,
                                color: AppColors.charcoal500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(
                        Icons.chevron_right_rounded,
                        color: AppColors.charcoal400,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _section('Security', [
                _field(
                  'Force password reset every N days (0 = never)',
                  _passwordExpiryDays,
                  keyboard: TextInputType.number,
                ),
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text(
                    'When set, every user must set a new password once theirs is '
                    'older than this many days — validated with their current '
                    'password. Applies to all users, including admins.',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.charcoal500,
                    ),
                  ),
                ),
              ]),
            ],
            const SizedBox(height: 16),
            _section('POS & feature toggles', [
              for (final entry in _toggles.entries)
                if (entry.key != 'customerDisplayEnabled' &&
                    entry.key != 'stockTrackingEnabled' &&
                    // No dead switch: when platform staff turned the Finance
                    // module off for this tenant, hide its enable toggle too.
                    (entry.key != 'financeModuleEnabled' ||
                        ref.watch(defaultOnFlagProvider('finance_module'))))
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(_toggleLabels[entry.key] ?? entry.key),
                    value: entry.value,
                    activeThumbColor: AppColors.brand500,
                    onChanged: (v) => setState(() => _toggles[entry.key] = v),
                  ),
              if (_toggles['posOnlineOrderSound'] == true) _soundPicker(),
            ]),
            const SizedBox(height: 16),
            _section('Inventory', [
              const Padding(
                padding: EdgeInsets.only(bottom: 4),
                child: Text(
                  'Track stock levels: reduce stock automatically on sales and '
                  'show low-stock alerts. Turn this off if you don\'t monitor '
                  'inventory — the POS will never block a sale for being out of '
                  'stock. You can also turn tracking off for individual products '
                  'on the product form.',
                  style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Track stock'),
                value: _toggles['stockTrackingEnabled'] ?? true,
                activeThumbColor: AppColors.brand500,
                onChanged: (v) =>
                    setState(() => _toggles['stockTrackingEnabled'] = v),
              ),
              const Padding(
                padding: EdgeInsets.only(top: 8, bottom: 8),
                child: Text(
                  'How selling a plate affects kitchen ingredient stock.',
                  style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
                ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final m in const [
                    ('OFF', 'Off'),
                    ('FRACTIONAL', 'Deduct on sale'),
                    ('PREPARATION', 'Cooked batches'),
                  ])
                    ChoiceChip(
                      label: Text(m.$2),
                      selected: _deductionMode == m.$1,
                      selectedColor: AppColors.brand500.withValues(alpha: .15),
                      onSelected: (_) => setState(() => _deductionMode = m.$1),
                    ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 4),
                child: Text(
                  _deductionMode == 'FRACTIONAL'
                      ? 'Selling a meal subtracts its recipe ingredients straight '
                            'from stock — no cook-a-batch step. Best for made-to-order.'
                      : _deductionMode == 'PREPARATION'
                      ? 'Sales draw from batches you cook in Kitchen → '
                            'Preparations. The batch deducted its raw ingredients '
                            '(e.g. a bag of rice) when it was cooked.'
                      : "Sales don't change kitchen ingredient stock — "
                            'inventory stays a manual tool.',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.charcoal500,
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 16),
            _section('Customer display', [
              const Padding(
                padding: EdgeInsets.only(bottom: 4),
                child: Text(
                  'Show a customer-facing screen on a dual-screen POS terminal — '
                  'the order and total mirror live on the second display as you '
                  'ring up items. Available on the Android terminal build.',
                  style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Enable customer display screen'),
                value: _toggles['customerDisplayEnabled'] ?? false,
                activeThumbColor: AppColors.brand500,
                onChanged: (v) =>
                    setState(() => _toggles['customerDisplayEnabled'] = v),
              ),
              if (_toggles['customerDisplayEnabled'] == true) ...[
                const SizedBox(height: 8),
                CustomerDisplayPreview(
                  storeName: widget.settings.name,
                  logo: widget.settings.logo,
                  currencySymbol: _symbol.text.trim().isEmpty
                      ? widget.settings.currencySymbol
                      : _symbol.text.trim(),
                ),
                const SizedBox(height: 14),
                const CustomerDisplaySetup(),
              ],
            ]),
            const SizedBox(height: 16),
            _section('App updates', const [_AppUpdatesTile()]),
          ],
        ),
        Positioned(
          left: 20,
          right: 20,
          bottom: 16,
          child: SizedBox(
            height: 52,
            child: FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.save_rounded),
              label: const Text('Save changes'),
            ),
          ),
        ),
      ],
    );
  }

  Widget _section(String title, List<Widget> children) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: AppTypography.display(size: 18)),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }

  Widget _field(
    String label,
    TextEditingController controller, {
    TextInputType? keyboard,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: TextField(
        controller: controller,
        keyboardType: keyboard,
        decoration: InputDecoration(labelText: label),
      ),
    );
  }

  Widget _dropdown<T>(
    String label,
    T value,
    List<T> options,
    String Function(T) labelOf,
    ValueChanged<T> onChanged,
  ) {
    return InputDecorator(
      decoration: InputDecoration(labelText: label),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          isExpanded: true,
          value: value,
          items: [
            for (final o in options)
              DropdownMenuItem(value: o, child: Text(labelOf(o))),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }

  /// Alert-tone selector + a "Test" button to preview it. Shown only when the
  /// "Play sound for new online orders" toggle is on.
  Widget _soundPicker() {
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 4),
      child: Row(
        children: [
          Expanded(
            child: _dropdown<String>(
              'Alert sound',
              soundForKey(_soundName).key,
              [for (final s in kOnlineOrderSounds) s.key],
              (k) => soundForKey(k).label,
              (k) {
                setState(() => _soundName = k);
                _testSound(); // hear the new choice immediately
              },
            ),
          ),
          const SizedBox(width: 12),
          OutlinedButton.icon(
            onPressed: _testSound,
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: const Text('Test'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.brand700,
              side: const BorderSide(color: AppColors.brand400),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            ),
          ),
        ],
      ),
    );
  }
}

/// Curated storefront-friendly brand colours; the first is the storefront
/// default (terracotta). Shared with the Storefront design card so both
/// offer the same palette.
const kStorefrontColorPresets = <String>[
  '#EE8420', // terracotta (default)
  '#E4572E',
  '#C0492F',
  '#D81E5B',
  '#7A4FB5',
  '#3E7CB1',
  '#2A9D8F',
  '#43936C',
  '#6E9A77',
  '#D68910',
  '#1F2933',
];

/// Brand-colour picker for the public storefront. A row of preset swatches plus
/// a "Default" chip (clears back to the standard terracotta) and an optional
/// hex field for a custom colour. Reports the chosen `#RRGGBB` (or null) via
/// [onChanged]; the parent form persists it as `primaryColor`. Self-contained
/// so it holds its own selection state without rebuilding the whole form.
class _BrandColorField extends StatefulWidget {
  const _BrandColorField({required this.initial, required this.onChanged});

  final String? initial;
  final ValueChanged<String?> onChanged;

  @override
  State<_BrandColorField> createState() => _BrandColorFieldState();
}

class _BrandColorFieldState extends State<_BrandColorField> {
  static const _presets = kStorefrontColorPresets;

  late String? _value = _normalize(widget.initial);
  late final _hex = TextEditingController(text: _value ?? '');

  static String? _normalize(String? hex) {
    if (hex == null) return null;
    var h = hex.trim().toUpperCase();
    if (!h.startsWith('#')) h = '#$h';
    return RegExp(r'^#[0-9A-F]{6}$').hasMatch(h) ? h : null;
  }

  static Color _colorOf(String hex) =>
      Color(int.parse('FF${hex.substring(1)}', radix: 16));

  void _select(String? hex) {
    setState(() {
      _value = hex;
      _hex.text = hex ?? '';
    });
    widget.onChanged(hex);
  }

  void _onHexChanged(String raw) {
    final normalized = _normalize(raw);
    if (normalized != null && normalized != _value) {
      setState(() => _value = normalized);
      widget.onChanged(normalized);
    }
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Sets the accent colour of your public storefront — the splash, '
          'buttons and menu. Leave on Default to use the standard look.',
          style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [_defaultChip(), for (final hex in _presets) _swatch(hex)],
        ),
        const SizedBox(height: 14),
        SizedBox(
          width: 180,
          child: TextField(
            controller: _hex,
            onChanged: _onHexChanged,
            maxLength: 7,
            decoration: const InputDecoration(
              labelText: 'Custom hex',
              hintText: '#EE8420',
              counterText: '',
              isDense: true,
            ),
          ),
        ),
      ],
    );
  }

  Widget _defaultChip() {
    final selected = _value == null;
    return GestureDetector(
      onTap: () => _select(null),
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? AppColors.brand500 : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? AppColors.brand500 : Colors.black26,
          ),
        ),
        child: Text(
          'Default',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: selected ? Colors.white : AppColors.charcoal700,
          ),
        ),
      ),
    );
  }

  Widget _swatch(String hex) {
    final selected = _value == hex;
    return GestureDetector(
      onTap: () => _select(hex),
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: _colorOf(hex),
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? AppColors.charcoal900 : Colors.black12,
            width: selected ? 3 : 1,
          ),
        ),
        child: selected
            ? const Icon(Icons.check, color: Colors.white, size: 20)
            : null,
      ),
    );
  }
}

/// The store logo — shown on receipts, the customer display and the public
/// storefront. Upload a file straight from this page, or reuse an image
/// already in the media library. The value is the image URL; null = none.
///
/// Uploading saves immediately (the server stores the file and returns the
/// URL); "Save settings" persists the choice like every other field, so a
/// removal still needs the save button.
class _StoreLogoField extends ConsumerStatefulWidget {
  const _StoreLogoField({required this.initial, required this.onChanged});

  final String? initial;
  final ValueChanged<String?> onChanged;

  @override
  ConsumerState<_StoreLogoField> createState() => _StoreLogoFieldState();
}

class _StoreLogoFieldState extends ConsumerState<_StoreLogoField> {
  late String? _url = widget.initial;
  bool _busy = false;

  Future<void> _upload() async {
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 90,
      maxWidth: 1024,
    );
    if (picked == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final bytes = await picked.readAsBytes();
      final mime = picked.mimeType ??
          (picked.name.toLowerCase().endsWith('.png')
              ? 'image/png'
              : picked.name.toLowerCase().endsWith('.webp')
                  ? 'image/webp'
                  : 'image/jpeg');
      final saved = await ref
          .read(settingsRepositoryProvider)
          .uploadLogo('data:$mime;base64,${base64Encode(bytes)}');
      if (!mounted) return;
      setState(() => _url = saved.logo);
      widget.onChanged(saved.logo);
      ref.invalidate(storeSettingsProvider);
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(const SnackBar(content: Text('Logo updated')));
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e.message), backgroundColor: AppColors.danger));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not upload that logo. Try another image.'),
            backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choose() async {
    final url = await pickMediaUrl(context);
    if (url == null || !mounted) return;
    setState(() => _url = url);
    widget.onChanged(url);
  }

  void _remove() {
    setState(() => _url = null);
    widget.onChanged(null);
  }

  @override
  Widget build(BuildContext context) {
    final url = _url;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('STORE LOGO',
            style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.4,
                color: AppColors.charcoal400)),
        const SizedBox(height: 6),
        const Text(
          'Shown on receipts, the customer display and your public order page. '
          'A square image around 512×512 works best.',
          style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: AppColors.cream100,
                borderRadius: BorderRadius.circular(12),
              ),
              clipBehavior: Clip.antiAlias,
              child: _busy
                  ? const Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : (url != null && url.isNotEmpty)
                      ? Image.network(
                          url,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const Icon(
                            Icons.broken_image_outlined,
                            color: AppColors.charcoal400,
                          ),
                        )
                      : const Icon(Icons.storefront_outlined,
                          color: AppColors.charcoal400),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : _upload,
                    icon: const Icon(Icons.upload_rounded, size: 17),
                    label: Text(url == null ? 'Upload logo' : 'Upload new'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _choose,
                    icon: const Icon(Icons.photo_library_outlined, size: 17),
                    label: const Text('From media'),
                  ),
                  if (url != null && url.isNotEmpty)
                    TextButton.icon(
                      onPressed: _busy ? null : _remove,
                      icon: const Icon(Icons.delete_outline, size: 17),
                      label: const Text('Remove'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Picker for the storefront landing background image. Selects from the media
/// library (like product images); the value is the image URL, null = none.
class _StorefrontBackgroundField extends StatefulWidget {
  const _StorefrontBackgroundField({
    required this.initial,
    required this.onChanged,
  });

  final String? initial;
  final ValueChanged<String?> onChanged;

  @override
  State<_StorefrontBackgroundField> createState() =>
      _StorefrontBackgroundFieldState();
}

class _StorefrontBackgroundFieldState
    extends State<_StorefrontBackgroundField> {
  late String? _url = widget.initial;

  Future<void> _choose() async {
    final url = await pickMediaUrl(context);
    if (url == null || !mounted) return;
    setState(() => _url = url);
    widget.onChanged(url);
  }

  void _remove() {
    setState(() => _url = null);
    widget.onChanged(null);
  }

  @override
  Widget build(BuildContext context) {
    final url = _url;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Background image shown behind the welcome screen of your public '
          'order page and pre-order links. It is dimmed automatically so the '
          'menu stays easy to read. Leave empty for the standard look.',
          style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 14),
        if (url != null && url.isNotEmpty) ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.network(
              url,
              height: 120,
              width: double.infinity,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Container(
                height: 120,
                width: double.infinity,
                color: AppColors.charcoal100,
                alignment: Alignment.center,
                child: const Icon(
                  Icons.broken_image_outlined,
                  color: AppColors.charcoal500,
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _choose,
                icon: const Icon(Icons.photo_library_outlined, size: 18),
                label: const Text('Change image'),
              ),
              const SizedBox(width: 12),
              TextButton.icon(
                onPressed: _remove,
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('Remove'),
                style: TextButton.styleFrom(foregroundColor: AppColors.danger),
              ),
            ],
          ),
        ] else
          OutlinedButton.icon(
            onPressed: _choose,
            icon: const Icon(Icons.photo_library_outlined, size: 18),
            label: const Text('Choose from media library'),
          ),
      ],
    );
  }
}

/// "App updates" section content (lives inside a `_section` card). Shows the
/// running version, an always-available "Check for updates" button (web), and —
/// when a release is offered for this tenant — the "What's new" notes. The
/// button uses the same SW handoff as the banner, so it works even when no
/// release has been published yet (it just reports "you're on the latest").
class _AppUpdatesTile extends ConsumerStatefulWidget {
  const _AppUpdatesTile();

  @override
  ConsumerState<_AppUpdatesTile> createState() => _AppUpdatesTileState();
}

class _AppUpdatesTileState extends ConsumerState<_AppUpdatesTile> {
  bool _busy = false;

  Future<void> _check() async {
    setState(() => _busy = true);
    await showUpdateFlow(context);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final available = kIsWeb && ref.watch(updateAvailableProvider);
    final status = ref.watch(appUpdateStatusProvider).valueOrNull;
    final latest = status?.latestVersion ?? '';
    final notes = (status?.releaseNotes ?? '').trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    available && latest.isNotEmpty
                        ? 'Update available — v$latest'
                        : "You're using v${AppConfig.appVersion}",
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    kIsWeb
                        ? (available
                              ? 'Tap Update now to install it.'
                              : 'Check for the latest version anytime.')
                        : 'Updates install from the app store.',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.charcoal500,
                    ),
                  ),
                ],
              ),
            ),
            if (kIsWeb) ...[
              const SizedBox(width: 12),
              FilledButton(
                onPressed: _busy ? null : _check,
                child: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Text(available ? 'Update now' : 'Check for updates'),
              ),
            ],
          ],
        ),
        if (available && notes.isNotEmpty) ...[
          const SizedBox(height: 12),
          const Text(
            "What's new",
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
          ),
          const SizedBox(height: 4),
          Text(
            notes,
            style: const TextStyle(
              fontSize: 12.5,
              color: AppColors.charcoal600,
              height: 1.4,
            ),
          ),
        ],
      ],
    );
  }
}
