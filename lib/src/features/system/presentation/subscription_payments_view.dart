import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../application/acting_tenant_controller.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';

/// Console → Subscription → Payments: every subscription payment across every
/// store, in one ledger. Each row is the money, the store, how it was paid and
/// the proof attached; tapping one opens everything else — the subscription it
/// extended, where that store stands today, the evidence, a staff note, and
/// "Check with Paystack" for what the gateway itself says.
///
/// Platform-wide by design: this never follows the acting store. Opening a
/// store's subscription editor FROM here starts a CONSOLE session for it, the
/// same way the Stores tab does.
class SubscriptionPaymentsView extends ConsumerStatefulWidget {
  const SubscriptionPaymentsView({super.key});

  @override
  ConsumerState<SubscriptionPaymentsView> createState() =>
      _SubscriptionPaymentsViewState();
}

class _SubscriptionPaymentsViewState
    extends ConsumerState<SubscriptionPaymentsView> {
  final _search = TextEditingController();
  Timer? _debounce;
  String _query = '';
  String _tenantId = '';
  String _status = '';
  String _provider = '';
  bool _includeTest = false;

  SubscriptionPaymentsFilter get _filter => (
        tenantId: _tenantId,
        status: _status,
        provider: _provider,
        search: _query,
        includeTest: _includeTest,
      );

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onSearch(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) setState(() => _query = v.trim());
    });
  }

  void _refresh() => ref.invalidate(subscriptionPaymentsProvider(_filter));

  Future<void> _openDetail(String paymentId) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PaymentDetailSheet(paymentId: paymentId),
    );
    if (mounted) _refresh();
  }

  Future<void> _record() async {
    final recorded = await showModalBottomSheet<SubscriptionPaymentRecord>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const RecordPaymentSheet(),
    );
    if (!mounted) return;
    _refresh();
    if (recorded != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            'Recorded ${Formatters.money(recorded.amount)} for ${recorded.tenantName} — '
            'their subscription now runs to '
            '${recorded.periodEnd != null ? Formatters.date(recorded.periodEnd!) : 'the new date'}.'),
        action: SnackBarAction(
            label: 'Add proof', onPressed: () => _openDetail(recorded.id)),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(subscriptionPaymentsProvider(_filter));
    final page = async.valueOrNull;

    return Column(
      children: [
        if (page != null)
          ConsoleStatRow([
            ConsoleStat(
                label: 'Collected',
                value: Formatters.money(page.totals.amountCollected),
                accent: AppColors.success),
            ConsoleStat(
                label: 'This month',
                value: Formatters.money(page.totals.amountThisMonth),
                accent: AppColors.brand600),
            ConsoleStat(
                label: 'Payments',
                value: '${page.totals.successCount}'
                    '${page.totals.pendingCount > 0 ? ' · ${page.totals.pendingCount} pending' : ''}',
                accent: AppColors.info),
            ConsoleStat(
                label: 'With proof attached',
                value: '${page.totals.withEvidence}',
                accent: page.totals.manualCount > page.totals.withEvidence
                    ? AppColors.warning
                    : AppColors.charcoal500),
          ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 8),
          child: _Filters(
            search: _search,
            onSearch: _onSearch,
            stores: page?.stores ?? const [],
            tenantId: _tenantId,
            status: _status,
            provider: _provider,
            includeTest: _includeTest,
            onTenant: (v) => setState(() => _tenantId = v),
            onStatus: (v) => setState(() => _status = v),
            onProvider: (v) => setState(() => _provider = v),
            onIncludeTest: (v) => setState(() => _includeTest = v),
            onRefresh: _refresh,
            onRecord: _record,
          ),
        ),
        Expanded(
          child: AsyncValueView<SubscriptionPaymentsPage>(
            value: async,
            onRetry: _refresh,
            isEmpty: (p) => p.rows.isEmpty,
            empty: Padding(
              padding: const EdgeInsets.all(28),
              child: Center(
                child: Text(
                  _query.isNotEmpty ||
                          _tenantId.isNotEmpty ||
                          _status.isNotEmpty ||
                          _provider.isNotEmpty
                      ? 'No payments match these filters.'
                      : 'No subscription payments yet. Stores pay from their '
                          'Subscription page or the renewal link; offline '
                          'payments are recorded here.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 13.5, color: AppColors.charcoal500),
                ),
              ),
            ),
            data: (p) => ListView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
              children: [
                for (final r in p.rows)
                  _PaymentRow(record: r, onTap: () => _openDetail(r.id)),
                if (p.truncated)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Text(
                      'Showing the newest 200. Narrow the filters to see older '
                      'payments.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 12, color: AppColors.charcoal500),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// ─── Filters ─────────────────────────────────────────────────────────────────

class _Filters extends StatelessWidget {
  const _Filters({
    required this.search,
    required this.onSearch,
    required this.stores,
    required this.tenantId,
    required this.status,
    required this.provider,
    required this.includeTest,
    required this.onTenant,
    required this.onStatus,
    required this.onProvider,
    required this.onIncludeTest,
    required this.onRefresh,
    required this.onRecord,
  });

  final TextEditingController search;
  final ValueChanged<String> onSearch;
  final List<({String id, String name})> stores;
  final String tenantId;
  final String status;
  final String provider;
  final bool includeTest;
  final ValueChanged<String> onTenant;
  final ValueChanged<String> onStatus;
  final ValueChanged<String> onProvider;
  final ValueChanged<bool> onIncludeTest;
  final VoidCallback onRefresh;
  final VoidCallback onRecord;

  @override
  Widget build(BuildContext context) {
    // A store that vanished from the options (filters changed) must not leave
    // the dropdown pointing at a value it does not have.
    final storeValue = stores.any((s) => s.id == tenantId) ? tenantId : '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: search,
                onChanged: onSearch,
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded, size: 18),
                  hintText: 'Store, reference, payer, note…',
                  border: const OutlineInputBorder(),
                  suffixIcon: search.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close_rounded, size: 16),
                          onPressed: () {
                            search.clear();
                            onSearch('');
                          },
                        ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: 'Refresh',
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh_rounded, size: 20),
            ),
            FilledButton.icon(
              onPressed: onRecord,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Record offline payment'),
              style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 220,
              child: InputDecorator(
                decoration: const InputDecoration(
                    isDense: true,
                    border: OutlineInputBorder(),
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 10, vertical: 6)),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    isDense: true,
                    value: storeValue,
                    items: [
                      const DropdownMenuItem(
                          value: '', child: Text('All stores')),
                      for (final s in stores)
                        DropdownMenuItem(
                            value: s.id,
                            child: Text(s.name,
                                overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) => onTenant(v ?? ''),
                  ),
                ),
              ),
            ),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: '', label: Text('All')),
                ButtonSegment(value: 'SUCCESS', label: Text('Paid')),
                ButtonSegment(value: 'PENDING', label: Text('Pending')),
                ButtonSegment(value: 'FAILED', label: Text('Failed')),
              ],
              selected: {status},
              showSelectedIcon: false,
              onSelectionChanged: (v) => onStatus(v.first),
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
            ),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: '', label: Text('Any source')),
                ButtonSegment(value: 'PAYSTACK', label: Text('Paystack')),
                ButtonSegment(value: 'MANUAL', label: Text('Offline')),
              ],
              selected: {provider},
              showSelectedIcon: false,
              onSelectionChanged: (v) => onProvider(v.first),
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
            ),
            FilterChip(
              label: const Text('Include test payments'),
              selected: includeTest,
              onSelected: onIncludeTest,
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ],
    );
  }
}

