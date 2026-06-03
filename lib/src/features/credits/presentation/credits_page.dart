import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../models/credit.dart';
import '../data/credits_repository.dart';

class CreditsPage extends ConsumerWidget {
  const CreditsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wallet = ref.watch(creditWalletProvider);
    final txns = ref.watch(creditTransactionsProvider);
    final packages = ref.watch(creditPackagesProvider);

    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(creditWalletProvider);
        ref.invalidate(creditTransactionsProvider);
        await ref.read(creditWalletProvider.future);
      },
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('Credits', style: AppTypography.display(size: 26)),
          const SizedBox(height: 16),
          AsyncValueView<CreditWallet>(
            value: wallet,
            onRetry: () => ref.invalidate(creditWalletProvider),
            loading: const SizedBox(height: 120, child: SkeletonLines(lines: 2)),
            data: (w) => Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [AppColors.brand500, AppColors.brand700],
                ),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Available credits',
                      style: TextStyle(color: Colors.white70)),
                  const SizedBox(height: 4),
                  Text(Formatters.number(w.balance),
                      style: AppTypography.display(size: 36, color: Colors.white)),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _miniStat('Purchased',
                            Formatters.number(w.totalPurchased)),
                      ),
                      Expanded(
                        child:
                            _miniStat('Used', Formatters.number(w.totalUsed)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),
          packages.maybeWhen(
            data: (list) => list.isEmpty
                ? const SizedBox.shrink()
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Top-up packages',
                          style: AppTypography.display(size: 18)),
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 120,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: list.length,
                          separatorBuilder: (_, __) => const SizedBox(width: 12),
                          itemBuilder: (_, i) => _PackageCard(pkg: list[i]),
                        ),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Tap a package in the web app to pay via Paystack.',
                        style:
                            TextStyle(fontSize: 12, color: AppColors.charcoal400),
                      ),
                    ],
                  ),
            orElse: () => const SizedBox.shrink(),
          ),
          const SizedBox(height: 24),
          Text('Recent activity', style: AppTypography.display(size: 18)),
          const SizedBox(height: 10),
          AsyncValueView<Paginated<CreditTransaction>>(
            value: txns,
            onRetry: () => ref.invalidate(creditTransactionsProvider),
            isEmpty: (d) => d.items.isEmpty,
            empty: const EmptyState(
              title: 'No activity',
              message: 'Credit purchases and usage appear here.',
              icon: Icons.toll_outlined,
            ),
            data: (page) => Column(
              children: [
                for (final t in page.items) _TxnTile(txn: t),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniStat(String label, String value) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value,
              style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                  fontSize: 16)),
          Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ],
      );
}

class _PackageCard extends StatelessWidget {
  const _PackageCard({required this.pkg});
  final CreditPackage pkg;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 150,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.cream200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(pkg.name, style: const TextStyle(fontWeight: FontWeight.w600)),
          Text('${Formatters.number(pkg.credits)} credits',
              style: AppTypography.display(size: 18)),
          MoneyText(pkg.price, size: 14, color: AppColors.brand600),
        ],
      ),
    );
  }
}

class _TxnTile extends StatelessWidget {
  const _TxnTile({required this.txn});
  final CreditTransaction txn;

  @override
  Widget build(BuildContext context) {
    final isCredit = txn.amount >= 0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(txn.description ?? txn.type,
                    style: const TextStyle(fontWeight: FontWeight.w500)),
                Text(Formatters.smartDate(txn.createdAt),
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal500)),
              ],
            ),
          ),
          Text(
            '${isCredit ? '+' : ''}${Formatters.number(txn.amount)}',
            style: AppTypography.mono(
                size: 14,
                weight: FontWeight.w700,
                color: isCredit ? AppColors.sage600 : AppColors.danger),
          ),
        ],
      ),
    );
  }
}
