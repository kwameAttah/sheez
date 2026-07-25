import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../models/provider_test_result.dart';
import '../../branches/presentation/branches_settings_page.dart';
import '../../custom_domain/presentation/custom_domain_settings_view.dart';
import '../../payouts/presentation/payout_settings_page.dart';
import '../../settings/data/payment_config_repository.dart';
import '../../sms/data/sms_repository.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';
import 'platform_audit_tab.dart';
import 'platform_keys_tab.dart';
import 'receipt_template_view.dart';
import 'stores_tab.dart';
import 'subscription_admin_view.dart';
import 'whatsapp_tab.dart';

// ===========================================================================
// System console — one routed page per sidebar section (features/shell/
// nav_destinations.dart → platformOnlyGroups). Each page wraps its section
// widget in [ConsolePage], which supplies the header, the "Internal" marker,
// and — for store-scoped pages — the store-context bar + choose-store gate.
//
// All are SYSTEM_ADMIN-only: the router confines platform staff to /system/*
// and bounces every other role, and the server enforces the role on every
// endpoint these pages call.
// ===========================================================================

// ── Console (cross-store) ──

/// Every store on the platform + its billing state — the console's home. Tap a
/// row = its full record (contact, billing, size, money, our devices);
/// "Manage store" = console pick; "Log in as" = a full support session.
class StoresPage extends StatelessWidget {
  const StoresPage({super.key});
  @override
  Widget build(BuildContext context) => const ConsolePage(
        title: 'Stores',
        subtitle:
            'Every store on the platform. Tap one for its full record.',
        child: StoresTab(),
      );
}

/// Platform audit log (both the retired portal's rows and the in-app
/// console's) — impersonation, config changes, wallet credits, flag flips.
class SystemAuditPage extends StatelessWidget {
  const SystemAuditPage({super.key});
  @override
  Widget build(BuildContext context) => const ConsolePage(
        title: 'Audit log',
        subtitle: 'Everything platform staff do, across every store.',
        child: PlatformAuditTab(),
      );
}

// ── Platform setup (one config for the whole platform) ──

/// The central accounts every store sends and collects through, plus the AI
/// provider, wallet mode, and platform API keys.
class ProvidersPage extends StatelessWidget {
  const ProvidersPage({super.key});
  @override
  Widget build(BuildContext context) => const ConsolePage(
        title: 'Providers',
        subtitle:
            'Central credentials every store sends and collects through.',
        child: _ProvidersTab(),
      );
}

/// WhatsApp (waapi): the platform gateway (works with no store), then the
/// selected store's instance + anti-ban overrides (gated inside the tab).
class SystemWhatsappPage extends StatelessWidget {
  const SystemWhatsappPage({super.key});
  @override
  Widget build(BuildContext context) => const ConsolePage(
        title: 'WhatsApp',
        subtitle:
            'The platform gateway, and the selected store\'s connected number.',
        child: WhatsappTab(),
      );
}

/// Global subscription-receipt template + platform email sender — the PDF
/// emailed to a store after a successful subscription payment.
class SystemReceiptPage extends StatelessWidget {
  const SystemReceiptPage({super.key});
  @override
  Widget build(BuildContext context) => const ConsolePage(
        title: 'Receipt template',
        subtitle: 'The receipt emailed to a store after it pays.',
        child: ReceiptTemplateView(),
      );
}

// ── Store management (needs a picked store — every page here is storeScoped) ──

/// The selected store's own third-party setup: Paystack keys, collection
/// account, sender ID, per-store costs.
class StoreSetupPage extends StatelessWidget {
  const StoreSetupPage({super.key});
  @override
  Widget build(BuildContext context) => const ConsolePage(
        storeScoped: true,
        title: 'Store setup',
        subtitle: 'This store\'s own keys, sender and per-message costs.',
        child: _StoreSetupTab(),
      );
}

/// Turn modules on/off for the selected store.
class SystemFeatureFlagsPage extends StatelessWidget {
  const SystemFeatureFlagsPage({super.key});
  @override
  Widget build(BuildContext context) => const ConsolePage(
        storeScoped: true,
        title: 'Feature flags',
        subtitle: 'Turn modules on or off for this store.',
        child: _FeatureFlagsTab(),
      );
}

/// Set the selected store's trial/subscription line and record payments.
/// (The store's own page is read-and-pay-only.)
class SystemSubscriptionPage extends StatelessWidget {
  const SystemSubscriptionPage({super.key});
  @override
  Widget build(BuildContext context) => const ConsolePage(
        storeScoped: true,
        title: 'Subscription',
        subtitle: 'Set the trial or subscription line, and record payments.',
        child: SubscriptionAdminView(),
      );
}

/// Automatic momo payouts + the platform fee for the selected store. This is
/// the ONLY place `showPlatformControls` is on; the shop's /settings/payouts
/// shows the balance-and-account view.
class SystemPayoutsPage extends StatelessWidget {
  const SystemPayoutsPage({super.key});
  @override
  Widget build(BuildContext context) => const ConsolePage(
        storeScoped: true,
        title: 'Payouts',
        subtitle: 'Automatic momo payouts and the platform fee.',
        child: PayoutSettingsView(showPlatformControls: true),
      );
}

/// Multi-branch setup for the selected store — provisioning that rewires the
/// POS money path, so it is done FOR a shop, not BY one.
class SystemBranchesPage extends StatelessWidget {
  const SystemBranchesPage({super.key});
  @override
  Widget build(BuildContext context) => const ConsolePage(
        storeScoped: true,
        title: 'Branches',
        subtitle: 'Locations and multi-branch setup for this store.',
        child: BranchesSettingsView(),
      );
}

/// White-label custom domain for the selected store.
class SystemDomainPage extends StatelessWidget {
  const SystemDomainPage({super.key});
  @override
  Widget build(BuildContext context) => const ConsolePage(
        storeScoped: true,
        title: 'Custom domain',
        subtitle: 'A branded host for the selected store.',
        child: CustomDomainSettingsView(),
      );
}

// ---------------- Feature flags ----------------

class _FeatureFlagsTab extends ConsumerStatefulWidget {
  const _FeatureFlagsTab();

  @override
  ConsumerState<_FeatureFlagsTab> createState() => _FeatureFlagsTabState();
}

class _FeatureFlagsTabState extends ConsumerState<_FeatureFlagsTab> {
  /// Optimistic values for switches whose PATCH succeeded (or is in flight) —
  /// displayed over the (possibly stale) list until the next full reload.
  final Map<String, bool> _pending = {};

  /// Feature ids with a PATCH in flight; their switch is disabled meanwhile.
  final Set<String> _busy = {};

