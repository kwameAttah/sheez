import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/sms.dart';
import '../../sms/data/sms_repository.dart';
import 'wallet_top_up_sheet.dart';
import '../../settings/presentation/settings_shell.dart';

/// The tenant's prepaid wallet: balance(s), what each metered service charges,
/// a channel-tagged transaction history, and self-service Paystack top-up.
///
/// In `unified` walletMode (the default) there is a single shared wallet —
/// the same one the SMS page shows; in `separate` mode EMAIL and AI have their
/// own balances and the top-up sheet targets the selected wallet.
class WalletPage extends ConsumerWidget {
  const WalletPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview = ref.watch(walletOverviewProvider);

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: const SettingsBackButton(),
        leadingWidth: SettingsBackButton.width,
        titleSpacing: 4,
        title: const Text('Wallet'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () {
              ref.invalidate(walletOverviewProvider);
              ref.invalidate(walletPageTxnsProvider);
            },
          ),
        ],
      ),
      body: AsyncValueView(
        value: overview,
        onRetry: () => ref.invalidate(walletOverviewProvider),
        data: (data) => _WalletBody(overview: data),
      ),
    );
  }
}

final walletOverviewProvider = FutureProvider.autoDispose<WalletOverview>(
  (ref) => ref.watch(smsRepositoryProvider).walletOverview(),
);

/// Ledger page for one wallet ('' = all rows of the default wallet view).
final walletPageTxnsProvider = FutureProvider.autoDispose
    .family<List<SmsWalletTransaction>, String>((ref, walletKey) async {
  final page = await ref.watch(smsRepositoryProvider).walletTransactions(
        walletKey: walletKey.isEmpty ? null : walletKey,
      );
  return page.items;
});

class _WalletBody extends ConsumerStatefulWidget {
  const _WalletBody({required this.overview});

  final WalletOverview overview;

  @override
  ConsumerState<_WalletBody> createState() => _WalletBodyState();
}

class _WalletBodyState extends ConsumerState<_WalletBody> {
  /// Selected wallet in separate mode (drives the ledger + top-up target).
  String _selectedKey = 'wallet';

  WalletOverviewEntry get _selected =>
      widget.overview.wallets.firstWhere((w) => w.key == _selectedKey,
          orElse: () => widget.overview.wallets.first);

  Future<void> _topUp(BuildContext context) async {
    // Gateway state (enabled/min/test) comes from the SMS config the SMS page
    // already loads; read it on demand so this page needn't hold it.
    final config = await ref.read(smsRepositoryProvider).smsConfig();
    if (!context.mounted) return;
    if (!config.paystackGatewayEnabled) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Online top-up is unavailable — the payment gateway is currently '
              'disabled by the platform.')));
      return;
    }
    final entry = _selected;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => WalletTopUpSheet(
        walletKey: entry.key,
        walletLabel: entry.label,
        minAmount: config.minTopUpAmount,
        testMode: config.paystackGatewayTestMode,
        onDone: () {
          ref.invalidate(walletOverviewProvider);
          ref.invalidate(walletPageTxnsProvider);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final o = widget.overview;
    final txns = ref.watch(
        walletPageTxnsProvider(o.isSeparate ? _selectedKey : ''));

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        // ── Balance hero (per-wallet selector in separate mode) ──
        if (o.isSeparate) ...[
          SegmentedButton<String>(
            segments: [
              for (final w in o.wallets)
                ButtonSegment(value: w.key, label: Text(w.label)),
            ],
            selected: {_selectedKey},
            onSelectionChanged: (s) =>
                setState(() => _selectedKey = s.first),
          ),
          const SizedBox(height: 12),
        ],
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_selected.label.toUpperCase(),
                  style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.6,
                      color: AppColors.charcoal500)),
              const SizedBox(height: 6),
              Text(Formatters.money(_selected.balance),
                  style: AppTypography.display(size: 34)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _MiniStat(
                        label: 'Topped up',
                        value: Formatters.money(_selected.totalTopUps)),
                  ),
                  Expanded(
                    child: _MiniStat(
                        label: 'Spent',
                        value: Formatters.money(_selected.totalSpent)),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () => _topUp(context),
                  icon: const Icon(Icons.add_card_rounded),
                  label: const Text('Top up'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // ── What each service charges ──
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Service prices',
                  style:
                      TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              const Text(
                'What one unit of each service charges the wallet.',
                style:
                    TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
              const SizedBox(height: 10),
              _PriceRow(
                  icon: Icons.sms_outlined,
                  label: 'SMS (per part)',
                  price: o.smsPrice),
              _PriceRow(
                  icon: Icons.chat_outlined,
                  label: 'WhatsApp (per message)',
                  price: o.whatsappPrice),
              _PriceRow(
                  icon: Icons.email_outlined,
                  label: 'Email (per email)',
                  price: o.emailPrice),
              _PriceRow(
                  icon: Icons.auto_awesome_outlined,
                  label: 'AI (per action)',
                  price: o.aiPrice,
                  freeLabel: 'Free'),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // ── Channel-tagged history ──
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Recent transactions',
                  style:
                      TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              txns.when(
                loading: () => const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (e, _) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text('Could not load transactions: $e',
                      style: const TextStyle(color: AppColors.danger)),
                ),
                data: (rows) => rows.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Text('No transactions yet.',
                            style:
                                TextStyle(color: AppColors.charcoal500)),
                      )
                    : Column(
                        children: [
                          for (final t in rows) _TxnRow(txn: t),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(
                fontSize: 11.5, color: AppColors.charcoal500)),
        Text(value,
            style:
                const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
      ],
    );
  }
}

class _PriceRow extends StatelessWidget {
  const _PriceRow({
    required this.icon,
    required this.label,
    required this.price,
    this.freeLabel,
  });

  final IconData icon;
  final String label;
  final double price;
  final String? freeLabel;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(icon, size: 18, color: AppColors.charcoal500),
          const SizedBox(width: 10),
          Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
          Text(
            price > 0 ? Formatters.money(price) : (freeLabel ?? '—'),
            style: AppTypography.mono(size: 13),
          ),
        ],
      ),
    );
  }
}

class _TxnRow extends StatelessWidget {
  const _TxnRow({required this.txn});

  final SmsWalletTransaction txn;

  @override
  Widget build(BuildContext context) {
    final isCredit = txn.type == 'TOP_UP' || txn.type == 'REFUND';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Icon(
            isCredit
                ? Icons.add_circle_outline_rounded
                : Icons.remove_circle_outline_rounded,
            size: 20,
            color: isCredit ? AppColors.success : AppColors.charcoal400,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        txn.description ?? txn.type,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (txn.channel != null) ...[
                      const SizedBox(width: 6),
                      StatusChip(txn.channel!,
                          tone: switch (txn.channel) {
                            'EMAIL' => StatusTone.info,
                            'AI' => StatusTone.brand,
                            'WHATSAPP' => StatusTone.success,
                            _ => StatusTone.neutral,
                          }),
                    ],
                    if (txn.isTest) ...[
                      const SizedBox(width: 6),
                      const StatusChip('TEST', tone: StatusTone.warning),
                    ],
                  ],
                ),
                Text(
                  Formatters.smartDate(txn.createdAt),
                  style: const TextStyle(
                      fontSize: 11.5, color: AppColors.charcoal500),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '${isCredit ? '+' : '−'}${Formatters.money(txn.amount)}',
            style: AppTypography.mono(size: 13).copyWith(
              color: isCredit ? AppColors.success : AppColors.charcoal700,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}
