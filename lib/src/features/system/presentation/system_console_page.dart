import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../core/utils/formatters.dart';
import '../../../models/enums.dart';
import '../../../models/provider_test_result.dart';
import '../../../models/sms.dart';
import '../../auth/application/auth_controller.dart';
import '../../branches/presentation/branches_settings_page.dart';
import '../../custom_domain/presentation/custom_domain_settings_view.dart';
import '../../media/data/media_repository.dart';
import '../../payouts/presentation/payout_settings_page.dart';
import '../../settings/data/payment_config_repository.dart';
import '../../sms/data/sms_repository.dart';
import '../data/system_repository.dart';
import 'receipt_template_view.dart';
import 'subscription_admin_view.dart';

/// Platform-staff console: per-tenant feature flags + third-party API keys.
///
/// Strictly for the SYSTEM_ADMIN role — NOT `User.isAdmin`, which includes the
/// tenant OWNER (and legacy ADMIN), i.e. exactly the people this surface must
/// stay hidden from. The nav item is allowlisted to the same role; this
/// self-gate covers deep links. The server enforces the role on every
/// endpoint the page calls, so the gate is UX, not the security boundary.
class SystemConsolePage extends ConsumerWidget {
  const SystemConsolePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final role = ref.watch(authControllerProvider).valueOrNull?.user?.role;
    if (role != UserRole.systemAdmin) {
      return Scaffold(
        body: EmptyState(
          title: 'Restricted',
          message: 'This area is for platform staff only.',
          icon: Icons.shield_outlined,
          action: FilledButton.icon(
            onPressed: () => context.go('/dashboard'),
            icon: const Icon(Icons.space_dashboard_outlined, size: 18),
            label: const Text('Go to Dashboard'),
          ),
        ),
      );
    }