  Future<void> _toggle(ManagedFeatureFlag flag, bool enabled) async {
    setState(() {
      _pending[flag.id] = enabled;
      _busy.add(flag.id);
    });
    try {
      await ref
          .read(systemRepositoryProvider)
          .toggleFeatureFlag(featureId: flag.id, enabled: enabled);
      // Refresh the override badges and — via the resolve endpoint — the nav,
      // so the module appears/disappears for this signed-in admin immediately.
      ref.invalidate(managedFeatureFlagsProvider);
      ref.invalidate(featureFlagsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content:
                Text('${flag.name} turned ${enabled ? 'ON' : 'OFF'}.')));
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _pending.remove(flag.id)); // revert the switch
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e.message), backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _busy.remove(flag.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final flags = ref.watch(managedFeatureFlagsProvider);
    return AsyncValueView<List<ManagedFeatureFlag>>(
      value: flags,
      onRetry: () => ref.invalidate(managedFeatureFlagsProvider),
      loading: const SkeletonList(),
      data: (list) {
        // Preserve the server's group-then-sortOrder ordering.
        final groups = <String, List<ManagedFeatureFlag>>{};
        for (final f in list) {
          groups.putIfAbsent(f.group, () => []).add(f);
        }
        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
          children: [
            const Text(
              'What this store can see and use. Toggling a module off hides '
              'it from every user of this tenant (owners included) and takes '
              'effect in the app within a minute.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            for (final entry in groups.entries) ...[
              Padding(
                padding: const EdgeInsets.only(top: 16, bottom: 8),
                child: Text(entry.key.toUpperCase(),
                    style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.charcoal500,
                        letterSpacing: 0.5)),
              ),
              AppCard(
                padding: EdgeInsets.zero,
                child: Material(
                  color: Colors.transparent,
                  child: Column(
                    children: [
                      for (var i = 0; i < entry.value.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        _flagTile(entry.value[i]),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _flagTile(ManagedFeatureFlag flag) {
    final value = _pending[flag.id] ?? flag.enabled;
    return SwitchListTile(
      title: Row(
        children: [
          Flexible(child: Text(flag.name)),
          const SizedBox(width: 8),
          if (flag.hasOverride)
            const _Badge(label: 'override', color: AppColors.brand700)
          else
            _Badge(
                label: flag.isDefault ? 'default on' : 'default off',
                color: AppColors.charcoal500),
        ],
      ),
      subtitle: flag.description == null
          ? null
          : Text(flag.description!, style: const TextStyle(fontSize: 12)),
      value: value,
      activeThumbColor: AppColors.brand500,
      onChanged: _busy.contains(flag.id) ? null : (v) => _toggle(flag, v),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(label,
          style: TextStyle(
              fontSize: 10.5, fontWeight: FontWeight.w700, color: color)),
    );
  }
}

// ---------------- API keys ----------------

/// PLATFORM-WIDE providers & credentials — everything here is one config for
/// the whole platform (like smarterFuture's Providers page), so it works with
/// no store selected: the central SMS + Paystack gateways, the AI provider,
/// the wallet mode, and the platform API keys.
class _ProvidersTab extends StatelessWidget {
  const _ProvidersTab();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
      children: const [
        // At-a-glance central pricing for every channel; edit each below.
        _ConsoleGroup(
          label: 'Service pricing',
          children: [_ServicePricingCard()],
        ),
        SizedBox(height: 30),
        _ConsoleGroup(
          label: 'Messaging',
          children: [
            _SmsHealthBanner(),
            SizedBox(height: 20),
            _PlatformSmsCard(),
          ],
        ),
        SizedBox(height: 30),
        // The central gateway must be live before any store can be switched to
        // "Use GoFoodBase's account" — and it is the account payouts sweep out of.
        _ConsoleGroup(
          label: 'Payments',
          children: [_PlatformPaystackCard()],
        ),
        SizedBox(height: 30),
        // The platform-wide provider + key behind AI features (OCR customer
        // import). One config for all stores, like the central gateways above.
        _ConsoleGroup(
          label: 'AI',
          children: [_AiGatewayCard()],
        ),
        SizedBox(height: 30),
        _ConsoleGroup(
          label: 'Wallets',
          children: [_WalletModeCard()],
        ),
        SizedBox(height: 30),
        // Hashed bearer keys for machine-to-machine calls to the platform
        // admin API — platform-wide like everything else on this tab.
        _ConsoleGroup(
          label: 'Platform API keys',
          children: [PlatformKeysCard()],
        ),
      ],
    );
  }
}

/// PER-STORE third-party setup — the selected store's own keys, collection
/// account, sender ID, and per-store costs. Rendered inside a store-scoped
/// [ConsolePage], so it only shows once a store is picked.
class _StoreSetupTab extends StatelessWidget {
  const _StoreSetupTab();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
      children: const [
        // ── Messaging: the store's OWN keys + provider override (for stores
        //    that bring their own gateway). The sending switch + sender ID
        //    live on the SMS wallet page, next to the store's balance.
        _ConsoleGroup(
          label: 'Messaging',
          children: [
            _StoreSmsProviderCard(),
            SizedBox(height: 20),
            _HubtelKeysCard(),
            SizedBox(height: 20),
            _BmsKeysCard(),
          ],
        ),
        SizedBox(height: 30),
        // ── Payments: this store's own keys, where its money goes, and the
        //    customer-side processing fee.
        _ConsoleGroup(
          label: 'Payments',
          children: [
            _PaystackKeysCard(),
            SizedBox(height: 20),
            _PaymentAccountCard(),
            SizedBox(height: 20),
            _ProcessingFeeCard(),
          ],
        ),
        SizedBox(height: 30),
        _ConsoleGroup(
          label: 'Email',
          children: [_EmailConfigCard()],
        ),
        SizedBox(height: 30),
        _ConsoleGroup(
          label: 'Costs',
          children: [_MessageCostsCard()],
        ),
      ],
    );
  }
}

/// SERVICE PRICING — a read-only overview of what every channel costs the
/// platform (base) and charges a store (sell) per unit, with the margin. One
/// glance across SMS, WhatsApp and AI; edit each on its own card / tab.
class _ServicePricingCard extends ConsumerWidget {
  const _ServicePricingCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sms = ref.watch(smsGatewayProvider);
    final wa = ref.watch(whatsappAdminProvider);
    final ai = ref.watch(aiGatewayProvider);

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Service pricing',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text(
            'Central defaults — what each channel costs us and charges a store, '
            'per unit. Edit each on its provider card below (WhatsApp on its tab); '
            'a store can carry a per-store override under Store setup → Costs.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 14),
          _PricingHeaderRow(),
          const Divider(height: 16),
          _PricingRow(
            icon: Icons.sms_outlined,
            label: 'SMS',
            unit: 'per part',
            base: sms.valueOrNull?.gatewayBaseCost,
            sell: sms.valueOrNull?.resellPrice,
            loading: sms.isLoading,
          ),
          _PricingRow(
            icon: Icons.chat_outlined,
            label: 'WhatsApp',
            unit: 'per message',
            base: wa.valueOrNull?.centralBaseCost,
            sell: wa.valueOrNull?.centralResellPrice,
            loading: wa.isLoading,
          ),
          _PricingRow(
            icon: Icons.auto_awesome_outlined,
            label: 'AI',
            unit: 'per action',
            base: ai.valueOrNull?.baseCost,
            sell: ai.valueOrNull?.sellPrice,
            loading: ai.isLoading,
          ),
          const _PricingRow(
            icon: Icons.email_outlined,
            label: 'Email',
            unit: 'set per store',
            base: null,
            sell: null,
            loading: false,
          ),
          if (sms.valueOrNull != null) ...[
            const Divider(height: 20),
            Row(
              children: [
                const Icon(Icons.account_balance_wallet_outlined,
                    size: 16, color: AppColors.charcoal500),
                const SizedBox(width: 8),
                Text('Minimum SMS wallet top-up',
                    style: TextStyle(
                        fontSize: 12.5, color: AppColors.charcoal600)),
                const Spacer(),
                Text('₵${sms.value!.minTopUpAmount.toStringAsFixed(2)}',
                    style: AppTypography.mono(size: 13)),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _PricingHeaderRow extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    TextStyle h() => const TextStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.4,
        color: AppColors.charcoal400);
    return Row(
      children: [
        const SizedBox(width: 26),
        Expanded(flex: 3, child: Text('CHANNEL', style: h())),
        Expanded(
            flex: 2,
            child: Text('BASE', style: h(), textAlign: TextAlign.right)),
        Expanded(
            flex: 2,
            child: Text('SELL', style: h(), textAlign: TextAlign.right)),
        Expanded(
            flex: 2,
            child: Text('MARGIN', style: h(), textAlign: TextAlign.right)),
      ],
    );
  }
}

class _PricingRow extends StatelessWidget {
  const _PricingRow({
    required this.icon,
    required this.label,
    required this.unit,
    required this.base,
    required this.sell,
    required this.loading,
  });

  final IconData icon;
  final String label;
  final String unit;
  final double? base;
  final double? sell;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    String money(double? v) => v == null ? '—' : '₵${v.toStringAsFixed(3)}';
    final margin = (base != null && sell != null) ? sell! - base! : null;
    final mono = AppTypography.mono(size: 12.5);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Icon(icon, size: 18, color: AppColors.charcoal500),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600)),
                Text(unit,
                    style: const TextStyle(
                        fontSize: 11, color: AppColors.charcoal400)),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: loading
                ? const Align(
                    alignment: Alignment.centerRight,
                    child: SizedBox(
                        height: 12,
                        width: 12,
                        child: CircularProgressIndicator(strokeWidth: 2)))
                : Text(money(base),
                    textAlign: TextAlign.right, style: mono),
          ),
          Expanded(
            flex: 2,
            child: Text(money(sell), textAlign: TextAlign.right, style: mono),
          ),
          Expanded(
            flex: 2,
            child: Text(
              margin == null ? '—' : '₵${margin.toStringAsFixed(3)}',
              textAlign: TextAlign.right,
              style: mono.copyWith(
                color: margin == null
                    ? AppColors.charcoal400
                    : (margin >= 0 ? AppColors.success : AppColors.danger),
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// WALLET MODE — platform-wide (`platform_config/singleton.walletMode`).
///
/// `unified` (default): every metered channel (SMS, WhatsApp, email, AI)
/// debits the one shared messaging wallet. `separate`: email and AI get their
/// own wallet docs and top-ups; SMS + WhatsApp stay on the shared wallet.
/// Flipping the mode only changes where NEW charges/top-ups route — existing
/// balances stay where they are.
class _WalletModeCard extends ConsumerWidget {
  const _WalletModeCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(walletModeProvider);

    Future<void> setMode(String next) async {
      try {
        await ref.read(systemRepositoryProvider).setWalletMode(next);
        ref.invalidate(walletModeProvider);
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(next == 'separate'
                  ? 'Wallet mode: separate — email & AI now use their own wallets'
                  : 'Wallet mode: unified — one shared wallet for everything')));
        }
      } on ApiException catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(e.message), backgroundColor: AppColors.danger));
        }
      }
    }

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Wallet mode',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text(
            'Platform-wide. Unified = one shared wallet for every metered '
            'service (today\'s behaviour). Separate = email and AI charge '
            'their own wallets; SMS + WhatsApp stay on the shared one. '
            'Existing balances are never moved.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 12),
          mode.when(
            loading: () => const LinearProgressIndicator(minHeight: 2),
            error: (e, _) => Text('Could not load wallet mode: $e',
                style: const TextStyle(color: AppColors.danger)),
            data: (current) => SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                    value: 'unified',
                    label: Text('Unified'),
                    icon: Icon(Icons.account_balance_wallet_outlined)),
                ButtonSegment(
                    value: 'separate',
                    label: Text('Separate'),
                    icon: Icon(Icons.wallet_outlined)),
              ],
              selected: {current},
              onSelectionChanged: (s) => setMode(s.first),
            ),
          ),
        ],
      ),
    );
  }
}