// ─── Row ─────────────────────────────────────────────────────────────────────

StatusTone _statusTone(String status) => switch (status) {
      'SUCCESS' => StatusTone.success,
      'PENDING' => StatusTone.warning,
      'FAILED' => StatusTone.danger,
      _ => StatusTone.neutral,
    };

String _statusLabel(String status) => switch (status) {
      'SUCCESS' => 'Paid',
      'PENDING' => 'Pending',
      'FAILED' => 'Failed',
      _ => status,
    };

class _PaymentRow extends StatelessWidget {
  const _PaymentRow({required this.record, required this.onTap});
  final SubscriptionPaymentRecord record;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final r = record;
    final when = r.moneyDate;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AppCard(
        onTap: onTap,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: r.isManual ? AppColors.cream100 : AppColors.brand50,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                r.isManual
                    ? Icons.receipt_long_outlined
                    : Icons.credit_card_outlined,
                size: 19,
                color: r.isManual ? AppColors.charcoal600 : AppColors.brand600,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(r.tenantName,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 14, fontWeight: FontWeight.w600)),
                      ),
                      if (r.branchName != null) ...[
                        const SizedBox(width: 6),
                        Text('· ${r.branchName}',
                            style: const TextStyle(
                                fontSize: 12.5,
                                color: AppColors.charcoal500)),
                      ],
                      if (r.isTest) ...[
                        const SizedBox(width: 6),
                        const StatusChip('TEST', tone: StatusTone.brand),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    [
                      if (when != null) Formatters.dateTime(when),
                      r.channelLabel,
                      '${r.termMonths} month${r.termMonths == 1 ? '' : 's'}',
                      if (r.periodEnd != null)
                        'to ${Formatters.date(r.periodEnd!)}',
                    ].join(' · '),
                    style: const TextStyle(
                        fontSize: 11.5, color: AppColors.charcoal500),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(Formatters.money(r.amount),
                    style: AppTypography.display(size: 15)),
                const SizedBox(height: 4),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (r.evidence.isNotEmpty) ...[
                      Tooltip(
                        message:
                            '${r.evidence.length} proof file${r.evidence.length == 1 ? '' : 's'} attached',
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.attach_file_rounded,
                                size: 14, color: AppColors.charcoal500),
                            Text('${r.evidence.length}',
                                style: const TextStyle(
                                    fontSize: 11.5,
                                    color: AppColors.charcoal500)),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                    ] else if (r.isManual && r.isSuccess) ...[
                      const Tooltip(
                        message: 'Offline payment with no proof attached',
                        child: Icon(Icons.warning_amber_rounded,
                            size: 15, color: AppColors.warning),
                      ),
                      const SizedBox(width: 6),
                    ],
                    StatusChip(_statusLabel(r.status),
                        tone: _statusTone(r.status)),
                  ],
                ),
              ],
            ),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right_rounded,
                color: AppColors.charcoal400),
          ],
        ),
      ),
    );
  }
}

