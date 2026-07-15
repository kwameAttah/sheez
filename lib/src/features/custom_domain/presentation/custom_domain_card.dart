import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../data/custom_domain_repository.dart';

/// Read-only custom-domain status for the tenant Settings page. Shows the shop
/// owner where their own web address stands (pending / active) and what to do
/// next. Attaching / verifying is platform-staff-only and lives in the System
/// console (see `CustomDomainSettingsView`); this card never mutates.
///
/// Hidden entirely unless the tenant is entitled (`custom_domain`) or already
/// has a domain on file, so shops without the add-on never see it.
class CustomDomainCard extends ConsumerWidget {
  const CustomDomainCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entitled = ref.watch(customDomainEntitledProvider);
    final domain = ref.watch(customDomainProvider).valueOrNull;

    if (!entitled && domain == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.language_rounded,
                    size: 20, color: AppColors.brand600),
                const SizedBox(width: 8),
                Text('Custom domain',
                    style: AppTypography.display(size: 15)),
                const Spacer(),
                if (domain != null) _StatusPill(domain.status),
              ],
            ),
            const SizedBox(height: 12),
            ..._body(context, domain),
          ],
        ),
      ),
    );
  }

  List<Widget> _body(BuildContext context, CustomDomain? domain) {
    if (domain == null ||
        domain.status == CustomDomainStatus.none ||
        domain.status == CustomDomainStatus.disabled) {
      return [
        const Text(
          'Run your shop on your own web address (e.g. app.yourshop.com) — '
          'your staff, storefront and customer links all on your brand. '
          'Contact support to set it up.',
          style: TextStyle(fontSize: 13, color: AppColors.charcoal600),
        ),
      ];
    }

    return [
      _HostRow(host: domain.host),
      const SizedBox(height: 12),
      if (domain.status == CustomDomainStatus.pending)
        const _InfoNote(
          icon: Icons.dns_rounded,
          text:
              'Setup in progress. Add the DNS records shared with you at your '
              'domain registrar. Once your provider verifies ownership, the '
              'secure certificate is issued automatically — this can take up to '
              '24 hours. Your domain goes live after our team confirms it.',
        )
      else if (domain.status == CustomDomainStatus.active)
        const _InfoNote(
          icon: Icons.check_circle_rounded,
          color: AppColors.success,
          text:
              'Live. Your storefront, QR/share links and payment receipts now '
              'use your own domain.',
        ),
    ];
  }
}

class _HostRow extends StatelessWidget {
  const _HostRow({required this.host});
  final String host;

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: host));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Domain copied')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => _copy(context),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.cream100,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.cream300),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                host,
                style: AppTypography.mono(size: 12.5),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.copy_rounded,
                size: 16, color: AppColors.charcoal500),
          ],
        ),
      ),
    );
  }
}

class _InfoNote extends StatelessWidget {
  const _InfoNote({required this.icon, required this.text, this.color});
  final IconData icon;
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? AppColors.charcoal500;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: c),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal600),
          ),
        ),
      ],
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill(this.status);
  final CustomDomainStatus status;

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (status) {
      CustomDomainStatus.active => ('Active', AppColors.success),
      CustomDomainStatus.pending => ('Pending', AppColors.warning),
      CustomDomainStatus.disabled => ('Disabled', AppColors.charcoal400),
      CustomDomainStatus.none ||
      CustomDomainStatus.unknown =>
        ('Not set up', AppColors.charcoal400),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
            fontSize: 11.5, fontWeight: FontWeight.w600, color: color),
      ),
    );
  }
}