/// PLATFORM AI PROVIDER — `platform_config/singleton.aiProviderKeys`.
///
/// The provider + key every AI feature (OCR customer import today) runs on,
/// plus the platform-wide pricing: `sellPrice` is what one metered AI action
/// charges a store's wallet (a per-store override lives on the Costs card),
/// `baseCost` is what the platform roughly pays — shown as a live margin.
class _AiGatewayCard extends ConsumerStatefulWidget {
  const _AiGatewayCard();

  @override
  ConsumerState<_AiGatewayCard> createState() => _AiGatewayCardState();
}

class _AiGatewayCardState extends ConsumerState<_AiGatewayCard> {
  static const _providers = ['OPENAI', 'ANTHROPIC', 'GEMINI'];

  String? _provider;
  final _apiKey = TextEditingController();
  final _model = TextEditingController();
  final _sellPrice = TextEditingController();
  final _baseCost = TextEditingController();
  bool? _enabledOverride;
  bool _obscure = true;
  bool _saving = false;
  bool _testing = false;
  bool _seeded = false;
  _SectionStatus? _testResult;

  @override
  void dispose() {
    _apiKey.dispose();
    _model.dispose();
    _sellPrice.dispose();
    _baseCost.dispose();
    super.dispose();
  }

  void _snack(String message, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message),
        backgroundColor: danger ? AppColors.danger : null));
  }

  Future<void> _save() async {
    final key = _apiKey.text.trim();
    double? parsePrice(TextEditingController c, String label) {
      final t = c.text.trim();
      if (t.isEmpty) return null;
      final v = double.tryParse(t);
      if (v == null || v < 0) {
        _snack('Enter a valid $label', danger: true);
        throw const FormatException();
      }
      return v;
    }

    double? sell;
    double? base;
    try {
      sell = parsePrice(_sellPrice, 'sell price');
      base = parsePrice(_baseCost, 'base cost');
    } on FormatException {
      return;
    }

    setState(() => _saving = true);
    try {
      await ref.read(systemRepositoryProvider).updateAiGateway(
            provider: _provider,
            isEnabled: _enabledOverride,
            apiKey: key.isNotEmpty ? key : null,
            model: _model.text.trim().isNotEmpty ? _model.text.trim() : null,
            sellPrice: sell,
            baseCost: base,
          );
      ref.invalidate(aiGatewayProvider);
      ref.invalidate(messageCostsProvider);
      _apiKey.clear();
      _snack('AI provider saved');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final r = await ref.read(systemRepositoryProvider).testAiGateway();
      if (mounted) setState(() => _testResult = _testStatus(r));
    } on ApiException catch (e) {
      if (mounted) setState(() => _testResult = _testError(e.detailedMessage));
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(aiGatewayProvider);
    config.whenData((c) {
      if (!_seeded) {
        _seeded = true;
        _model.text = c.model;
        _sellPrice.text = c.sellPrice > 0 ? c.sellPrice.toString() : '';
        _baseCost.text = c.baseCost > 0 ? c.baseCost.toString() : '';
      }
    });
    final saved = config.valueOrNull;
    final enabled = _enabledOverride ?? saved?.isEnabled ?? false;
    final margin = (double.tryParse(_sellPrice.text) ?? saved?.sellPrice ?? 0) -
        (double.tryParse(_baseCost.text) ?? saved?.baseCost ?? 0);

    return _KeySection(
      title: 'AI provider',
      description:
          'The platform-wide provider + key behind AI features (OCR customer '
          'import). The sell price is what one AI action charges a store\'s '
          'wallet — a per-store override lives under Costs below.',
      status: config.whenOrNull(
        data: (c) => c.hasCredentials
            ? _SectionStatus(
                icon: c.isEnabled
                    ? Icons.check_circle_rounded
                    : Icons.pause_circle_outline_rounded,
                color: c.isEnabled ? AppColors.success : AppColors.charcoal500,
                label:
                    '${c.provider} / ${c.model.isEmpty ? 'no model' : c.model}'
                    ' (${c.apiKey ?? 'key saved'})'
                    '${c.isEnabled ? '' : ' — disabled'}',
              )
            : const _SectionStatus(
                icon: Icons.info_outline_rounded,
                color: AppColors.charcoal500,
                label: 'No AI credentials saved yet'),
      ),
      saving: _saving,
      onTest: _test,
      testing: _testing,
      testResult: _testResult,
      onSave: _save,
      fields: [
        Row(
          children: [
            const Expanded(
              child: Text('Enabled',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.charcoal700)),
            ),
            Switch(
              value: enabled,
              onChanged: (v) => setState(() => _enabledOverride = v),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const Text('Provider',
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal700)),
        const SizedBox(height: 6),
        InputDecorator(
          decoration: InputDecoration(
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              isExpanded: true,
              isDense: true,
              value: _provider ??
                  (_providers.contains(saved?.provider)
                      ? saved?.provider
                      : null),
              hint: const Text('Select a provider'),
              items: [
                for (final p in _providers)
                  DropdownMenuItem(value: p, child: Text(p)),
              ],
              onChanged: (v) => setState(() => _provider = v),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text('API key',
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal700)),
        const SizedBox(height: 6),
        TextField(
          controller: _apiKey,
          obscureText: _obscure,
          style: AppTypography.mono(size: 13),
          decoration: InputDecoration(
            isDense: true,
            hintText: saved?.hasCredentials == true
                ? 'Leave blank to keep the saved key'
                : 'sk-…',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            suffixIcon: IconButton(
              icon: Icon(
                  _obscure
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 18),
              onPressed: () => setState(() => _obscure = !_obscure),
            ),
          ),
        ),
        const SizedBox(height: 14),
        const Text('Model',
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal700)),
        const SizedBox(height: 6),
        TextField(
          controller: _model,
          style: AppTypography.mono(size: 13),
          decoration: InputDecoration(
            isDense: true,
            hintText: 'e.g. gpt-4o-mini / claude-haiku-4-5 / gemini-2.0-flash',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: _aiPriceField(_sellPrice, 'Sell price (per action)'),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _aiPriceField(_baseCost, 'Base cost (per action)'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Margin: ₵${margin.toStringAsFixed(2)} per action',
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: margin >= 0 ? AppColors.success : AppColors.danger),
        ),
      ],
    );
  }

  Widget _aiPriceField(TextEditingController controller, String label) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal700)),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          style: AppTypography.mono(size: 13),
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            isDense: true,
            hintText: '0 = free',
            prefixText: '₵ ',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
      ],
    );
  }
}

/// The PLATFORM (central) SMS gateway — `platform_config/singleton.smsGatewayKeys`.
///
/// Where the platform-wide ACTIVE PROVIDER (Hubtel or BMS) is chosen, and where
/// both providers' central keys live. Every store sends through this unless it
/// has set its own keys. Switching the active provider here is the "Hubtel is
/// slow — move everyone to BMS" lever.
class _PlatformSmsCard extends ConsumerStatefulWidget {
  const _PlatformSmsCard();

  @override
  ConsumerState<_PlatformSmsCard> createState() => _PlatformSmsCardState();
}


class _PlatformSmsCardState extends ConsumerState<_PlatformSmsCard> {
  final _hubtelClientId = TextEditingController();
  final _hubtelClientSecret = TextEditingController();
  final _bmsApiKey = TextEditingController();
  // Central pricing (seeded once from the stored config, then editable).
  final _baseCost = TextEditingController();
  final _resell = TextEditingController();
  final _minTopUp = TextEditingController();
  bool _pricingSeeded = false;
  bool _obscure = true;
  bool _saving = false;
  bool _testing = false;
  bool? _enabledOverride;
  String? _providerOverride;
  _SectionStatus? _testResult;

  @override
  void dispose() {
    _hubtelClientId.dispose();
    _hubtelClientSecret.dispose();
    _bmsApiKey.dispose();
    _baseCost.dispose();
    _resell.dispose();
    _minTopUp.dispose();
    super.dispose();
  }

