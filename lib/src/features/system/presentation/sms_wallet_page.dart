import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../models/sms.dart';
import '../../media/data/media_repository.dart';
import '../../sms/data/sms_repository.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';
import 'store_picker_list.dart';

// Per-store data, targeted with a per-request x-acting-tenant header so this
// section browses any store's wallet without touching the global "managing"
// store. Keyed by tenant id.
final _storeWalletProvider =
    FutureProvider.autoDispose.family<SmsWallet, String>(
  (ref, id) => ref.watch(smsRepositoryProvider).wallet(forTenant: id),
);
final _storeSmsConfigProvider =
    FutureProvider.autoDispose.family<SmsConfig, String>(
  (ref, id) => ref.watch(smsRepositoryProvider).smsConfig(forTenant: id),
);

/// SMS wallets — a self-contained master-detail: every store on the platform,
/// select one to see its wallet (balance/usage), top it up, and set its sender
/// ID. Unlike the other store-management pages this does NOT require the global
/// store picker — it targets each store per request.
class SystemSmsWalletPage extends ConsumerStatefulWidget {
  const SystemSmsWalletPage({super.key});

  @override
  ConsumerState<SystemSmsWalletPage> createState() =>
      _SystemSmsWalletPageState();
}

class _SystemSmsWalletPageState extends ConsumerState<SystemSmsWalletPage> {
  SystemTenant? _selected;

  @override
  Widget build(BuildContext context) {
    final stats = ref.watch(systemStatsProvider).valueOrNull;
    return ConsolePage(
      title: 'SMS wallets',
      subtitle: _selected == null
          ? 'Pick a store to see its wallet, top it up, and set its sender ID.'
          : 'Balance, usage, top-up and sender ID for the selected store.',
      child: _selected == null
          ? Column(
              children: [
                if (stats != null)
                  ConsoleStatRow([
                    ConsoleStat(
                        label: 'Total balance',
                        value: Formatters.money(stats.smsBalance),
                        accent: AppColors.brand600),
                    ConsoleStat(
                        label: 'Spent',
                        value: Formatters.money(stats.smsSpent)),
                    ConsoleStat(
                        label: 'Messages sent',
                        value: '${stats.smsMessages}',
                        accent: AppColors.info),
                    ConsoleStat(
                        label: 'Funded stores',
                        value: '${stats.fundedStores}/${stats.storeCount}',
                        accent: AppColors.success),
                  ]),
                Expanded(
                  child: ConsoleStoreList(
                    onSelect: (t) => setState(() => _selected = t),
                    subtitle: (t) =>
                        'Balance ${Formatters.money(t.smsWalletBalance)} · '
                        '${t.smsMessages} sent',
                  ),
                ),
              ],
            )
          : _WalletDetail(
              store: _selected!,
              onBack: () => setState(() => _selected = null),
            ),
    );
  }
}

// ─────────────────────────── detail ───────────────────────────

class _WalletDetail extends ConsumerWidget {
  const _WalletDetail({required this.store, required this.onBack});
  final SystemTenant store;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wallet = ref.watch(_storeWalletProvider(store.id));
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
      children: [
        // Back + which store
        Row(
          children: [
            TextButton.icon(
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: const Text('All stores'),
              style: TextButton.styleFrom(
                  foregroundColor: AppColors.charcoal600,
                  padding: const EdgeInsets.symmetric(horizontal: 8)),
            ),
            const Spacer(),
            IconButton(
              tooltip: 'Refresh',
              icon: const Icon(Icons.refresh_rounded, size: 20),
              onPressed: () => ref.invalidate(_storeWalletProvider(store.id)),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(store.name, style: AppTypography.display(size: 22)),
        Text('${store.slug} · ${store.ownerEmail}',
            style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal500)),
        const SizedBox(height: 16),

        // Balance + usage
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('SMS wallet balance',
                  style:
                      TextStyle(fontSize: 12.5, color: AppColors.charcoal500)),
              const SizedBox(height: 4),
              wallet.when(
                data: (w) => Text(Formatters.money(w.balance),
                    style: AppTypography.display(size: 28)),
                loading: () =>
                    Text('…', style: AppTypography.display(size: 28)),
                error: (_, __) =>
                    Text('—', style: AppTypography.display(size: 28)),
              ),
              wallet.maybeWhen(
                data: (w) => Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Row(
                    children: [
                      Expanded(
                          child: _stat('Topped up',
                              Formatters.money(w.totalTopUps))),
                      Expanded(
                          child:
                              _stat('Spent', Formatters.money(w.totalSpent))),
                      Expanded(
                          child:
                              _stat('Messages sent', '${w.totalMessages}')),
                    ],
                  ),
                ),
                orElse: () => const SizedBox.shrink(),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        _SenderCard(store: store),
        const SizedBox(height: 20),
        _TopUpCard(store: store),
      ],
    );
  }

  Widget _stat(String label, String value) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style:
                  const TextStyle(fontSize: 11.5, color: AppColors.charcoal500)),
          const SizedBox(height: 2),
          Text(value,
              style:
                  const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        ],
      );
}

// ─────────────────────────── sender ID ───────────────────────────

class _SenderCard extends ConsumerStatefulWidget {
  const _SenderCard({required this.store});
  final SystemTenant store;