// ─── Detail sheet ────────────────────────────────────────────────────────────

/// Everything about one payment, with the edits that belong to platform staff:
/// proof files, a note, and "Check with Paystack". Re-reads the payment after
/// every change so the sheet shows what was saved, not what was hoped.
class PaymentDetailSheet extends ConsumerStatefulWidget {
  const PaymentDetailSheet({super.key, required this.paymentId});
  final String paymentId;

  @override
  ConsumerState<PaymentDetailSheet> createState() => _PaymentDetailSheetState();
}

class _PaymentDetailSheetState extends ConsumerState<PaymentDetailSheet> {
  final _note = TextEditingController();
  bool _noteSeeded = false;
  bool _savingNote = false;
  bool _checking = false;
  bool _opening = false;
  bool _downloadingReceipt = false;
  int _uploading = 0;
  String? _gatewayMessage;
  String? _receiptMessage;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _snack(String message, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message),
        backgroundColor: danger ? AppColors.danger : null));
  }

  void _reload() => ref.invalidate(subscriptionPaymentProvider(widget.paymentId));

  Future<void> _saveNote(SubscriptionPaymentRecord r) async {
    setState(() => _savingNote = true);
    try {
      await ref
          .read(systemRepositoryProvider)
          .setSubscriptionPaymentNote(r.id, _note.text.trim().isEmpty ? null : _note.text.trim());
      _reload();
      _snack('Note saved');
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } catch (e) {
      _snack('Could not save the note: $e', danger: true);
    } finally {
      if (mounted) setState(() => _savingNote = false);
    }
  }

  Future<void> _addEvidence(SubscriptionPaymentRecord r) async {
    final room = kMaxPaymentEvidence - r.evidence.length;
    if (room <= 0) {
      _snack('A payment can carry at most $kMaxPaymentEvidence files');
      return;
    }
    FilePickerResult? picked;
    try {
      picked = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        withData: true,
        type: FileType.custom,
        allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp', 'gif', 'heic', 'pdf'],
      );
    } catch (e) {
      _snack('Could not open the file picker: $e', danger: true);
      return;
    }
    if (picked == null || picked.files.isEmpty) return;
    final take = picked.files.take(room).toList();
    if (picked.files.length > room) {
      _snack('Only $room more ${room == 1 ? 'file fits' : 'files fit'} — the rest were skipped');
    }
    setState(() => _uploading += take.length);
    final repo = ref.read(systemRepositoryProvider);
    for (final f in take) {
      final bytes = f.bytes;
      if (bytes == null) {
        if (mounted) setState(() => _uploading--);
        continue;
      }
      try {
        await repo.uploadSubscriptionPaymentEvidence(r.id, bytes, f.name,
            mimeType: _mimeFor(f.extension));
      } on ApiException catch (e) {
        _snack('${f.name}: ${e.detailedMessage}', danger: true);
      } catch (e) {
        _snack('${f.name}: $e', danger: true);
      } finally {
        if (mounted) setState(() => _uploading--);
      }
    }
    _reload();
  }

  Future<void> _removeEvidence(
      SubscriptionPaymentRecord r, PaymentEvidence e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove this file?'),
        content: Text('${e.name} will be deleted from the payment record. '
            'This cannot be undone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
              child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref
          .read(systemRepositoryProvider)
          .removeSubscriptionPaymentEvidence(r.id, e.id);
      _reload();
    } on ApiException catch (err) {
      _snack(err.detailedMessage, danger: true);
    } catch (err) {
      _snack('Could not remove the file: $err', danger: true);
    }
  }

  Future<void> _checkGateway(SubscriptionPaymentRecord r) async {
    setState(() {
      _checking = true;
      _gatewayMessage = null;
    });
    try {
      final res = await ref
          .read(systemRepositoryProvider)
          .checkSubscriptionPaymentGateway(r.id);
      _reload();
      if (mounted) {
        setState(() => _gatewayMessage = res.applied
            ? 'Paystack confirms this payment — it has now been applied and '
                'the subscription extended.'
            : 'Paystack says: ${res.gatewayStatus ?? 'no verdict'}'
                '${res.payment.gateway?.channel != null ? ' · paid by ${paymentChannelLabel(res.payment.gateway!.channel)}' : ''}.');
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _gatewayMessage = e.detailedMessage);
    } catch (e) {
      if (mounted) setState(() => _gatewayMessage = 'Could not reach Paystack: $e');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  /// Open the store's Subscription editor: start a CONSOLE session for it
  /// (what tapping the store on the Stores tab does) and close this sheet —
  /// the page underneath swaps to the editor when the acting store is set.
  /// Download the hirobase-branded PDF receipt for a paid payment.
  ///
  /// Handed over with `Share.shareXFiles`, the same route the customer-import
  /// template takes — the path that is known to work on this web console.
  /// Downloading is NOT sending: it never stamps `receiptSentAt`, so the card
  /// keeps telling the truth about whether the customer was emailed.
  Future<void> _downloadReceipt(SubscriptionPaymentRecord r) async {
    setState(() {
      _downloadingReceipt = true;
      _receiptMessage = null;
    });
    try {
      final bytes = await ref
          .read(systemRepositoryProvider)
          .subscriptionPaymentReceipt(r.id);
      final name =
          '${r.receiptNumber.isEmpty ? 'receipt' : r.receiptNumber}.pdf';
      await Share.shareXFiles(
        [XFile.fromData(bytes, name: name, mimeType: 'application/pdf')],
        fileNameOverrides: [name],
      );
    } on ApiException catch (e) {
      if (mounted) setState(() => _receiptMessage = e.detailedMessage);
    } catch (e) {
      if (mounted) {
        setState(() => _receiptMessage = 'Could not build the receipt: $e');
      }
    } finally {
      if (mounted) setState(() => _downloadingReceipt = false);
    }
  }

  Future<void> _openSubscription(SubscriptionPaymentRecord r) async {
    setState(() => _opening = true);
    try {
      final repo = ref.read(systemRepositoryProvider);
      var found = (await repo.tenants(search: r.tenantName, limit: 50))
          .tenants
          .where((t) => t.id == r.tenantId)
          .firstOrNull;
      found ??= (await repo.tenants(limit: 100))
          .tenants
          .where((t) => t.id == r.tenantId)
          .firstOrNull;
      if (found == null) {
        _snack('Could not find that store in the directory', danger: true);
        return;
      }
      await ref
          .read(actingTenantControllerProvider.notifier)
          .start(found, mode: 'CONSOLE');
      if (mounted) Navigator.of(context).pop();
    } on ApiException catch (e) {
      _snack(e.detailedMessage, danger: true);
    } catch (e) {
      _snack('Could not open the store: $e', danger: true);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _copy(String text, String what) async {
    await Clipboard.setData(ClipboardData(text: text));
    _snack('$what copied');
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(subscriptionPaymentProvider(widget.paymentId));
    return _SheetFrame(
      title: 'Payment',
      child: AsyncValueView<SubscriptionPaymentRecord>(
        value: async,
        onRetry: _reload,
        data: (r) {
          if (!_noteSeeded) {
            _noteSeeded = true;
            _note.text = r.staffNote ?? '';
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
            children: [
              _header(r),
              const SizedBox(height: 14),
              _detailsCard(r),
              if (r.isSuccess) ...[
                const SizedBox(height: 12),
                _receiptCard(r),
              ],
              const SizedBox(height: 12),
              _subscriptionCard(r),
              const SizedBox(height: 12),
              _evidenceCard(r),
              const SizedBox(height: 12),
              _noteCard(r),
              if (!r.isManual) ...[
                const SizedBox(height: 12),
                _gatewayCard(r),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _header(SubscriptionPaymentRecord r) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(Formatters.money(r.amount),
                  style: AppTypography.display(size: 26)),
              const SizedBox(height: 2),
              Text(
                '${r.tenantName}${r.branchName != null ? ' · ${r.branchName}' : ''}',
                style: const TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w600),
              ),
              Text(r.description,
                  style: const TextStyle(
                      fontSize: 12.5, color: AppColors.charcoal500)),
            ],
          ),
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            if (r.isTest) const StatusChip('TEST', tone: StatusTone.brand),
            StatusChip(r.isManual ? 'Offline' : 'Paystack',
                tone: r.isManual ? StatusTone.neutral : StatusTone.info),
            StatusChip(_statusLabel(r.status), tone: _statusTone(r.status)),
          ],
        ),
      ],
    );
  }

  /// Only rendered for a PAID payment — a receipt is proof money arrived, so
  /// a pending row gets no control at all rather than one that refuses.
  Widget _receiptCard(SubscriptionPaymentRecord r) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Receipt', style: AppTypography.display(size: 15)),
          const SizedBox(height: 4),
          Text(
            r.receiptSentAt != null
                ? 'Emailed${r.payerEmail != null ? ' to ${r.payerEmail}' : ''} '
                    'on ${Formatters.dateTime(r.receiptSentAt!)}.'
                : 'No receipt has been emailed for this payment. Downloading a '
                    'copy does not send one.',
            style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 8),
          _kv('Receipt number',
              r.receiptNumber.isEmpty ? '—' : r.receiptNumber),
          const SizedBox(height: 10),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed:
                    _downloadingReceipt ? null : () => _downloadReceipt(r),
                icon: _downloadingReceipt
                    ? const SizedBox(
                        height: 13,
                        width: 13,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.picture_as_pdf_outlined, size: 16),
                label: const Text('Download PDF'),
                style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact),
              ),
              const SizedBox(width: 10),
              if (_receiptMessage != null)
                Expanded(
                  child: Text(_receiptMessage!,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.charcoal600)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _detailsCard(SubscriptionPaymentRecord r) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Details', style: AppTypography.display(size: 15)),
          const SizedBox(height: 8),
          _kv('Payment method', r.channelLabel),
          _kv('Reference', r.reference,
              trailing: IconButton(
                tooltip: 'Copy reference',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.copy_rounded, size: 15),
                onPressed: () => _copy(r.reference, 'Reference'),
              )),
          _kv('Paid on',
              r.paidAt != null ? Formatters.dateTime(r.paidAt!) : '—'),
          _kv('Started',
              r.createdAt != null ? Formatters.dateTime(r.createdAt!) : '—'),
          _kv('Term bought',
              '${r.termMonths} month${r.termMonths == 1 ? '' : 's'}'),
          _kv(
              'Period covered',
              r.periodStart != null && r.periodEnd != null
                  ? '${Formatters.date(r.periodStart!)} → ${Formatters.date(r.periodEnd!)}'
                  : r.periodEnd != null
                      ? 'to ${Formatters.date(r.periodEnd!)}'
                      : 'Not applied'),
          _kv('Payer',
              [
                if (r.payerName != null) r.payerName!,
                if (r.payerEmail != null) r.payerEmail!,
              ].join(' · ').ifEmpty('—')),
          if (r.isManual)
            _kv('Recorded by', r.recordedByEmail ?? r.recordedById ?? '—'),
          _kv(
              'Receipt emailed',
              r.receiptSentAt != null
                  ? Formatters.dateTime(r.receiptSentAt!)
                  : 'No'),
          _kv('Store', '${r.tenantName}${r.tenantSlug != null ? ' (${r.tenantSlug})' : ''}'),
          if (r.billingMode == 'PER_BRANCH')
            _kv('Branch', r.branchName ?? r.branchId),
        ],
      ),
    );
  }

  Widget _subscriptionCard(SubscriptionPaymentRecord r) {
    final s = r.subscription;
    final tone = switch (s.stateLabel) {
      'Blocked' => StatusTone.danger,
      'In grace' => StatusTone.warning,
      'Renewal due' => StatusTone.warning,
      'Active' => StatusTone.success,
      _ => StatusTone.neutral,
    };
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('Subscription', style: AppTypography.display(size: 15)),
              const Spacer(),
              StatusChip(s.stateLabel, tone: tone),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            r.isSuccess
                ? 'The line this payment extended, and where the store stands today.'
                : 'This payment has not extended anything yet. The store\'s '
                    'line as it stands today:',
            style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 8),
          _kv('Plan', s.planName ?? '—'),
          _kv('Subscription status',
              s.found ? (s.status ?? '—') : 'No subscription record'),
          _kv(
              'Current period',
              s.currentPeriodStart != null && s.currentPeriodEnd != null
                  ? '${Formatters.date(s.currentPeriodStart!)} → ${Formatters.date(s.currentPeriodEnd!)}'
                  : '—'),
          _kv('Entitlement', s.mode == 'TRIAL' ? 'Trial' : s.mode == 'SUBSCRIPTION' ? 'Subscribed' : 'Not configured'),
          _kv(
              'Expires',
              s.expiresAt != null
                  ? '${Formatters.date(s.expiresAt!)}${s.daysLeft != null ? ' (${s.daysLeft} day${s.daysLeft == 1 ? '' : 's'} left)' : ''}'
                  : '—'),
          if (s.monthlyPrice != null)
            _kv('Renewal price',
                '${Formatters.money(s.monthlyPrice!)}/month · min ${s.minMonths} month${s.minMonths == 1 ? '' : 's'}'),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _opening ? null : () => _openSubscription(r),
              icon: _opening
                  ? const SizedBox(
                      height: 13,
                      width: 13,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.tune_rounded, size: 16),
              label: const Text("Open this store's subscription"),
              style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact),
            ),
          ),
        ],
      ),
    );
  }

  Widget _evidenceCard(SubscriptionPaymentRecord r) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('Proof of payment', style: AppTypography.display(size: 15)),
              const Spacer(),
              TextButton.icon(
                onPressed: _uploading > 0 ? null : () => _addEvidence(r),
                icon: _uploading > 0
                    ? const SizedBox(
                        height: 13,
                        width: 13,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.attach_file_rounded, size: 16),
                label: Text(_uploading > 0
                    ? 'Uploading $_uploading…'
                    : 'Add file'),
                style:
                    TextButton.styleFrom(visualDensity: VisualDensity.compact),
              ),
            ],
          ),
          Text(
            r.isManual
                ? 'A momo screenshot, bank slip or receipt — the evidence this '
                    'offline payment rests on. Images or PDF, up to 10MB each.'
                : 'Paystack already holds the record for this payment; attach '
                    'anything extra (a dispute, a refund note) here.',
            style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 10),
          if (r.evidence.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 16),
              decoration: BoxDecoration(
                color: r.isManual && r.isSuccess
                    ? const Color(0xFFFDF3E0)
                    : AppColors.charcoal50,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (r.isManual && r.isSuccess) ...[
                    const Icon(Icons.warning_amber_rounded,
                        size: 16, color: AppColors.warning),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    r.isManual && r.isSuccess
                        ? 'No proof attached yet.'
                        : 'Nothing attached.',
                    style: const TextStyle(
                        fontSize: 12.5, color: AppColors.charcoal600),
                  ),
                ],
              ),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in r.evidence)
                  _EvidenceTile(
                    evidence: e,
                    onRemove: () => _removeEvidence(r, e),
                    onOpenFailed: (m) => _snack(m, danger: true),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _noteCard(SubscriptionPaymentRecord r) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Staff note', style: AppTypography.display(size: 15)),
          const SizedBox(height: 4),
          const Text(
            'Internal — the store never sees this. Who paid, from which number, '
            'who confirmed it.',
            style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _note,
            minLines: 2,
            maxLines: 5,
            maxLength: 2000,
            decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
                hintText: 'e.g. MTN momo from 024 xxx xxxx, confirmed by Ama'),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _savingNote ? null : () => _saveNote(r),
              style:
                  FilledButton.styleFrom(visualDensity: VisualDensity.compact),
              child: _savingNote
                  ? const SizedBox(
                      height: 14,
                      width: 14,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Text('Save note'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _gatewayCard(SubscriptionPaymentRecord r) {
    final g = r.gateway;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Paystack', style: AppTypography.display(size: 15)),
          const SizedBox(height: 4),
          Text(
            g == null
                ? 'We have not asked Paystack about this payment yet. Asking '
                    'records the method it was paid by and its own paid time'
                    '${r.status == 'PENDING' ? ' — and applies the payment if the customer did complete it' : ''}.'
                : 'Last checked ${g.checkedAt != null ? Formatters.dateTime(g.checkedAt!) : '—'}.',
            style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
          if (g != null) ...[
            const SizedBox(height: 8),
            _kv('Gateway status', g.status ?? '—'),
            _kv('Gateway method', paymentChannelLabel(g.channel)),
            _kv('Gateway paid at',
                g.paidAt != null ? Formatters.dateTime(g.paidAt!) : '—'),
            if (g.amount != null) _kv('Gateway amount', Formatters.money(g.amount!)),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _checking ? null : () => _checkGateway(r),
                icon: _checking
                    ? const SizedBox(
                        height: 13,
                        width: 13,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.fact_check_outlined, size: 16),
                label: const Text('Check with Paystack'),
                style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact),
              ),
              const SizedBox(width: 10),
              if (_gatewayMessage != null)
                Expanded(
                  child: Text(_gatewayMessage!,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.charcoal600)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _kv(String k, String v, {Widget? trailing}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(k,
                style: const TextStyle(
                    fontSize: 12.5, color: AppColors.charcoal500)),
          ),
          Expanded(
            child: SelectableText(v,
                style: const TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w500)),
          ),
          if (trailing != null) trailing,
        ],
      ),
    );
  }
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}