  void _snack(String msg, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: danger ? AppColors.danger : null,
    ));
  }

  Future<void> _save(SmsGateway current) async {
    final provider = _providerOverride ?? current.provider;
    final enabled = _enabledOverride ?? current.isEnabled;
    final hubId = _hubtelClientId.text.trim();
    final hubSecret = _hubtelClientSecret.text.trim();
    final bmsKey = _bmsApiKey.text.trim();
    final base = double.tryParse(_baseCost.text.trim());
    final resell = double.tryParse(_resell.text.trim());
    final minTop = double.tryParse(_minTopUp.text.trim());
    if (_baseCost.text.trim().isNotEmpty && (base == null || base < 0)) {
      _snack('Enter a valid base cost', danger: true);
      return;
    }
    if (_resell.text.trim().isNotEmpty && (resell == null || resell < 0)) {
      _snack('Enter a valid resell price', danger: true);
      return;
    }
    if (_minTopUp.text.trim().isNotEmpty && (minTop == null || minTop < 0)) {
      _snack('Enter a valid minimum top-up', danger: true);
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(systemRepositoryProvider).updateSmsGateway(
            provider: provider,
            isEnabled: enabled,
            hubtelClientId: hubId.isNotEmpty ? hubId : null,
            hubtelClientSecret: hubSecret.isNotEmpty ? hubSecret : null,
            bmsApiKey: bmsKey.isNotEmpty ? bmsKey : null,
            gatewayBaseCost: base,
            resellPrice: resell,
            minTopUpAmount: minTop,
          );
      ref.invalidate(smsGatewayProvider);
      // Every store resolves its sending account through this gateway.
      ref.invalidate(smsConfigProvider);
      // Central price feeds the message-costs card + the pricing overview.
      ref.invalidate(messageCostsProvider);
      _hubtelClientId.clear();
      _hubtelClientSecret.clear();
      _bmsApiKey.clear();
      setState(() {
        _enabledOverride = null;
        _providerOverride = null;
      });
      _snack('Platform SMS gateway saved');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _test() async {
    final to = await _promptRecipient(context,
        title: 'Send test SMS',
        label: 'Phone number',
        hint: '0244123456',
        keyboardType: TextInputType.phone);
    if (to == null || to.trim().isEmpty) return;
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final r = await ref.read(systemRepositoryProvider).testSmsGateway(to.trim());
      if (mounted) setState(() => _testResult = _testStatus(r));
    } on ApiException catch (e) {
      if (mounted) setState(() => _testResult = _testError(e.detailedMessage));
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Widget _providerChip(String label, String value, String selected) {
    return ChoiceChip(
      label: Text(label),
      selected: selected == value,
      onSelected: (_) => setState(() => _providerOverride = value),
    );
  }

  @override
  Widget build(BuildContext context) {
    final gateway = ref.watch(smsGatewayProvider);
    final current = gateway.valueOrNull;
    final provider = _providerOverride ?? (current?.provider ?? 'HUBTEL');
    final enabled = _enabledOverride ?? (current?.isEnabled ?? false);
    if (!_pricingSeeded && current != null) {
      _pricingSeeded = true;
      _baseCost.text = current.gatewayBaseCost.toString();
      _resell.text = current.resellPrice.toString();
      _minTopUp.text = current.minTopUpAmount.toString();
    }
    final liveMargin = (double.tryParse(_resell.text) ?? 0) -
        (double.tryParse(_baseCost.text) ?? 0);

    return _KeySection(
      title: 'Platform SMS gateway',
      description:
          'The shared account every store sends through. Choose the active '
          'provider here — switch to BMS when Hubtel is slow. Sender IDs are '
          'per-store — set each on its SMS wallet page.',
      status: gateway.whenOrNull(
        data: (g) {
          final name = g.isBms ? 'BMS' : 'Hubtel';
          if (g.isLive) {
            return _SectionStatus(
              icon: Icons.check_circle_rounded,
              color: AppColors.success,
              label: 'Live — every store sends via $name',
            );
          }
          if (g.activeHasCredentials) {
            return _SectionStatus(
              icon: Icons.info_outline_rounded,
              color: AppColors.warning,
              label: '$name keys are saved but the gateway is switched OFF',
            );
          }
          return _SectionStatus(
            icon: Icons.error_outline_rounded,
            color: AppColors.danger,
            label: 'No $name credentials — SMS is down for every central store',
          );
        },
      ),
      saving: _saving,
      onSave: current == null ? () {} : () => _save(current),
      onTest: _test,
      testing: _testing,
      testResult: _testResult,
      fields: [
        const Text('Active provider',
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal700)),
        const SizedBox(height: 8),
        Row(children: [
          _providerChip('Hubtel', 'HUBTEL', provider),
          const SizedBox(width: 8),
          _providerChip('BMS', 'BMS', provider),
        ]),
        const SizedBox(height: 12),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: enabled,
          activeThumbColor: AppColors.brand500,
          title: const Text('Gateway enabled',
              style: TextStyle(fontWeight: FontWeight.w600)),
          subtitle: const Text(
            'Off means no store can send through the central gateway, even with keys on file.',
            style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
          onChanged: (v) => setState(() => _enabledOverride = v),
        ),
        const Divider(height: 24),
        const Text('Hubtel',
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.charcoal700)),
        const SizedBox(height: 10),
        _KeyField(
            controller: _hubtelClientId,
            label: 'Client ID',
            hint: current?.hubtelClientId ?? 'Hubtel client id'),
        const SizedBox(height: 14),
        _KeyField(
          controller: _hubtelClientSecret,
          label: 'Client secret',
          hint: 'Hubtel client secret',
          obscure: _obscure,
          trailing: IconButton(
            icon: Icon(_obscure
                ? Icons.visibility_rounded
                : Icons.visibility_off_rounded),
            onPressed: () => setState(() => _obscure = !_obscure),
          ),
        ),
        const Divider(height: 24),
        const Text('BMS (mNotify)',
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.charcoal700)),
        const SizedBox(height: 10),
        _KeyField(
            controller: _bmsApiKey,
            label: 'API key',
            hint: current?.bmsApiKey ?? 'BMS / mNotify API key'),
        const Divider(height: 24),
        const Text('Pricing (GHS per SMS part)',
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.charcoal700)),
        const SizedBox(height: 4),
        const Text(
          "The default charge every store's wallet sees — a per-store override "
          'on Store setup → Costs can replace it.',
          style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _priceField(
                  _baseCost, 'Base cost', 'what we pay', () => setState(() {})),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _priceField(_resell, 'Resell price', 'what stores pay',
                  () => setState(() {})),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Margin: ₵${liveMargin.toStringAsFixed(3)} per part',
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: liveMargin >= 0 ? AppColors.success : AppColors.danger),
        ),
        const SizedBox(height: 14),
        SizedBox(
          width: 200,
          child: _priceField(_minTopUp, 'Minimum top-up (GHS)', 'e.g. 10', null),
        ),
      ],
    );
  }

  Widget _priceField(TextEditingController c, String label, String hint,
      VoidCallback? onChanged) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal700)),
        const SizedBox(height: 6),
        TextField(
          controller: c,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          style: AppTypography.mono(size: 13),
          onChanged: onChanged == null ? null : (_) => onChanged(),
          decoration: InputDecoration(
            isDense: true,
            hintText: hint,
            prefixText: '₵ ',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
      ],
    );
  }
}


/// The PLATFORM (central) Paystack gateway — `platform_config/singleton`.
///
/// The account GoFoodBase collects into for stores set to "Use GoFoodBase's
/// account", and the one Automatic Payouts sweeps out of. Platform-wide, and NOT
/// the same thing as the store's own keys above.
///
/// This had no in-app surface at all until now (only the separate hirobase-admin
/// portal), which meant the guard that refuses to switch a store to CENTRAL with
/// no central keys was impossible to clear from inside the app.
class _PlatformPaystackCard extends ConsumerStatefulWidget {
  const _PlatformPaystackCard();

  @override
  ConsumerState<_PlatformPaystackCard> createState() =>
      _PlatformPaystackCardState();
}


class _PlatformPaystackCardState extends ConsumerState<_PlatformPaystackCard> {
  final _publicKey = TextEditingController();
  final _secretKey = TextEditingController();
  final _webhookSecret = TextEditingController();
  bool _obscure = true;
  bool _saving = false;
  bool _testing = false;
  bool? _enabledOverride;
  _SectionStatus? _testResult;

  @override
  void dispose() {
    _publicKey.dispose();
    _secretKey.dispose();
    _webhookSecret.dispose();
    super.dispose();
  }