  @override
  ConsumerState<_SenderCard> createState() => _SenderCardState();
}

class _SenderCardState extends ConsumerState<_SenderCard> {
  final _sender = TextEditingController();
  bool _seeded = false;
  bool? _enabledOverride;
  bool _saving = false;

  @override
  void dispose() {
    _sender.dispose();
    super.dispose();
  }

  void _snack(String m, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(m),
        backgroundColor: danger ? AppColors.danger : null));
  }

  Future<void> _save(SmsConfig current) async {
    final sender = _sender.text.trim();
    final enabled = _enabledOverride ?? current.tenantSmsEnabled;
    setState(() => _saving = true);
    try {
      await ref.read(smsRepositoryProvider).updateSmsConfig(
            isEnabled: enabled,
            // Empty clears back to the platform default sender.
            hubtelSenderId: sender != (current.tenantSenderId ?? '') ? sender : null,
            forTenant: widget.store.id,
          );
      ref.invalidate(_storeSmsConfigProvider(widget.store.id));
      setState(() => _enabledOverride = null);
      _snack('SMS sending saved');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(_storeSmsConfigProvider(widget.store.id));
    config.whenData((c) {
      if (!_seeded) {
        _seeded = true;
        _sender.text = c.tenantSenderId ?? '';
      }
    });
    final current = config.valueOrNull;
    final enabled = _enabledOverride ?? (current?.tenantSmsEnabled ?? false);

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('SMS sending',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text(
            'Whether this store can send SMS, and the name recipients see as '
            'the sender. Shop owners cannot change either.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 12),
          config.when(
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (e, _) => Text('Could not load: $e',
                style: const TextStyle(color: AppColors.danger)),
            data: (c) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: enabled,
                  activeThumbColor: AppColors.brand500,
                  title: const Text('Enable SMS for this store',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: const Text(
                    'Campaigns and order alerts only send when this is on.',
                    style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
                  ),
                  onChanged: (v) => setState(() => _enabledOverride = v),
                ),
                const SizedBox(height: 8),
                const Text('Sender ID (max 11 characters)',
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.charcoal700)),
                const SizedBox(height: 6),
                TextField(
                  controller: _sender,
                  maxLength: 11,
                  style: AppTypography.mono(size: 13),
                  decoration: InputDecoration(
                    isDense: true,
                    counterText: '',
                    hintText: 'Blank = platform default',
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                ),
                const SizedBox(height: 2),
                const Text(
                  'Must be approved on the SMS gateway. An unapproved sender is '
                  'accepted by the provider and never delivered — the wallet '
                  'still pays.',
                  style: TextStyle(fontSize: 11.5, color: AppColors.charcoal400),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: _saving ? null : () => _save(c),
                    child: Text(_saving ? 'Saving…' : 'Save'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────── manual top-up ───────────────────────────

class _TopUpCard extends ConsumerStatefulWidget {
  const _TopUpCard({required this.store});
  final SystemTenant store;

  @override
  ConsumerState<_TopUpCard> createState() => _TopUpCardState();
}

class _TopUpCardState extends ConsumerState<_TopUpCard> {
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

  void _snack(String m, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(m),
        backgroundColor: danger ? AppColors.danger : null));
  }

  Future<void> _attachProof() async {
    try {
      final file = await ImagePicker().pickImage(
          source: ImageSource.gallery, imageQuality: 70, maxWidth: 1600);
      if (file == null) return;
      setState(() => _uploading = true);
      final bytes = await file.readAsBytes();
      final media = await ref.read(mediaRepositoryProvider).upload(
            bytes,
            file.name,
            folder: 'sms-topup-proofs',
            forTenant: widget.store.id,
          );
      if (mounted) {
        setState(() {
          _proofUrl = media.url;
          _proofName = file.name;
        });
      }
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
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
            forTenant: widget.store.id,
          );
      _amount.clear();
      _note.clear();
      setState(() {
        _proofUrl = null;
        _proofName = null;
      });
      ref.invalidate(_storeWalletProvider(widget.store.id));
      _snack('Wallet topped up by ${Formatters.money(amount)}.');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Manual top-up',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text(
            'Credit this store’s wallet for a payment made outside the app '
            '(bank transfer, mobile money, cash). No Paystack — attach the '
            'proof of payment or a note so the credit is auditable.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 14),
          const Text('Amount (GHS)',
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.charcoal700)),
          const SizedBox(height: 6),
          TextField(
            controller: _amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              isDense: true,
              hintText: 'e.g. 50',
              prefixText: '₵ ',
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
          const SizedBox(height: 14),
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
              hintText: 'Reference, who paid, etc.',
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _uploading ? null : _attachProof,
                icon: _uploading
                    ? const SizedBox(
                        height: 16,
                        width: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.attach_file_rounded, size: 18),
                label: Text(_proofName == null ? 'Attach proof' : 'Replace proof'),
              ),
              if (_proofName != null) ...[
                const SizedBox(width: 10),
                const Icon(Icons.check_circle_rounded,
                    size: 16, color: AppColors.success),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(_proofName!,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.charcoal500)),
                ),
              ],
            ],
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _submitting ? null : _submit,
              icon: _submitting
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.add_card_rounded, size: 18),
              label: const Text('Credit wallet'),
            ),
          ),
        ],
      ),
    );
  }
}