    return DefaultTabController(
      length: 8,
      child: Scaffold(
        body: NestedScrollView(
          headerSliverBuilder: (_, __) => [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Text('System console',
                    style: AppTypography.display(size: 26)),
              ),
            ),
            const SliverToBoxAdapter(
              child: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelColor: AppColors.brand700,
                indicatorColor: AppColors.brand500,
                unselectedLabelColor: AppColors.charcoal500,
                tabs: [
                  Tab(text: 'Feature flags'),
                  Tab(text: 'API keys'),
                  Tab(text: 'Subscription'),
                  Tab(text: 'Payouts'),
                  Tab(text: 'Branches'),
                  Tab(text: 'Custom domain'),
                  Tab(text: 'SMS wallet'),
                  Tab(text: 'Receipt'),
                ],
              ),
            ),
          ],
          body: const TabBarView(
            children: [
              _FeatureFlagsTab(),
              _ApiKeysTab(),
              // Tenant entitlement (trial/subscription dates, renewal prices,
              // expiry enforcement) is set FOR a store by platform staff — the
              // store's own /settings/subscription page is read-and-pay-only.
              SubscriptionAdminView(),
              // Automatic payouts moves money OUT of the platform's Paystack
              // balance and sets the platform fee, so it belongs with the payment
              // configuration here — not on the shop owner's Settings page.
              //
              // This is the ONLY place `showPlatformControls` is turned on. The same
              // widget on /settings/payouts renders the shop's view (balance, account,
              // history) for everyone, admins included.
              PayoutSettingsView(showPlatformControls: true),
              // Branch setup is tenant provisioning, like the feature flags above:
              // turning multi-branch on (and PER_BRANCH stock especially) rewires
              // the POS money path, so it is done FOR a shop, not BY one. This is
              // its ONLY home — there is no branch surface under /settings at all.
              BranchesSettingsView(),
              // Custom domain (white-label): register the tenant's host, then
              // verify once Firebase shows it connected + SSL live. Pairs with
              // manual Hosting/Auth console steps (shown in the tab).
              CustomDomainSettingsView(),
              _SmsWalletTab(),
              // Global subscription-receipt template + platform email sender.
              // The receipt PDF is emailed to the customer (and copied to an
              // admin inbox) after a successful subscription payment.
              ReceiptTemplateView(),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------- SMS wallet (manual top-up) ----------------

/// Platform staff manually credit the CURRENT store's SMS wallet for a payment
/// made outside the app (bank transfer, mobile money, cash), with an optional
/// note and a proof-of-payment image. No Paystack.
class _SmsWalletTab extends ConsumerStatefulWidget {
  const _SmsWalletTab();

  @override
  ConsumerState<_SmsWalletTab> createState() => _SmsWalletTabState();
}

class _SmsWalletTabState extends ConsumerState<_SmsWalletTab> {
  final _amount = TextEditingController();
  final _note = TextEditingController();
  String? _proofUrl;
  String? _proofName;
  bool _uploading = false;
  bool _submitting = false;

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  void _snack(String msg, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: danger ? AppColors.danger : null,
    ));
  }

  Future<void> _attachProof() async {
    try {
      final file = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        imageQuality: 70,
        maxWidth: 1600,
      );
      if (file == null) return;
      setState(() => _uploading = true);
      final bytes = await file.readAsBytes();
      final media = await ref.read(mediaRepositoryProvider).upload(
            bytes,
            file.name,
            mimeType: file.mimeType,
            folder: 'sms-topup-proofs',
            alt: 'SMS top-up proof of payment',
          );
      if (mounted) {
        setState(() {
          _proofUrl = media.url;
          _proofName = file.name;
        });
      }
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } catch (_) {
      _snack('Could not attach the image.', danger: true);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _submit() async {
    final amount = double.tryParse(_amount.text.trim());
    if (amount == null || amount <= 0) {
      _snack('Enter a valid amount.', danger: true);
      return;
    }
    setState(() => _submitting = true);
    try {
      await ref.read(systemRepositoryProvider).manualSmsTopUp(
            amount: amount,
            note: _note.text.trim(),
            proofUrl: _proofUrl,
          );
      ref.invalidate(smsWalletProvider);
      _amount.clear();
      _note.clear();
      setState(() {
        _proofUrl = null;
        _proofName = null;
      });
      _snack('Wallet topped up by ${Formatters.money(amount)}.');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final wallet = ref.watch(smsWalletProvider);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
      children: [
        AppCard(
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('SMS wallet balance',
                        style: TextStyle(
                            fontSize: 12.5, color: AppColors.charcoal500)),
                    const SizedBox(height: 4),
                    wallet.when(
                      data: (w) => Text(Formatters.money(w.balance),
                          style: AppTypography.display(size: 26)),
                      loading: () =>
                          Text('…', style: AppTypography.display(size: 26)),
                      error: (_, __) =>
                          Text('—', style: AppTypography.display(size: 26)),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh_rounded),
                onPressed: () => ref.invalidate(smsWalletProvider),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        Text('Manual top-up', style: AppTypography.display(size: 18)),
        const SizedBox(height: 4),
        const Text(
          'Credit this store’s SMS wallet for a payment made outside the app '
          '(bank transfer, mobile money, cash). No Paystack — attach the proof of '
          'payment or add a note so the credit is auditable.',
          style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 12),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Amount (GHS)',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.charcoal700)),
              const SizedBox(height: 6),
              TextField(
                controller: _amount,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'e.g. 50',
                  prefixText: '₵ ',
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
              const SizedBox(height: 16),
              const Text('Note (optional)',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.charcoal700)),
              const SizedBox(height: 6),
              TextField(
                controller: _note,
                minLines: 2,
                maxLines: 4,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'e.g. MoMo from 024… on 17 Jul, ref 12345',
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
              const SizedBox(height: 16),
              const Text('Proof of payment (optional)',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.charcoal700)),
              const SizedBox(height: 6),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: _uploading ? null : _attachProof,
                    icon: _uploading
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child:
                                CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.attach_file_rounded, size: 18),
                    label:
                        Text(_proofUrl == null ? 'Attach image' : 'Replace'),
                  ),
                  if (_proofUrl != null) ...[
                    const SizedBox(width: 10),
                    const Icon(Icons.check_circle_rounded,
                        size: 18, color: AppColors.success),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(_proofName ?? 'Attached',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 12.5, color: AppColors.charcoal600)),
                    ),
                    IconButton(
                      tooltip: 'Remove',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => setState(() {
                        _proofUrl = null;
                        _proofName = null;
                      }),
                    ),
                  ],
                ],
              ),
              if (_proofUrl != null) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.network(
                    _proofUrl!,
                    height: 140,
                    width: double.infinity,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: _submitting ? null : _submit,
                  child: _submitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Text('Top up wallet'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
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

class _ApiKeysTab extends StatelessWidget {
  const _ApiKeysTab();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
      children: const [
        Text(
          'Third-party credentials for this store. Keys are stored encrypted, '
          'shown masked, and can only be changed here — owners see status only.',
          style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
        ),
        SizedBox(height: 22),
        // ── Messaging: the platform provider switch + health up top, then the
        //    per-store overrides. The sender ID + enable switch live here (not on
        //    the owner's SMS page) because an unapproved sender is accepted by the
        //    gateway and never delivered — a gateway decision, not a shop one.
        _ConsoleGroup(
          label: 'Messaging',
          children: [
            _SmsHealthBanner(),
            SizedBox(height: 20),
            _PlatformSmsCard(),
            SizedBox(height: 20),
            _SmsSendingCard(),
            SizedBox(height: 20),
            _StoreSmsProviderCard(),
            SizedBox(height: 20),
            _HubtelKeysCard(),
            SizedBox(height: 20),
            _BmsKeysCard(),
            SizedBox(height: 20),
            _WhatsappGatewayCard(),
          ],
        ),
        SizedBox(height: 30),
        // ── Payments: this store's own keys, where its money goes, the platform
        //    fee, and GoFoodBase's own gateway (which must be live before a store
        //    can be switched to "Use GoFoodBase's account").
        _ConsoleGroup(
          label: 'Payments',
          children: [
            _PaystackKeysCard(),
            SizedBox(height: 20),
            _PaymentAccountCard(),
            SizedBox(height: 20),
            _ProcessingFeeCard(),
            SizedBox(height: 20),
            _PlatformPaystackCard(),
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

/// SMS SENDING — the store's on/off switch and its sender ID.
///
/// This was a Settings tab on the owner-facing SMS page. It moved here because
/// neither field is really the shop's to set: the sender ID must be approved by
/// the telcos on the Hubtel account before a single message is delivered, and an
/// unapproved one fails silently — Hubtel accepts the send, the wallet is
/// debited, and nothing arrives. `PUT /api/sms/config` is SYSTEM_ADMIN-gated to
/// match, so this is a real restriction and not just a hidden button.
class _SmsSendingCard extends ConsumerStatefulWidget {
  const _SmsSendingCard();

  @override
  ConsumerState<_SmsSendingCard> createState() => _SmsSendingCardState();
}

class _SmsSendingCardState extends ConsumerState<_SmsSendingCard> {
  final _senderId = TextEditingController();
  bool _saving = false;
  bool? _enabledOverride;
  bool _seeded = false;

  @override
  void dispose() {
    _senderId.dispose();
    super.dispose();
  }

  void _snack(String msg, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: danger ? AppColors.danger : null,
    ));
  }

  Future<void> _save(SmsConfig current) async {
    final sender = _senderId.text.trim();
    final enabled = _enabledOverride ?? current.tenantSmsEnabled;
    final enabledChanged = enabled != current.tenantSmsEnabled;
    final senderChanged = sender != (current.tenantSenderId ?? '');
    if (!enabledChanged && !senderChanged) return;

    setState(() => _saving = true);
    try {
      await ref.read(smsRepositoryProvider).updateSmsConfig(
            isEnabled: enabledChanged ? enabled : null,
            hubtelSenderId: senderChanged ? sender : null,
          );
      ref.invalidate(smsConfigProvider);
      setState(() => _enabledOverride = null);
      _snack('SMS settings saved');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(smsConfigProvider);
    final current = config.valueOrNull;

    // Seed the sender field once from the server, then leave edits alone.
    if (!_seeded && current != null) {
      _senderId.text = current.tenantSenderId ?? '';
      _seeded = true;
    }
    final enabled = _enabledOverride ?? (current?.tenantSmsEnabled ?? false);

    return _KeySection(
      title: 'SMS sending',
      description:
          'Whether this store can send SMS at all, and the name recipients see '
          'as the sender. Shop owners cannot change either.',
      status: config.whenOrNull(
        data: (c) {
          if (!c.platformSmsEnabled) {
            return const _SectionStatus(
              icon: Icons.error_outline_rounded,
              color: AppColors.danger,
              label: 'The platform SMS gateway is OFF — no store can send, '
                  'whatever this switch says',
            );
          }
          if (!c.tenantSmsEnabled) {
            return const _SectionStatus(
              icon: Icons.info_outline_rounded,
              color: AppColors.charcoal500,
              label: 'Sending is OFF for this store',
            );
          }
          return _SectionStatus(
            icon: Icons.check_circle_rounded,
            color: AppColors.success,
            label: 'Sending is ON — as “${c.hubtelSenderId ?? 'default'}”',
          );
        },
      ),
      saving: _saving,
      onSave: current == null ? () {} : () => _save(current),
      // Both fields are seeded from the server, so the default "leave blank to
      // keep the saved value" note would be a lie: a blank sender ID clears the
      // override back to the platform default.
      footnote: null,
      fields: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: enabled,
          activeThumbColor: AppColors.brand500,
          title: const Text('Enable SMS for this store',
              style: TextStyle(fontWeight: FontWeight.w600)),
          subtitle: const Text(
            'Campaigns and order alerts only send when this is on. Turn it on '
            'once the sender ID is telco-approved and the wallet has credit.',
            style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
          onChanged: current == null
              ? null
              : (v) => setState(() => _enabledOverride = v),
        ),
        const SizedBox(height: 10),
        _KeyField(
          controller: _senderId,
          label: 'Sender ID (max 11 characters)',
          hint: current?.hubtelSenderId ?? 'e.g. MyStore',
        ),
        const SizedBox(height: 6),
        const Text(
          'Must be approved on the SMS gateway. An unapproved sender is accepted '
          'by Hubtel and never delivered — the wallet still pays. Leave blank to '
          'use the platform default.',
          style: TextStyle(fontSize: 11.5, color: AppColors.charcoal400),
        ),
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
  final _hubtelSenderId = TextEditingController();
  final _bmsApiKey = TextEditingController();
  final _bmsSenderId = TextEditingController();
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
    _hubtelSenderId.dispose();
    _bmsApiKey.dispose();
    _bmsSenderId.dispose();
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
    final hubSender = _hubtelSenderId.text.trim();
    final bmsKey = _bmsApiKey.text.trim();
    final bmsSender = _bmsSenderId.text.trim();
    setState(() => _saving = true);
    try {
      await ref.read(systemRepositoryProvider).updateSmsGateway(
            provider: provider,
            isEnabled: enabled,
            hubtelClientId: hubId.isNotEmpty ? hubId : null,
            hubtelClientSecret: hubSecret.isNotEmpty ? hubSecret : null,
            hubtelSenderId: hubSender.isNotEmpty ? hubSender : null,
            bmsApiKey: bmsKey.isNotEmpty ? bmsKey : null,
            bmsSenderId: bmsSender.isNotEmpty ? bmsSender : null,
          );
      ref.invalidate(smsGatewayProvider);
      // Every store resolves its sending account through this gateway.
      ref.invalidate(smsConfigProvider);
      _hubtelClientId.clear();
      _hubtelClientSecret.clear();
      _hubtelSenderId.clear();
      _bmsApiKey.clear();
      _bmsSenderId.clear();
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

    return _KeySection(
      title: 'Platform SMS gateway',
      description:
          'The account every store sends through unless it sets its own keys. '
          'Choose the active provider here — switch to BMS when Hubtel is slow.',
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
            controller: _hubtelSenderId,
            label: 'Sender ID (max 11 characters)',
            hint: current?.hubtelSenderId ?? 'GoFoodBase'),
        const SizedBox(height: 14),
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
            controller: _bmsSenderId,
            label: 'Sender ID (max 11 characters)',
            hint: current?.bmsSenderId ?? 'GoFoodBase'),
        const SizedBox(height: 14),
        _KeyField(
            controller: _bmsApiKey,
            label: 'API key',
            hint: current?.bmsApiKey ?? 'BMS / mNotify API key'),
      ],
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

/// WHATSAPP GATEWAY — the platform-wide waapi.app account (Bearer token +
/// per-message price + master switch) that powers WhatsApp for every shop.
/// Enabling it makes the WhatsApp card appear on each shop's SMS page; the shop
/// then provisions an instance and connects its own number. SYSTEM_ADMIN only —
/// it's an unofficial API and the token is platform money.
class _WhatsappGatewayCard extends ConsumerStatefulWidget {
  const _WhatsappGatewayCard();

  @override
  ConsumerState<_WhatsappGatewayCard> createState() =>
      _WhatsappGatewayCardState();
}

class _WhatsappGatewayCardState extends ConsumerState<_WhatsappGatewayCard> {
  final _token = TextEditingController();
  final _price = TextEditingController();
  bool _obscure = true;
  bool _enabled = false;
  bool _saving = false;
  bool _seeded = false;
  bool _testing = false;
  _SectionStatus? _testResult;

  @override
  void dispose() {
    _token.dispose();
    _price.dispose();
    super.dispose();
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final r = await ref.read(smsRepositoryProvider).testWhatsappToken();
      if (mounted) setState(() => _testResult = _testStatus(r));
    } on ApiException catch (e) {
      if (mounted) setState(() => _testResult = _testError(e.detailedMessage));
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final token = _token.text.trim();
      final price = double.tryParse(_price.text.trim());
      await ref.read(smsRepositoryProvider).updateWhatsappCentral(
            apiToken: token.isEmpty ? null : token,
            isEnabled: _enabled,
            resellPrice: price,
          );
      ref.invalidate(smsConfigProvider);
      _token.clear();
      _snack('WhatsApp gateway saved');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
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
    // Seed the switch + price once from the server (the token is never echoed).
    config.whenData((c) {
      if (!_seeded) {
        _seeded = true;
        _enabled = c.whatsappPlatformEnabled;
        if (c.whatsappResellPrice > 0) {
          _price.text = c.whatsappResellPrice.toStringAsFixed(2);
        }
      }
    });
    return _KeySection(
      title: 'WhatsApp — waapi gateway',
      description:
          'The platform waapi.app account that powers WhatsApp for all shops. '
          'Unofficial API — enable it and each shop can connect its own number. '
          'Token is stored encrypted.',
      footnote: 'Leave the token blank to keep the saved one.',
      status: config.whenOrNull(
        data: (c) => c.whatsappPlatformEnabled
            ? const _SectionStatus(
                icon: Icons.check_circle_rounded,
                color: AppColors.success,
                label: 'WhatsApp gateway is configured and enabled')
            : const _SectionStatus(
                icon: Icons.info_outline_rounded,
                color: AppColors.charcoal500,
                label: 'Not configured — add a waapi token and enable'),
      ),
      saving: _saving,
      onSave: _save,
      onTest: _test,
      testing: _testing,
      testResult: _testResult,
      fields: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Enable WhatsApp gateway'),
          value: _enabled,
          onChanged: _saving ? null : (v) => setState(() => _enabled = v),
        ),
        _KeyField(
          controller: _token,
          label: 'waapi API token',
          hint: 'waapi.app Bearer token',
          obscure: _obscure,
          trailing: IconButton(
            icon: Icon(_obscure
                ? Icons.visibility_rounded
                : Icons.visibility_off_rounded),
            onPressed: () => setState(() => _obscure = !_obscure),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _price,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            labelText: 'Price per WhatsApp message (GHS)',
            hintText: 'e.g. 0.10',
            isDense: true,
            border: OutlineInputBorder(),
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
    this.footnote = 'Leave blank to keep the saved values.',
  });

  final String title;
  final String description;
  final List<Widget> fields;
  final bool saving;
  final VoidCallback onSave;
  final _SectionStatus? status;

  /// The small line under the fields. The default is right for secret keys (which
  /// are never echoed back, so a blank field means "unchanged") but wrong for a
  /// section whose fields are seeded from the server — pass null to drop it.
  final String? footnote;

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
              if (footnote != null) ...[
                const SizedBox(height: 6),
                Text(
                  footnote!,
                  style: const TextStyle(
                      fontSize: 11.5, color: AppColors.charcoal400),
                ),
              ],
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
  bool _saving = false;
  bool _seeded = false;

  @override
  void dispose() {
    _smsCost.dispose();
    _emailCost.dispose();
    super.dispose();
  }

  void _snack(String message, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message),
        backgroundColor: danger ? AppColors.danger : null));
  }

  Future<void> _save() async {
    final smsText = _smsCost.text.trim();
    double? smsOverride; // null = clear back to the central price
    if (smsText.isNotEmpty) {
      final parsed = double.tryParse(smsText);
      if (parsed == null || parsed < 0) {
        _snack('Enter a valid SMS cost (or leave blank for central)', danger: true);
        return;
      }
      smsOverride = parsed;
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
      }
    });
    final central = costs.valueOrNull?.smsCentral;
    return _KeySection(
      title: 'Message costs',
      description:
          "What one SMS part and one email charge this store's messaging "
          'wallet. Leave SMS blank to use the central price.',
      status: costs.whenOrNull(
        data: (c) => _SectionStatus(
          icon: Icons.info_outline_rounded,
          color: AppColors.charcoal500,
          label: 'SMS ₵${c.smsEffective.toStringAsFixed(2)}'
              '${c.smsOverride == null ? ' (central)' : ' (override)'}'
              ' · Email ₵${c.emailCost.toStringAsFixed(2)}',
        ),
      ),
      saving: _saving,
      onSave: _save,
      fields: [
        _costField(
          _smsCost,
          'SMS cost (per part)',
          central != null ? 'Blank = central (₵${central.toStringAsFixed(2)})' : 'Blank = central',
        ),
        const SizedBox(height: 14),
        _costField(_emailCost, 'Email cost (per email)', 'e.g. 0.05'),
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
