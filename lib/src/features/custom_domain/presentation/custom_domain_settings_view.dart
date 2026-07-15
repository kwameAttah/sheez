import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../settings/data/settings_repository.dart';
import '../data/custom_domain_repository.dart';

/// Platform-staff (SYSTEM_ADMIN) custom-domain management — a System-console tab.
///
/// Attaching / verifying / removing is here (not on the shop owner's Settings)
/// because it pairs with Firebase console steps only platform staff can do
/// (attach the host to Hosting + add it to Auth authorized domains) and is a
/// paid add-on. The server role-gates every write; this view mirrors the
/// payouts/API-keys tab idiom (AsyncValueView + widget-owned mutations).
class CustomDomainSettingsView extends ConsumerStatefulWidget {
  const CustomDomainSettingsView({super.key});

  @override
  ConsumerState<CustomDomainSettingsView> createState() =>
      _CustomDomainSettingsViewState();
}

class _CustomDomainSettingsViewState
    extends ConsumerState<CustomDomainSettingsView> {
  final _host = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _host.dispose();
    super.dispose();
  }

  void _toast(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? AppColors.danger : null,
      ),
    );
  }

  Future<void> _run(Future<void> Function() action, String okMessage) async {
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(customDomainProvider);
      // The active host feeds link branding via GET /api/settings, so refresh it.
      ref.invalidate(storeSettingsProvider);
      _toast(okMessage);
    } on ApiException catch (e) {
      _toast(e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final entitled = ref.watch(customDomainEntitledProvider);
    final async = ref.watch(customDomainProvider);
    return AsyncValueView<CustomDomain?>(
      value: async,
      onRetry: () => ref.invalidate(customDomainProvider),
      data: (domain) => ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 96),
        children: [
          const _StepsCard(),
          const SizedBox(height: 16),
          if (!entitled) ...[
            const _WarningBanner(
              'This tenant is not entitled to custom domains. Turn on the '
              '"custom_domain" feature for it in the Feature flags tab first.',
            ),
            const SizedBox(height: 16),
          ],
          _manageCard(domain, entitled),
        ],
      ),
    );
  }

  Widget _manageCard(CustomDomain? domain, bool entitled) {
    final hasDomain = domain != null &&
        domain.status != CustomDomainStatus.none &&
        domain.status != CustomDomainStatus.disabled;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Custom domain', style: AppTypography.display(size: 16)),
          const SizedBox(height: 4),
          const Text(
            'Register the tenant\'s host, then verify once Firebase shows it '
            'connected with a live certificate.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 16),
          if (hasDomain) ...[
            Row(
              children: [
                Expanded(
                  child: Text(domain.host,
                      style: AppTypography.mono(size: 13)),
                ),
                _statusChip(domain.status),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                if (domain.status == CustomDomainStatus.pending)
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _run(
                                () => ref
                                    .read(customDomainRepositoryProvider)
                                    .verify(),
                                'Domain verified — now live',
                              ),
                      icon: _busy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child:
                                  CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.verified_rounded, size: 18),
                      label: const Text('Verify (DNS + SSL live)'),
                    ),
                  ),
                if (domain.status == CustomDomainStatus.pending)
                  const SizedBox(width: 12),
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _run(
                            () => ref
                                .read(customDomainRepositoryProvider)
                                .remove(),
                            'Domain removed',
                          ),
                  icon: const Icon(Icons.link_off_rounded, size: 18),
                  label: const Text('Remove'),
                ),
              ],
            ),
          ] else ...[
            TextField(
              controller: _host,
              enabled: entitled && !_busy,
              autocorrect: false,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Domain host',
                hintText: 'app.acme.com',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: (!entitled || _busy)
                    ? null
                    : () {
                        final host = _host.text.trim();
                        if (host.isEmpty) {
                          _toast('Enter a domain host', error: true);
                          return;
                        }
                        _run(
                          () => ref
                              .read(customDomainRepositoryProvider)
                              .attach(host),
                          'Domain registered — status pending',
                        );
                      },
                icon: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.add_link_rounded, size: 18),
                label: const Text('Register domain'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _statusChip(CustomDomainStatus status) {
    final (label, color) = switch (status) {
      CustomDomainStatus.active => ('Active', AppColors.success),
      CustomDomainStatus.pending => ('Pending', AppColors.warning),
      CustomDomainStatus.disabled => ('Disabled', AppColors.charcoal400),
      CustomDomainStatus.none ||
      CustomDomainStatus.unknown =>
        ('None', AppColors.charcoal400),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(label,
          style: TextStyle(
              fontSize: 11.5, fontWeight: FontWeight.w600, color: color)),
    );
  }
}

/// The manual console steps that bracket the in-app register/verify.
class _StepsCard extends StatelessWidget {
  const _StepsCard();

  @override
  Widget build(BuildContext context) {
    const steps = [
      'Firebase console → Hosting → gofoodbasev2 → add the custom domain; give the tenant the DNS records.',
      'Firebase console → Authentication → Settings → Authorized domains → add the same host (required for staff login).',
      'Register the host below (status → pending).',
      'Once Firebase shows it connected with a live SSL certificate, tap Verify (status → active).',
    ];
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: const [
              Icon(Icons.checklist_rounded,
                  size: 18, color: AppColors.brand600),
              SizedBox(width: 8),
              Text('Setup steps',
                  style: TextStyle(fontWeight: FontWeight.w600)),
            ],
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < steps.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${i + 1}. ',
                      style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.brand700)),
                  Expanded(
                    child: Text(steps[i],
                        style: const TextStyle(
                            fontSize: 12.5, color: AppColors.charcoal600)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _WarningBanner extends StatelessWidget {
  const _WarningBanner(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline_rounded,
              size: 18, color: AppColors.warning),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                style: const TextStyle(
                    fontSize: 12.5, color: AppColors.charcoal700)),
          ),
        ],
      ),
    );
  }
}