/// One proof file: an image gets a thumbnail, a PDF its icon. Tapping opens
/// it; the small × removes it.
class _EvidenceTile extends StatelessWidget {
  const _EvidenceTile({
    required this.evidence,
    required this.onRemove,
    required this.onOpenFailed,
  });

  final PaymentEvidence evidence;
  final VoidCallback onRemove;
  final ValueChanged<String> onOpenFailed;

  Future<void> _open() async {
    final uri = Uri.tryParse(evidence.url);
    if (uri == null) {
      onOpenFailed("That file's link is broken.");
      return;
    }
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok) onOpenFailed("Couldn't open that file.");
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 150,
      child: Material(
        color: AppColors.cream100,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _open,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Stack(
                children: [
                  SizedBox(
                    height: 96,
                    child: evidence.isImage
                        ? Image.network(
                            evidence.url,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => const Center(
                                child: Icon(Icons.broken_image_outlined,
                                    color: AppColors.charcoal400)),
                          )
                        : Center(
                            child: Icon(
                              evidence.isPdf
                                  ? Icons.picture_as_pdf_outlined
                                  : Icons.insert_drive_file_outlined,
                              size: 34,
                              color: AppColors.charcoal500,
                            ),
                          ),
                  ),
                  Positioned(
                    top: 4,
                    right: 4,
                    child: Material(
                      color: Colors.black45,
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: onRemove,
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(Icons.close_rounded,
                              size: 14, color: Colors.white),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(evidence.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w600)),
                    Text(
                      [
                        _size(evidence.sizeBytes),
                        if (evidence.uploadedAt != null)
                          Formatters.date(evidence.uploadedAt!),
                      ].join(' · '),
                      style: const TextStyle(
                          fontSize: 11, color: AppColors.charcoal500),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _size(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) return '${(bytes / 1024).round()} KB';
    return '$bytes B';
  }
}

// ─── Record offline payment ──────────────────────────────────────────────────

/// Record a payment that did not go through Paystack — momo sent straight to
/// the platform's number, a bank transfer, cash. The server applies it through
/// the same transaction a card payment uses, so this is not a separate way of
/// extending a subscription; it is the same way, fed by hand.
class RecordPaymentSheet extends ConsumerStatefulWidget {
  const RecordPaymentSheet({super.key, this.initialTenantId});
  final String? initialTenantId;

  @override
  ConsumerState<RecordPaymentSheet> createState() => _RecordPaymentSheetState();
}

class _RecordPaymentSheetState extends ConsumerState<RecordPaymentSheet> {
  final _amount = TextEditingController();
  final _months = TextEditingController(text: '1');
  final _reference = TextEditingController();
  final _payerName = TextEditingController();
  final _payerEmail = TextEditingController();
  final _note = TextEditingController();
  String? _tenantId;
  String? _branchId;
  String _channel = 'MOBILE_MONEY';
  DateTime _paidAt = DateTime.now();
  bool _sendReceipt = false;
  bool _saving = false;
  bool _loadingTargets = false;
  PaymentBillingTargets? _targets;
  final List<PlatformFile> _files = [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _tenantId = widget.initialTenantId;
    if (_tenantId != null) _loadTargets(_tenantId!);
  }

  @override
  void dispose() {
    _amount.dispose();
    _months.dispose();
    _reference.dispose();
    _payerName.dispose();
    _payerEmail.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _loadTargets(String tenantId) async {
    setState(() {
      _loadingTargets = true;
      _targets = null;
      _branchId = null;
    });
    try {
      final t = await ref
          .read(systemRepositoryProvider)
          .subscriptionPaymentTargets(tenantId);
      if (!mounted) return;
      setState(() {
        _targets = t;
        if (t.perBranch && t.branches.length == 1) _branchId = t.branches.first.id;
        // Default the amount to what the store would pay to renew itself —
        // for a store on an extension, what clears the time it owes.
        if (_amount.text.trim().isEmpty && t.monthlyPrice != null) {
          _months.text = '${t.suggestedMonths}';
          _amount.text =
              (t.monthlyPrice! * t.suggestedMonths).toStringAsFixed(2);
        }
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.detailedMessage);
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not load the store: $e');
    } finally {
      if (mounted) setState(() => _loadingTargets = false);
    }
  }

  Future<void> _pickFiles() async {
    FilePickerResult? picked;
    try {
      picked = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        withData: true,
        type: FileType.custom,
        allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp', 'gif', 'heic', 'pdf'],
      );
    } catch (e) {
      setState(() => _error = 'Could not open the file picker: $e');
      return;
    }
    if (picked == null) return;
    final files = picked.files.where((f) => f.bytes != null).toList();
    setState(() {
      for (final f in files) {
        if (_files.length < kMaxPaymentEvidence) _files.add(f);
      }
    });
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _paidAt,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (picked != null) setState(() => _paidAt = picked);
  }

  Future<void> _submit() async {
    final tenantId = _tenantId;
    if (tenantId == null || tenantId.isEmpty) {
      setState(() => _error = 'Pick the store that paid');
      return;
    }
    final amount = double.tryParse(_amount.text.trim());
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Enter the amount received');
      return;
    }
    final months = int.tryParse(_months.text.trim());
    if (months == null || months < 1 || months > 60) {
      setState(() => _error = 'Term must be between 1 and 60 months');
      return;
    }
    if (_targets?.perBranch == true && (_branchId == null || _branchId!.isEmpty)) {
      setState(() => _error = 'This store bills per branch — pick the branch');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final repo = ref.read(systemRepositoryProvider);
    try {
      final res = await repo.recordSubscriptionPayment(
        tenantId: tenantId,
        branchId: _branchId,
        amount: amount,
        termMonths: months,
        channel: _channel,
        paidAt: _isoDay(_paidAt),
        reference: _reference.text,
        payerName: _payerName.text,
        payerEmail: _payerEmail.text,
        note: _note.text,
        sendReceipt: _sendReceipt,
      );
      var record = res.payment;
      // The payment exists now; a failed upload must not undo it — report and
      // let staff attach from the detail sheet.
      final failed = <String>[];
      for (final f in _files) {
        try {
          record = await repo.uploadSubscriptionPaymentEvidence(
              record.id, f.bytes!, f.name,
              mimeType: _mimeFor(f.extension));
        } catch (_) {
          failed.add(f.name);
        }
      }
      if (!mounted) return;
      if (failed.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Recorded, but ${failed.join(', ')} did not upload — '
                'attach again from the payment.'),
            backgroundColor: AppColors.danger));
      }
      if (res.receiptSent == false && _sendReceipt) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                'Recorded. Receipt not emailed: ${res.receiptReason ?? 'unknown'}.')));
      }
      Navigator.of(context).pop(record);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.detailedMessage);
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not record the payment: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final storesAsync = ref.watch(systemTenantsProvider(''));
    final monthly = double.tryParse(_amount.text.trim());
    final months = int.tryParse(_months.text.trim());
    return _SheetFrame(
      title: 'Record offline payment',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
        children: [
          const Text(
            'For money that did not come through Paystack — momo sent direct, '
            'a bank transfer, cash. Recording it extends the store\'s '
            'subscription exactly as a card payment would, from the end of its '
            'current period (or from today if it has lapsed).',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500, height: 1.4),
          ),
          const SizedBox(height: 14),
          _label('Store'),
          storesAsync.when(
            loading: () => const LinearProgressIndicator(),
            error: (e, _) => Text('Could not load stores: $e',
                style: const TextStyle(color: AppColors.danger, fontSize: 12.5)),
            data: (page) {
              final stores = [...page.tenants]
                ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
              final value = stores.any((t) => t.id == _tenantId) ? _tenantId : null;
              return InputDecorator(
                decoration: const InputDecoration(
                    isDense: true, border: OutlineInputBorder()),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    value: value,
                    hint: const Text('Pick the store that paid'),
                    items: [
                      for (final t in stores)
                        DropdownMenuItem(
                            value: t.id,
                            child: Text('${t.name} · ${t.billingStateLabel}',
                                overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: _saving
                        ? null
                        : (v) {
                            if (v == null) return;
                            setState(() => _tenantId = v);
                            _loadTargets(v);
                          },
                  ),
                ),
              );
            },
          ),
          if (_loadingTargets)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: LinearProgressIndicator(),
            ),
          if (_targets?.perBranch == true) ...[
            const SizedBox(height: 12),
            _label('Branch'),
            InputDecorator(
              decoration: const InputDecoration(
                  isDense: true, border: OutlineInputBorder()),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: _branchId,
                  hint: const Text('This store bills per branch'),
                  items: [
                    for (final b in _targets!.branches)
                      DropdownMenuItem(value: b.id, child: Text(b.name)),
                  ],
                  onChanged: _saving ? null : (v) => setState(() => _branchId = v),
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label('Amount received (GHS)'),
                    TextField(
                      controller: _amount,
                      onChanged: (_) => setState(() {}),
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[\d.]')),
                      ],
                      decoration: const InputDecoration(
                          isDense: true,
                          border: OutlineInputBorder(),
                          prefixText: 'GHS '),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label('Months bought'),
                    TextField(
                      controller: _months,
                      onChanged: (_) => setState(() {}),
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(
                          isDense: true, border: OutlineInputBorder()),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (monthly != null && months != null && months > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'That is ${Formatters.money(monthly / months)}/month'
                '${_targets?.monthlyPrice != null ? ' — the store\'s configured rate is ${Formatters.money(_targets!.monthlyPrice!)}/month' : ''}.',
                style: const TextStyle(fontSize: 12, color: AppColors.charcoal600),
              ),
            ),
          const SizedBox(height: 12),
          _label('How was it paid?'),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final c in kManualPaymentChannels)
                ChoiceChip(
                  label: Text(c.label),
                  selected: _channel == c.code,
                  onSelected: _saving ? null : (_) => setState(() => _channel = c.code),
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label('Date received'),
                    OutlinedButton.icon(
                      onPressed: _saving ? null : _pickDate,
                      icon: const Icon(Icons.event_rounded, size: 16),
                      label: Text(Formatters.date(_paidAt)),
                      style: OutlinedButton.styleFrom(
                          alignment: Alignment.centerLeft),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label('Their reference (optional)'),
                    TextField(
                      controller: _reference,
                      decoration: const InputDecoration(
                          isDense: true,
                          border: OutlineInputBorder(),
                          hintText: 'Momo transaction id, bank narration'),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label('Payer name (optional)'),
                    TextField(
                      controller: _payerName,
                      decoration: const InputDecoration(
                          isDense: true, border: OutlineInputBorder()),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label('Payer email (optional)'),
                    TextField(
                      controller: _payerEmail,
                      onChanged: (_) => setState(() {}),
                      keyboardType: TextInputType.emailAddress,
                      decoration: const InputDecoration(
                          isDense: true, border: OutlineInputBorder()),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (_payerEmail.text.trim().isNotEmpty)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _sendReceipt,
              onChanged: _saving ? null : (v) => setState(() => _sendReceipt = v),
              title: const Text('Email them the PDF receipt',
                  style: TextStyle(fontSize: 13)),
            ),
          const SizedBox(height: 12),
          _label('Note (optional)'),
          TextField(
            controller: _note,
            minLines: 2,
            maxLines: 4,
            decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
                hintText: 'Who sent it, from which number, who confirmed it'),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _label('Proof of payment'),
              const Spacer(),
              TextButton.icon(
                onPressed: _saving || _files.length >= kMaxPaymentEvidence
                    ? null
                    : _pickFiles,
                icon: const Icon(Icons.attach_file_rounded, size: 16),
                label: const Text('Attach'),
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              ),
            ],
          ),
          if (_files.isEmpty)
            const Text(
              'A momo screenshot, bank slip or receipt. You can also attach '
              'later from the payment.',
              style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
            )
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final f in _files)
                  InputChip(
                    label: Text(f.name, overflow: TextOverflow.ellipsis),
                    avatar: Icon(
                        (f.extension ?? '').toLowerCase() == 'pdf'
                            ? Icons.picture_as_pdf_outlined
                            : Icons.image_outlined,
                        size: 16),
                    onDeleted: _saving ? null : () => setState(() => _files.remove(f)),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!,
                style: const TextStyle(color: AppColors.danger, fontSize: 12.5)),
          ],
          const SizedBox(height: 18),
          FilledButton.icon(
            onPressed: _saving ? null : _submit,
            icon: _saving
                ? const SizedBox(
                    height: 14,
                    width: 14,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.check_rounded, size: 18),
            label: Text(_saving ? 'Recording…' : 'Record payment and extend'),
          ),
        ],
      ),
    );
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: Text(text,
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal700)),
      );
}

// ─── Shared bits ─────────────────────────────────────────────────────────────

class _SheetFrame extends StatelessWidget {
  const _SheetFrame({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.of(context).size.height;
    return Container(
      constraints: BoxConstraints(maxHeight: height * 0.92),
      decoration: const BoxDecoration(
        color: AppColors.cream50,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 4),
            child: Row(
              children: [
                Text(title, style: AppTypography.display(size: 18)),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
          Flexible(child: child),
        ],
      ),
    );
  }
}

String _isoDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// file_picker does not give a MIME type on every platform; the server sniffs
/// and gates on the real one either way.
String? _mimeFor(String? ext) => switch ((ext ?? '').toLowerCase()) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      'heic' => 'image/heic',
      'pdf' => 'application/pdf',
      _ => null,
    };