  void _snack(String msg, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: danger ? AppColors.danger : null,
    ));
  }

  Future<void> _save(PaystackGateway current) async {
    final pub = _publicKey.text.trim();
    final sec = _secretKey.text.trim();
    final hook = _webhookSecret.text.trim();
    final enabled = _enabledOverride ?? current.isEnabled;

    setState(() => _saving = true);
    try {
      await ref.read(systemRepositoryProvider).updatePaystackGateway(
            isEnabled: enabled,
            publicKey: pub.isNotEmpty ? pub : null,
            secretKey: sec.isNotEmpty ? sec : null,
            webhookSecret: hook.isNotEmpty ? hook : null,
          );
      ref.invalidate(paystackGatewayProvider);
      // Whether a store may collect centrally depends on this gateway, so the
      // store's own payment-account card must re-evaluate too.
      ref.invalidate(smsConfigProvider);
      _publicKey.clear();
      _secretKey.clear();
      _webhookSecret.clear();
      setState(() => _enabledOverride = null);
      _snack('Platform Paystack gateway saved');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final r = await ref.read(systemRepositoryProvider).testPaystackGateway();
      if (mounted) setState(() => _testResult = _testStatus(r));
    } on ApiException catch (e) {
      if (mounted) setState(() => _testResult = _testError(e.detailedMessage));
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final gateway = ref.watch(paystackGatewayProvider);
    final current = gateway.valueOrNull;
    final enabled = _enabledOverride ?? (current?.isEnabled ?? false);

    return _KeySection(
      title: 'Platform Paystack gateway (GoFoodBase account)',
      description:
          "GoFoodBase's OWN Paystack account. Stores set to “Use GoFoodBase's "
          'account” collect into this, SMS/credit wallet top-ups ALWAYS collect '
          'into it whatever the store uses for its own orders, and Automatic '
          "Payouts transfer out of it. Platform-wide — not a single store's keys.",
      status: gateway.whenOrNull(
        data: (g) => g.isLive
            ? const _SectionStatus(
                icon: Icons.check_circle_rounded,
                color: AppColors.success,
                label: 'Live — stores can collect through GoFoodBase')
            : g.isTestMode
                ? const _SectionStatus(
                    icon: Icons.warning_amber_rounded,
                    color: AppColors.danger,
                    label: 'TEST keys — a store collecting through this CANNOT take '
                        'real payments, and wallet top-ups take no real money. '
                        'Add pk_live_… / sk_live_… keys.')
                : g.hasCredentials
                    ? const _SectionStatus(
                        icon: Icons.info_outline_rounded,
                        color: AppColors.warning,
                        label: 'Keys saved but the gateway is switched OFF')
                    : const _SectionStatus(
                        icon: Icons.error_outline_rounded,
                        color: AppColors.danger,
                        label: 'Not configured — no store can collect through '
                            'GoFoodBase, and payouts cannot run'),
      ),
      saving: _saving,
      onSave: current == null ? () {} : () => _save(current),
      onTest: _test,
      testing: _testing,
      testResult: _testResult,
      fields: [
        // Show the keys actually in effect. The entry fields below are blank by
        // design (a blank field means "keep what's saved"), which left no way to
        // see WHICH GoFoodBase keys were live — the exact question you ask when a
        // checkout comes back wearing a TEST badge.
        if (current != null && current.hasCredentials) ...[
          _EffectiveKeyRow(
              label: 'Public key', value: current.publicKey, isTest: current.isTestMode),
          const SizedBox(height: 6),
          _EffectiveKeyRow(
              label: 'Secret key', value: current.secretKey, isTest: current.isTestMode),
          const SizedBox(height: 6),
          _EffectiveKeyRow(
              label: 'Webhook secret', value: current.webhookSecret, isTest: false),
          const Divider(height: 24),
        ],
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: enabled,
          activeThumbColor: AppColors.brand500,
          title: const Text('Gateway enabled',
              style: TextStyle(fontWeight: FontWeight.w600)),
          subtitle: const Text(
            'Off means no store can collect through GoFoodBase, even with keys on file.',
            style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
          onChanged: (v) => setState(() => _enabledOverride = v),
        ),
        const SizedBox(height: 6),
        _KeyField(
            controller: _publicKey,
            label: 'Public key',
            hint: 'pk_live_… or pk_test_…'),
        const SizedBox(height: 14),
        _KeyField(
          controller: _secretKey,
          label: 'Secret key',
          hint: 'sk_live_… or sk_test_…',
          obscure: _obscure,
          trailing: IconButton(
            icon: Icon(_obscure
                ? Icons.visibility_rounded
                : Icons.visibility_off_rounded),
            onPressed: () => setState(() => _obscure = !_obscure),
          ),
        ),
        const SizedBox(height: 14),
        _KeyField(
            controller: _webhookSecret,
            label: 'Webhook secret (optional)',
            hint: 'used to verify Paystack webhooks'),
      ],
    );
  }
}


/// SMS — the tenant's own Hubtel account (overrides the central gateway when
/// both keys are set; clearing falls back to central).
class _HubtelKeysCard extends ConsumerStatefulWidget {
  const _HubtelKeysCard();

  @override
  ConsumerState<_HubtelKeysCard> createState() => _HubtelKeysCardState();
}


class _HubtelKeysCardState extends ConsumerState<_HubtelKeysCard> {
  final _clientId = TextEditingController();
  final _clientSecret = TextEditingController();
  bool _obscure = true;
  bool _saving = false;
  bool _testing = false;
  _SectionStatus? _testResult;

  @override
  void dispose() {
    _clientId.dispose();
    _clientSecret.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final id = _clientId.text.trim();
    final secret = _clientSecret.text.trim();
    if (id.isEmpty && secret.isEmpty) return;
    setState(() => _saving = true);
    try {
      await ref.read(smsRepositoryProvider).updateHubtelKeys(
            clientId: id.isNotEmpty ? id : null,
            clientSecret: secret.isNotEmpty ? secret : null,
          );
      ref.invalidate(smsConfigProvider);
      _clientId.clear();
      _clientSecret.clear();
      _snack('Hubtel credentials saved');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _test() async {
    final to = await _promptRecipient(context,
        title: 'Send test SMS',
        label: 'Phone number',
        hint: '0244123456',
        keyboardType: TextInputType.phone);
    if (to == null || to.trim().isEmpty) return;
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final r = await ref.read(smsRepositoryProvider).testHubtelKeys(to.trim());
      if (mounted) setState(() => _testResult = _testStatus(r));
    } on ApiException catch (e) {
      if (mounted) setState(() => _testResult = _testError(e.detailedMessage));
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  void _snack(String message, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message),
        backgroundColor: danger ? AppColors.danger : null));
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(smsConfigProvider);
    return _KeySection(
      title: 'SMS — Hubtel',
      description:
          'This store\'s own Hubtel account for SMS sending. Both values must '
          'be set to override the central gateway; clear them to fall back.',
      status: config.whenOrNull(
        data: (c) => c.tenantHasHubtelCredentials
            ? _SectionStatus(
                icon: Icons.check_circle_rounded,
                color: AppColors.success,
                label:
                    'Using this store\'s own Hubtel account (${c.hubtelClientId ?? 'saved'})')
            : c.hasHubtelCredentials
                ? const _SectionStatus(
                    icon: Icons.check_circle_rounded,
                    color: AppColors.success,
                    label: 'Using the central platform gateway')
                : const _SectionStatus(
                    icon: Icons.error_outline_rounded,
                    color: AppColors.danger,
                    label: 'No Hubtel credentials resolve yet'),
      ),
      saving: _saving,
      onTest: _test,
      testing: _testing,
      testResult: _testResult,
      onSave: _save,
      fields: [
        _KeyField(
            controller: _clientId, label: 'Client ID', hint: 'Hubtel client id'),
        const SizedBox(height: 14),
        _KeyField(
          controller: _clientSecret,
          label: 'Client secret',
          hint: 'Hubtel client secret',
          obscure: _obscure,
          trailing: IconButton(
            icon: Icon(_obscure
                ? Icons.visibility_rounded
                : Icons.visibility_off_rounded),
            onPressed: () => setState(() => _obscure = !_obscure),
          ),
        ),
      ],
    );
  }
}


/// Payments — the tenant's own Paystack keys for storefront order payments.
class _PaystackKeysCard extends ConsumerStatefulWidget {
  const _PaystackKeysCard();

  @override
  ConsumerState<_PaystackKeysCard> createState() => _PaystackKeysCardState();
}


class _PaystackKeysCardState extends ConsumerState<_PaystackKeysCard> {
  final _publicKey = TextEditingController();
  final _secretKey = TextEditingController();
  bool _obscure = true;
  bool _saving = false;
  bool _testing = false;
  _SectionStatus? _testResult;

  @override
  void dispose() {
    _publicKey.dispose();
    _secretKey.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final pub = _publicKey.text.trim();
    final sec = _secretKey.text.trim();
    if (pub.isEmpty && sec.isEmpty) return;
    setState(() => _saving = true);
    try {
      await ref.read(smsRepositoryProvider).updatePaystackKeys(
            publicKey: pub.isNotEmpty ? pub : null,
            secretKey: sec.isNotEmpty ? sec : null,
          );
      ref.invalidate(smsConfigProvider);
      _publicKey.clear();
      _secretKey.clear();
      _snack('Paystack keys saved');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final r = await ref.read(smsRepositoryProvider).testPaystackKeys();
      if (mounted) setState(() => _testResult = _testStatus(r));
    } on ApiException catch (e) {
      if (mounted) setState(() => _testResult = _testError(e.detailedMessage));
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  void _snack(String message, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message),
        backgroundColor: danger ? AppColors.danger : null));
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(smsConfigProvider);
    return _KeySection(
      title: 'Payments — Paystack',
      description:
          'This store\'s own Paystack keys for storefront order payments. '
          'Leave blank to route through the platform gateway.',
      // Keys and mode are separate. A store that chose the platform gateway keeps
      // its own keys on file legitimately — reporting "No Paystack keys resolve
      // yet" there is just wrong, and used to push people into re-saving keys,
      // which is the action that reverted their mode. Say which of the two is
      // actually missing.
      status: config.whenOrNull(
        data: (c) {
          if (c.onlinePaymentsReady) {
            return _SectionStatus(
              icon: Icons.check_circle_rounded,
              color: AppColors.success,
              label: c.onlinePaymentsOwnKeys
                  ? 'Configured — using this store\'s own Paystack keys'
                  : 'Configured — using the platform gateway',
            );
          }
          if (c.hasOwnPaystackKeys) {
            // Keys are saved but the store collects centrally, and the central
            // gateway itself isn't configured — that's the thing to fix.
            return const _SectionStatus(
              icon: Icons.info_outline_rounded,
              color: AppColors.warning,
              label: 'Keys saved but unused — this store collects through the '
                  'platform gateway, which has no keys yet',
            );
          }
          return const _SectionStatus(
            icon: Icons.error_outline_rounded,
            color: AppColors.danger,
            label: 'No Paystack keys resolve yet',
          );
        },
      ),
      saving: _saving,
      onTest: _test,
      testing: _testing,
      testResult: _testResult,
      onSave: _save,
      fields: [
        _KeyField(
            controller: _publicKey,
            label: 'Public key',
            hint: 'pk_live_… or pk_test_…'),
        const SizedBox(height: 14),
        _KeyField(
          controller: _secretKey,
          label: 'Secret key',
          hint: 'sk_live_… or sk_test_…',
          obscure: _obscure,
          trailing: IconButton(
            icon: Icon(_obscure
                ? Icons.visibility_rounded
                : Icons.visibility_off_rounded),
            onPressed: () => setState(() => _obscure = !_obscure),
          ),
        ),
      ],
    );
  }
}


