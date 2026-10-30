import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../data/publiclinks_repository.dart';
import 'storefront_design_card.dart';
import 'storefront_options_card.dart';
import 'storefront_qr_card.dart';

class PublicLinksPage extends ConsumerWidget {
  const PublicLinksPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dash = ref.watch(publicLinkDashboardProvider);
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(publicLinkDashboardProvider);
        await ref.read(publicLinkDashboardProvider.future);
      },
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('Online store', style: AppTypography.display(size: 26)),
          const Text('Your public QR ordering link and its analytics',
              style: TextStyle(color: AppColors.charcoal500)),
          const SizedBox(height: 20),
          const StorefrontQrCard(),
          const SizedBox(height: 16),
          const StorefrontOptionsCard(),
          const SizedBox(height: 16),
          const StorefrontDesignCard(),
          const SizedBox(height: 24),
          Text('Performance', style: AppTypography.display(size: 18)),
          const SizedBox(height: 12),
          AsyncValueView<PublicLinkDashboard>(
            value: dash,
            onRetry: () => ref.invalidate(publicLinkDashboardProvider),
            data: (d) => Column(
              children: [
                Row(children: [
                  _stat('Visits', Formatters.number(d.totalVisits),
                      AppColors.brand600),
                  const SizedBox(width: 10),
                  _stat('Unique', Formatters.number(d.uniqueVisitors),
                      AppColors.sage600),
                ]),
                const SizedBox(height: 10),
                Row(children: [
                  _stat('Orders', Formatters.number(d.totalOrders),
                      AppColors.info),
                  const SizedBox(width: 10),
                  _stat('Conversion',
                      '${d.conversionRate.toStringAsFixed(1)}%',
                      AppColors.brand500),
                ]),
                const SizedBox(height: 16),
                if (d.funnel.isNotEmpty)
                  _ListCard(
                      title: 'Funnel',
                      rows: [
                        for (final f in d.funnel)
                          (f.stage, Formatters.number(f.count))
                      ]),
                if (d.devices.isNotEmpty)
                  _ListCard(
                      title: 'Devices',
                      rows: [
                        for (final x in d.devices)
                          (x.label, Formatters.number(x.count))
                      ]),
                if (d.referrers.isNotEmpty)
                  _ListCard(
                      title: 'Top referrers',
                      rows: [
                        for (final x in d.referrers)
                          (x.label.isEmpty ? 'Direct' : x.label,
                              Formatters.number(x.count))
                      ]),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _stat(String label, String value, Color color) => Expanded(
        child: AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(value, style: AppTypography.display(size: 22, color: color)),
              Text(label,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500)),
            ],
          ),
        ),
      );
}

class _ListCard extends StatelessWidget {
  const _ListCard({required this.title, required this.rows});
  final String title;
  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: AppTypography.display(size: 16)),
            const SizedBox(height: 8),
            for (final r in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(child: Text(r.$1)),
                    Text(r.$2,
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
