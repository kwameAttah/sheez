import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../models/enums.dart';
import '../../../models/provider_test_result.dart';
import '../../auth/application/auth_controller.dart';
import '../../sms/data/sms_repository.dart';
import '../data/system_repository.dart';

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
      length: 2,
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
                ],
              ),
            ),
          ],
          body: const TabBarView(
            children: [
              _FeatureFlagsTab(),
              _ApiKeysTab(),
            ],
          ),
        ),
      ),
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
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      children: const [
        Text(
          'Third-party credentials for this store. Keys are stored encrypted, '
          'shown masked, and can only be changed here — owners see status '
          'only. Leave a field blank to keep the saved value; save an empty '
          'field group to clear it.',
          style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
        ),
        SizedBox(height: 16),
        _HubtelKeysCard(),
        SizedBox(height: 20),
        _PaystackKeysCard(),
        SizedBox(height: 20),
        _EmailConfigCard(),
        SizedBox(height: 20),
        _MessageCostsCard(),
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
                style:
                    TextStyle(fontSize: 11.5, color: AppColors.charcoal400),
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