/// WHERE THIS STORE'S MONEY IS COLLECTED — its own Paystack account, or
/// GoFoodBase's central gateway (which is what makes Automatic Payouts possible).
///
/// This used to live on the shop owner's Settings → Payments page. It moved here
/// because it decides whose bank account the takings land in, and choosing CENTRAL
/// while the platform gateway has no keys takes the store's checkout down entirely.
/// `PUT /api/payment-settings/keys` is SYSTEM_ADMIN-gated to match, so this is a
/// real restriction and not just a hidden button.
class _PaymentAccountCard extends ConsumerStatefulWidget {
  const _PaymentAccountCard();

  @override
  ConsumerState<_PaymentAccountCard> createState() => _PaymentAccountCardState();
}


class _PaymentAccountCardState extends ConsumerState<_PaymentAccountCard> {
  String? _mode; // null = follow the server
  bool _saving = false;

  void _snack(String msg, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: danger ? AppColors.danger : null,
    ));
  }

  Future<void> _save(String mode) async {
    setState(() => _saving = true);
    try {
      // Keys are omitted — this only moves the store between accounts; its own
      // keys (if any) stay on file untouched.
      await ref.read(paymentConfigRepositoryProvider).setMode(mode: mode);
      ref.invalidate(smsConfigProvider);
      ref.invalidate(paymentSettingsProvider);
      setState(() => _mode = null);
      _snack(mode == 'CENTRAL'
          ? "Now collecting through GoFoodBase's account"
          : "Now collecting into the store's own Paystack account");
    } on ApiException catch (e) {
      // The server refuses CENTRAL when the platform gateway can't collect —
      // surface exactly why rather than a generic failure.
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cfg = ref.watch(smsConfigProvider);
    final gateway = ref.watch(paystackGatewayProvider);
    final serverMode =
        (cfg.valueOrNull?.onlinePaymentsOwnKeys ?? false) ? 'OWN' : 'CENTRAL';
    final mode = _mode ?? serverMode;
    final g = gateway.valueOrNull;
    final gatewayLive = g?.isLive ?? false;
    final gatewayTestKeys = g?.isTestMode ?? false;
    final hasOwnKeys = cfg.valueOrNull?.hasOwnPaystackKeys ?? false;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Payment account', style: AppTypography.display(size: 17)),
          const SizedBox(height: 4),
          const Text(
            "Where this store's online payments are collected. Shop owners cannot "
            'change this.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 12),
          _AccountOption(
            value: 'CENTRAL',
            selected: mode == 'CENTRAL',
            enabled: gatewayLive,
            title: "Use GoFoodBase's account",
            subtitle: gatewayLive
                ? 'We collect the money and pay it out to the shop’s mobile-money '
                    'account on a schedule (Automatic payouts).'
                : gatewayTestKeys
                    ? 'Unavailable — the platform gateway holds Paystack TEST keys. '
                        'This store could not take a real payment. Add live keys below.'
                    : 'Unavailable — set up the Platform Paystack gateway below first. '
                        'Switching now would stop this store taking online payments.',
            onTap: () => setState(() => _mode = 'CENTRAL'),
          ),
          const SizedBox(height: 10),
          _AccountOption(
            value: 'OWN',
            selected: mode == 'OWN',
            enabled: hasOwnKeys,
            title: "Use the store's own Paystack account",
            subtitle: hasOwnKeys
                ? 'Money lands directly in the shop’s Paystack account. No payout needed.'
                : 'Unavailable — no Paystack keys on file for this store (add them above).',
            onTap: () => setState(() => _mode = 'OWN'),
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: (_saving || mode == serverMode) ? null : () => _save(mode),
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Text('Save payment account'),
            ),
          ),
        ],
      ),
    );
  }
}


/// The ONLINE PROCESSING FEE — platform revenue.
///
/// A percentage added to the CUSTOMER's bill at checkout, on top of the cart. It is
/// not the shop's money, so it is not the shop's to set: it moved off the owner's
/// Settings → Payments page. The server rejects the field from a non-admin rather
/// than silently ignoring it.
class _ProcessingFeeCard extends ConsumerStatefulWidget {
  const _ProcessingFeeCard();

  @override
  ConsumerState<_ProcessingFeeCard> createState() => _ProcessingFeeCardState();
}


class _ProcessingFeeCardState extends ConsumerState<_ProcessingFeeCard> {
  final _fee = TextEditingController();
  bool _saving = false;
  bool _seeded = false;

  @override
  void dispose() {
    _fee.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final fee = double.tryParse(_fee.text.trim());
    if (fee == null || fee < 0 || fee > 100) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Enter a fee between 0 and 100.'),
        backgroundColor: AppColors.danger,
      ));
      return;
    }
    setState(() => _saving = true);
    try {
      await ref
          .read(paymentConfigRepositoryProvider)
          .update(onlineProcessingFeePercent: fee);
      ref.invalidate(paymentSettingsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Processing fee saved')));
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.detailedMessage),
          backgroundColor: AppColors.danger,
        ));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(paymentSettingsProvider);
    // Seed the field once from the server, then leave the user's edits alone.
    final current = settings.valueOrNull;
    if (!_seeded && current != null) {
      _fee.text = current.onlineProcessingFeePercent.toString();
      _seeded = true;
    }

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Online processing fee', style: AppTypography.display(size: 17)),
          const SizedBox(height: 4),
          const Text(
            'Added to the customer’s bill at checkout, on top of the cart, when they '
            'pay online. This is platform revenue — shop owners cannot change it.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _fee,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Processing fee (%)',
              helperText: 'e.g. 1 for 1%. Use 0 for no fee.',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Text('Save fee'),
            ),
          ),
        ],
      ),
    );
  }
}


