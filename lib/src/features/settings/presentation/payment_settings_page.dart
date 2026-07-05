import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/sms.dart';
import '../../../models/store_settings.dart';
import '../../sms/data/sms_repository.dart';
import '../data/settings_repository.dart';

/// Admin config for accepting online payments (Paystack) on the public
/// storefront: the per-tenant **enable** switch (`onlinePayEnabled` store
/// setting) plus a read-only status of the keys that resolve. The Paystack
/// keys themselves are managed by platform staff in the System console
/// (SYSTEM_ADMIN-only) — owners see status here, never the keys. The
/// storefront only offers "Pay now" once payments are enabled AND usable keys
/// resolve — enforced by the server's `/branding` endpoint.
class PaymentSettingsPage extends ConsumerWidget {
  const PaymentSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(storeSettingsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Payments')),
      body: AsyncValueView<StoreSettings>(
        value: settings,
        onRetry: () => ref.invalidate(storeSettingsProvider),
        data: (s) => _Editor(settings: s),
      ),
    );
  }
}

class _Editor extends ConsumerStatefulWidget {
  const _Editor({required this.settings});
  final StoreSettings settings;

  @override
  ConsumerState<_Editor> createState() => _EditorState();
}

class _EditorState extends ConsumerState<_Editor> {
  late bool _enabled = widget.settings.onlinePayEnabled;
  bool _saving = false;

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await ref
          .read(settingsRepositoryProvider)
          .update({'onlinePayEnabled': _enabled});
      ref.invalidate(storeSettingsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Payment settings saved')),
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
    final config = ref.watch(smsConfigProvider);
    return Stack(
      children: [
        ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
          children: [
            Text('Online payments', style: AppTypography.display(size: 18)),
            const SizedBox(height: 4),
            const Text(
              'Let customers pay for online orders with card or mobile money via '
              'Paystack. When off, the storefront only offers pay-on-collection.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            AppCard(
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Enable online payments (Paystack)'),
                subtitle: const Text(
                  'Off by default. Requires payment keys (see status below).',
                  style: TextStyle(fontSize: 12),
                ),
                value: _enabled,
                activeThumbColor: AppColors.brand500,
                onChanged: (v) => setState(() => _enabled = v),
              ),
            ),
            const SizedBox(height: 24),

            Text('Payment keys', style: AppTypography.display(size: 18)),
            const SizedBox(height: 4),
            const Text(
              'Paystack keys are managed by GoFoodBase support. Contact support '
              'to set up or change where your money is routed.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            config.when(
              loading: () => const _StatusChip(
                icon: Icons.hourglass_empty_rounded,
                label: 'Checking payment status…',
                color: AppColors.charcoal500,
              ),
              error: (_, __) => const SizedBox.shrink(),
              data: _statusChip,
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

  Widget _statusChip(SmsConfig config) {
    if (config.onlinePaymentsReady) {
      return _StatusChip(
        icon: Icons.check_circle_rounded,
        color: AppColors.success,
        label: config.onlinePaymentsOwnKeys
            ? 'Configured — using your own Paystack keys'
            : 'Configured — using the platform gateway',
      );
    }
    return const _StatusChip(
      icon: Icons.error_outline_rounded,
      color: AppColors.danger,
      label: 'No Paystack keys yet — contact support to accept payments',
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(label,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: color)),
          ),
        ],
      ),
    );
  }
}