class _AccountOption extends StatelessWidget {
  const _AccountOption({
    required this.value,
    required this.selected,
    required this.enabled,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final String value;
  final bool selected;
  final bool enabled;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: enabled ? 1 : 0.55,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: enabled ? onTap : null,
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
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                color: selected ? AppColors.brand500 : AppColors.charcoal400,
                size: 20,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(subtitle,
                        style: const TextStyle(
                            fontSize: 12, color: AppColors.charcoal500)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// This store's SMS-provider override — follow the platform, or pin this one
/// store to Hubtel or BMS. Pinning needs a resolvable key for that provider
/// (the store's own or the platform's), or the server refuses the switch.
class _StoreSmsProviderCard extends ConsumerStatefulWidget {
  const _StoreSmsProviderCard();

  @override
  ConsumerState<_StoreSmsProviderCard> createState() =>
      _StoreSmsProviderCardState();
}

class _StoreSmsProviderCardState extends ConsumerState<_StoreSmsProviderCard> {
  bool _saving = false;

  void _snack(String msg, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: danger ? AppColors.danger : null,
    ));
  }

  Future<void> _select(String? provider) async {
    setState(() => _saving = true);
    try {
      await ref.read(smsRepositoryProvider).updateSmsProvider(provider);
      ref.invalidate(smsConfigProvider);
      _snack(provider == null
          ? 'This store now follows the platform provider'
          : 'This store is pinned to $provider');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(smsConfigProvider);
    final c = config.valueOrNull;
    final override = c?.smsProvider; // null = follow the platform
    final active = c?.activeProvider ?? '—';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('SMS provider for this store', style: AppTypography.display(size: 18)),
        const SizedBox(height: 4),
        const Text(
          "Follow the platform, or pin this one store to a provider. Pinning needs "
          "a key for that provider — this store's own, or the platform's.",
          style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 12),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('Platform default'),
                    selected: override == null,
                    onSelected: (_saving || c == null) ? null : (_) => _select(null),
                  ),
                  ChoiceChip(
                    label: const Text('Hubtel'),
                    selected: override == 'HUBTEL',
                    onSelected: (_saving || c == null) ? null : (_) => _select('HUBTEL'),
                  ),
                  ChoiceChip(
                    label: const Text('BMS'),
                    selected: override == 'BMS',
                    onSelected: (_saving || c == null) ? null : (_) => _select('BMS'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                override == null
                    ? 'Following the platform — currently sending via $active.'
                    : 'Pinned to $override.',
                style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// SMS — this store's own BMS (mNotify) key. Overrides the central gateway's BMS
/// key for this store when set; clearing falls back to central.
class _BmsKeysCard extends ConsumerStatefulWidget {
  const _BmsKeysCard();

  @override
  ConsumerState<_BmsKeysCard> createState() => _BmsKeysCardState();
}

class _BmsKeysCardState extends ConsumerState<_BmsKeysCard> {
  final _apiKey = TextEditingController();
  bool _obscure = true;
  bool _saving = false;
  bool _testing = false;
  _SectionStatus? _testResult;

  @override
  void dispose() {
    _apiKey.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final key = _apiKey.text.trim();
    if (key.isEmpty) return;
    setState(() => _saving = true);
    try {
      await ref.read(smsRepositoryProvider).updateBmsKey(apiKey: key);
      ref.invalidate(smsConfigProvider);
      _apiKey.clear();
      _snack('BMS key saved');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _test() async {
    final to = await _promptRecipient(context,
        title: 'Send test SMS',
        label: 'Phone number',
        hint: '0244123456',
        keyboardType: TextInputType.phone);
    if (to == null || to.trim().isEmpty) return;
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final r = await ref.read(smsRepositoryProvider).testBmsKey(to.trim());
      if (mounted) setState(() => _testResult = _testStatus(r));
    } on ApiException catch (e) {
      if (mounted) setState(() => _testResult = _testError(e.detailedMessage));
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  void _snack(String message, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message),
        backgroundColor: danger ? AppColors.danger : null));
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(smsConfigProvider);
    return _KeySection(
      title: 'SMS — BMS',
      description:
          "This store's own BMS (mNotify) key for SMS sending. Set it to override "
          "the central gateway's BMS key; clear it to fall back.",
      status: config.whenOrNull(
        data: (c) => c.tenantHasBmsCredentials
            ? _SectionStatus(
                icon: Icons.check_circle_rounded,
                color: AppColors.success,
                label: "Using this store's own BMS key (${c.bmsApiKey ?? 'saved'})")
            : c.hasBmsCredentials
                ? const _SectionStatus(
                    icon: Icons.check_circle_rounded,
                    color: AppColors.success,
                    label: 'Using the central platform BMS key')
                : const _SectionStatus(
                    icon: Icons.info_outline_rounded,
                    color: AppColors.charcoal500,
                    label: 'No BMS key resolves yet'),
      ),
      saving: _saving,
      onTest: _test,
      testing: _testing,
      testResult: _testResult,
      onSave: _save,
      fields: [
        _KeyField(
          controller: _apiKey,
          label: 'API key',
          hint: 'BMS / mNotify API key',
          obscure: _obscure,
          trailing: IconButton(
            icon: Icon(_obscure
                ? Icons.visibility_rounded
                : Icons.visibility_off_rounded),
            onPressed: () => setState(() => _obscure = !_obscure),
          ),
        ),
      ],
    );
  }
}


/// A labelled group of console cards: a small overline + hairline rule, then the
/// cards. Turns the long flat stack into a few short, scannable sections.
class _ConsoleGroup extends StatelessWidget {
  const _ConsoleGroup({required this.label, required this.children});

  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              label.toUpperCase(),
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.2,
                color: AppColors.charcoal400,
              ),
            ),
            const SizedBox(width: 12),
            const Expanded(child: Divider(height: 1)),
          ],
        ),
        const SizedBox(height: 18),
        ...children,
      ],
    );
  }
}

/// The one prominent, scannable element of the Messaging group: which SMS
/// provider is live for the whole platform, and whether it is healthy.
class _SmsHealthBanner extends ConsumerWidget {
  const _SmsHealthBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gateway = ref.watch(smsGatewayProvider);
    return gateway.when(
      loading: () => const SizedBox(
        height: 66,
        child: Center(
          child: SizedBox(
              width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      ),
      error: (_, __) => const SizedBox.shrink(),
      data: (g) {
        final name = g.isBms ? 'BMS' : 'Hubtel';
        final Color color;
        final IconData icon;
        final String status;
        if (g.isLive) {
          color = AppColors.success;
          icon = Icons.check_circle_rounded;
          status = 'Live';
        } else if (g.activeHasCredentials) {
          color = AppColors.warning;
          icon = Icons.pause_circle_outline_rounded;
          status = 'Off';
        } else {
          color = AppColors.danger;
          icon = Icons.error_outline_rounded;
          status = 'No keys';
        }
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: color.withValues(alpha: 0.30)),
          ),
          child: Row(
            children: [
              Icon(icon, color: color, size: 22),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('ACTIVE SMS PROVIDER',
                        style: TextStyle(
                            fontSize: 10.5,
                            letterSpacing: 1,
                            fontWeight: FontWeight.w700,
                            color: AppColors.charcoal500)),
                    const SizedBox(height: 3),
                    Text(name, style: AppTypography.display(size: 18)),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(20)),
                child: Text(status,
                    style: TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w700, color: color)),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Email — storage-only credentials, ready for when email sending ships.
class _EmailConfigCard extends ConsumerStatefulWidget {
  const _EmailConfigCard();

  @override
  ConsumerState<_EmailConfigCard> createState() => _EmailConfigCardState();
}

class _EmailConfigCardState extends ConsumerState<_EmailConfigCard> {
  static const _providers = ['SENDGRID', 'MAILGUN', 'RESEND', 'SMTP', 'OTHER'];

  String? _provider;
  final _apiKey = TextEditingController();
  final _fromEmail = TextEditingController();
  final _fromName = TextEditingController();
  bool _obscure = true;
  bool _saving = false;
  bool _testing = false;
  _SectionStatus? _testResult;

  @override
  void dispose() {
    _apiKey.dispose();
    _fromEmail.dispose();
    _fromName.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final key = _apiKey.text.trim();
    final fromEmail = _fromEmail.text.trim();
    final fromName = _fromName.text.trim();
    if (_provider == null &&
        key.isEmpty &&
        fromEmail.isEmpty &&
        fromName.isEmpty) {
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(systemRepositoryProvider).updateEmailConfig(
            provider: _provider,
            apiKey: key.isNotEmpty ? key : null,
            fromEmail: fromEmail.isNotEmpty ? fromEmail : null,
            fromName: fromName.isNotEmpty ? fromName : null,
          );
      ref.invalidate(emailConfigProvider);
      _apiKey.clear();
      _snack('Email configuration saved');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _test() async {
    final to = await _promptRecipient(context,
        title: 'Send test email',
        label: 'Email address',
        hint: 'you@example.com',
        keyboardType: TextInputType.emailAddress);
    if (to == null || to.trim().isEmpty) return;
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final r =
          await ref.read(systemRepositoryProvider).testEmailConfig(to.trim());
      if (mounted) setState(() => _testResult = _testStatus(r));
    } on ApiException catch (e) {
      if (mounted) setState(() => _testResult = _testError(e.detailedMessage));
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  void _snack(String message, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message),
        backgroundColor: danger ? AppColors.danger : null));
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(emailConfigProvider);
    final saved = config.valueOrNull?.provider;
    final savedProvider =
        saved == null ? null : (_providers.contains(saved) ? saved : 'OTHER');
    return _KeySection(
      title: 'Email (not yet active)',
      description:
          'Storage only — nothing on the platform sends email yet. Credentials '
          'saved here are encrypted and picked up automatically once an '
          'email-sending feature ships.',
      status: config.whenOrNull(
        data: (c) => c.hasCredentials
            ? _SectionStatus(
                icon: Icons.check_circle_rounded,
                color: AppColors.success,
                label:
                    'Saved — ${c.provider ?? 'provider'} / ${c.fromEmail ?? ''} (${c.apiKey ?? 'key saved'})')
            : const _SectionStatus(
                icon: Icons.info_outline_rounded,
                color: AppColors.charcoal500,
                label: 'No email credentials saved yet'),
      ),
      saving: _saving,
      onTest: _test,
      testing: _testing,
      testResult: _testResult,
      onSave: _save,
      fields: [
        const Text('Provider',
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal700)),
        const SizedBox(height: 6),
        InputDecorator(
          decoration: InputDecoration(
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              isExpanded: true,
              isDense: true,
              value: _provider ?? savedProvider,
              hint: const Text('Select a provider'),
              items: [
                for (final p in _providers)
                  DropdownMenuItem(value: p, child: Text(p)),
              ],
              onChanged: (v) => setState(() => _provider = v),
            ),
          ),
        ),
        const SizedBox(height: 14),
        _KeyField(
          controller: _apiKey,
          label: 'API key',
          hint: 'Provider API key',
          obscure: _obscure,
          trailing: IconButton(
            icon: Icon(_obscure
                ? Icons.visibility_rounded
                : Icons.visibility_off_rounded),
            onPressed: () => setState(() => _obscure = !_obscure),
          ),
        ),
        const SizedBox(height: 14),
        _KeyField(
            controller: _fromEmail,
            label: 'From email',
            hint: 'orders@yourstore.com'),
        const SizedBox(height: 14),
        _KeyField(
            controller: _fromName, label: 'From name', hint: 'Your store name'),
      ],
    );
  }
}

// ---------------- shared section scaffolding ----------------

class _SectionStatus {
  const _SectionStatus(
      {required this.icon, required this.color, required this.label});
  final IconData icon;
  final Color color;
  final String label;
}

/// The colored status/result pill shared by the section header and the
/// per-test result line.
class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.status});
  final _SectionStatus status;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: status.color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: status.color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(status.icon, size: 18, color: status.color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(status.label,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: status.color)),
          ),
        ],
      ),
    );
  }
}

_SectionStatus _testStatus(ProviderTestResult r) => _SectionStatus(
      icon: r.ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
      color: r.ok ? AppColors.success : AppColors.danger,
      label: r.message,
    );

_SectionStatus _testError(String message) => _SectionStatus(
      icon: Icons.error_outline_rounded,
      color: AppColors.danger,
      label: message,
    );

/// Small dialog to collect a recipient (phone/email) for a real test send.
Future<String?> _promptRecipient(
  BuildContext context, {
  required String title,
  required String label,
  required String hint,
  TextInputType? keyboardType,
}) {
  final ctrl = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        keyboardType: keyboardType,
        decoration: InputDecoration(labelText: label, hintText: hint),
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Send test')),
      ],
    ),
  );
}

class _KeySection extends StatelessWidget {
  const _KeySection({
    required this.title,
    required this.description,
    required this.fields,
    required this.saving,
    required this.onSave,
    this.status,
    this.onTest,
    this.testing = false,
    this.testResult,
  });

  final String title;
  final String description;
  final List<Widget> fields;
  final bool saving;
  final VoidCallback onSave;
  final _SectionStatus? status;

  /// Optional "Test connection" action. When null, no Test button is shown.
  final VoidCallback? onTest;
  final bool testing;

  /// Result of the last test, rendered as a colored line above the buttons.
  final _SectionStatus? testResult;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: AppTypography.display(size: 18)),
        const SizedBox(height: 4),
        Text(description,
            style:
                const TextStyle(fontSize: 12.5, color: AppColors.charcoal500)),
        const SizedBox(height: 12),
        if (status != null) ...[
          _StatusPill(status: status!),
          const SizedBox(height: 12),
        ],
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ...fields,
              const SizedBox(height: 6),
              const Text(
                'Leave blank to keep the saved values.',
                style: TextStyle(
                    fontSize: 11.5, color: AppColors.charcoal400),
              ),
              if (testResult != null) ...[
                const SizedBox(height: 12),
                _StatusPill(status: testResult!),
              ],
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (onTest != null) ...[
                    OutlinedButton(
                      onPressed: (testing || saving) ? null : onTest,
                      child: testing
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child:
                                  CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Test'),
                    ),
                    const SizedBox(width: 10),
                  ],
                  FilledButton(
                    onPressed: saving ? null : onSave,
                    child: saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : const Text('Save'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One masked key that is currently in effect, with a TEST/LIVE tag. Read-only —
/// the fields below it are for entering a replacement.
class _EffectiveKeyRow extends StatelessWidget {
  const _EffectiveKeyRow({
    required this.label,
    required this.value,
    required this.isTest,
  });

  final String label;
  final String? value;
  final bool isTest;

  @override
  Widget build(BuildContext context) {
    final missing = value == null || value!.isEmpty;
    return Row(
      children: [
        SizedBox(
          width: 108,
          child: Text(label,
              style: const TextStyle(
                  fontSize: 12, color: AppColors.charcoal500)),
        ),
        Expanded(
          child: Text(
            missing ? 'not set' : value!,
            style: AppTypography.mono(size: 12.5).copyWith(
              color: missing ? AppColors.charcoal400 : AppColors.charcoal700,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (!missing) ...[
          const SizedBox(width: 8),
          _Badge(
            label: isTest ? 'TEST' : 'LIVE',
            color: isTest ? AppColors.danger : AppColors.success,
          ),
        ],
      ],
    );
  }
}

class _KeyField extends StatelessWidget {
  const _KeyField({
    required this.controller,
    required this.label,
    required this.hint,
    this.obscure = false,
    this.trailing,
  });

  final TextEditingController controller;
  final String label;
  final String hint;
  final bool obscure;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal700)),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          obscureText: obscure,
          autocorrect: false,
          enableSuggestions: false,
          style: AppTypography.mono(size: 13),
          decoration: InputDecoration(
            isDense: true,
            hintText: hint,
            suffixIcon: trailing,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
      ],
    );
  }
}

/// Per-tenant messaging wallet costs — what one SMS part and one email charge
/// the store's wallet. SMS has a central default that a blank field keeps.
class _MessageCostsCard extends ConsumerStatefulWidget {
  const _MessageCostsCard();

  @override
  ConsumerState<_MessageCostsCard> createState() => _MessageCostsCardState();
}

class _MessageCostsCardState extends ConsumerState<_MessageCostsCard> {
  final _smsCost = TextEditingController();
  final _emailCost = TextEditingController();
  final _waCost = TextEditingController();
  final _aiCost = TextEditingController();
  bool _saving = false;
  bool _seeded = false;

  @override
  void dispose() {
    _smsCost.dispose();
    _emailCost.dispose();
    _waCost.dispose();
    _aiCost.dispose();
    super.dispose();
  }

  void _snack(String message, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message),
        backgroundColor: danger ? AppColors.danger : null));
  }

  /// Blank = clear back to the central/platform price (null override).
  double? _parseOverride(TextEditingController c, String label) {
    final t = c.text.trim();
    if (t.isEmpty) return null;
    final v = double.tryParse(t);
    if (v == null || v < 0) {
      _snack('Enter a valid $label (or leave blank for central)', danger: true);
      throw const FormatException();
    }
    return v;
  }

  Future<void> _save() async {
    double? smsOverride;
    double? waOverride;
    double? aiOverride;
    try {
      smsOverride = _parseOverride(_smsCost, 'SMS cost');
      waOverride = _parseOverride(_waCost, 'WhatsApp cost');
      aiOverride = _parseOverride(_aiCost, 'AI cost');
    } on FormatException {
      return;
    }
    final emailCost = double.tryParse(_emailCost.text.trim());
    if (emailCost == null || emailCost < 0) {
      _snack('Enter a valid email cost', danger: true);
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(systemRepositoryProvider).updateMessageCosts(
            smsResellPriceOverride: smsOverride,
            emailCost: emailCost,
            whatsappResellPriceOverride: waOverride,
            aiCostOverride: aiOverride,
          );
      ref.invalidate(messageCostsProvider);
      _snack('Message costs saved');
    } on ApiException catch (e) {
      _snack(e.message, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final costs = ref.watch(messageCostsProvider);
    // Seed the fields once, the first time the costs load.
    costs.whenData((c) {
      if (!_seeded) {
        _seeded = true;
        _smsCost.text = c.smsOverride?.toString() ?? '';
        _emailCost.text = c.emailCost.toString();
        _waCost.text = c.whatsappOverride?.toString() ?? '';
        _aiCost.text = c.aiOverride?.toString() ?? '';
      }
    });
    final c = costs.valueOrNull;
    String centralHint(double? central) => central != null
        ? 'Blank = central (₵${central.toStringAsFixed(2)})'
        : 'Blank = central';
    return _KeySection(
      title: 'Message costs',
      description:
          'What one SMS part, one email, one WhatsApp message and one AI '
          "action charge this store's messaging wallet. Leave a field blank "
          'to use the central/platform price.',
      status: costs.whenOrNull(
        data: (c) => _SectionStatus(
          icon: Icons.info_outline_rounded,
          color: AppColors.charcoal500,
          label: 'SMS ₵${c.smsEffective.toStringAsFixed(2)}'
              '${c.smsOverride == null ? '' : '*'}'
              ' · Email ₵${c.emailCost.toStringAsFixed(2)}'
              ' · WA ₵${c.whatsappEffective.toStringAsFixed(2)}'
              '${c.whatsappOverride == null ? '' : '*'}'
              ' · AI ₵${c.aiEffective.toStringAsFixed(2)}'
              '${c.aiOverride == null ? '' : '*'}'
              '  (* = override)',
        ),
      ),
      saving: _saving,
      onSave: _save,
      fields: [
        _costField(_smsCost, 'SMS cost (per part)', centralHint(c?.smsCentral)),
        const SizedBox(height: 14),
        _costField(_emailCost, 'Email cost (per email)', 'e.g. 0.05'),
        const SizedBox(height: 14),
        _costField(_waCost, 'WhatsApp cost (per message)',
            centralHint(c?.whatsappCentral)),
        const SizedBox(height: 14),
        _costField(
            _aiCost, 'AI cost (per action)', centralHint(c?.aiSell)),
      ],
    );
  }

  Widget _costField(TextEditingController controller, String label, String hint) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal700)),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          style: AppTypography.mono(size: 13),
          decoration: InputDecoration(
            isDense: true,
            hintText: hint,
            prefixText: '₵ ',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
      ],
    );
  }
}
