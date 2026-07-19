import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/money_text.dart';
import '../../../models/session.dart';
import '../../dashboard/data/dashboard_repository.dart';
import '../../settings/data/settings_repository.dart';
import '../data/pos_repository.dart';

/// Close-register sheet: shows the session summary, collects the counted
/// closing cash (required) and optional notes, then calls
/// [PosRepository.closeSession]. On success it refreshes the session and
/// dashboard providers and surfaces the server-computed cash variance.
class CloseSessionSheet extends ConsumerStatefulWidget {
  const CloseSessionSheet({super.key, required this.session});

  final POSSession session;

  @override
  ConsumerState<CloseSessionSheet> createState() => _CloseSessionSheetState();
}

class _CloseSessionSheetState extends ConsumerState<CloseSessionSheet> {
  final _cash = TextEditingController();
  final _notes = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _cash.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _close() async {
    final amount = Formatters.parseMoney(_cash.text);
    if (amount == null || amount < 0) {
      setState(() => _error = 'Enter the counted cash in the drawer.');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });

    // Capture before the await so we don't touch a defunct sheet context after
    // popping.
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final notes = _notes.text.trim();

    try {
      final closed = await ref.read(posRepositoryProvider).closeSession(
            widget.session.id,
            amount,
            notes: notes.isEmpty ? null : notes,
          );
      ref.invalidate(currentSessionProvider);
      ref.invalidate(dashboardStatsProvider);
      if (!mounted) return;
      navigator.pop();

      // Respect the same tenant toggle for the confirmation snackbar — when
      // totals are hidden, don't leak the expected cash / variance there either.
      final showTotals = ref
              .read(storeSettingsProvider)
              .valueOrNull
              ?.posShowSessionCloseTotal ??
          true;
      final diff = closed.cashDifference ?? 0;
      final over = diff >= 0;
      messenger.showSnackBar(
        SnackBar(
          backgroundColor:
              showTotals && !over ? AppColors.danger : AppColors.success,
          content: Text(
            showTotals
                ? 'Session ${closed.sessionNumber} closed · '
                    'expected ${Formatters.money(closed.expectedCash ?? 0)} · '
                    '${over ? 'over' : 'short'} ${Formatters.money(diff.abs())}'
                : 'Session ${closed.sessionNumber} closed',
          ),
        ),
      );
    } on ApiException catch (e) {
      // Covers the backend's 400 "Session is already closed" and network errors.
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = e.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = 'Could not close the session. Please try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    // Tenant toggle: when off, hide every money figure on the close sheet so a
    // cashier reconciling the drawer never sees the accumulated takings. Default
    // shown.
    final showTotals =
        ref.watch(storeSettingsProvider).valueOrNull?.posShowSessionCloseTotal ??
            true;
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Close session ${s.sessionNumber}',
                style: AppTypography.display(size: 22)),
            const SizedBox(height: 16),
            if (showTotals) ...[
              _SummaryRow(label: 'Opening cash', money: s.openingCash),
              _SummaryRow(label: 'Sales this session', money: s.totalSales),
            ],
            _SummaryRow(label: 'Transactions', count: s.totalTransactions),
            const SizedBox(height: 16),
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _cash,
              autofocus: true,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Counted closing cash',
                prefixText: '₵ ',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _notes,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Closing notes (optional)',
              ),
            ),
            const SizedBox(height: 20),
            SizedBox(
              height: 52,
              child: FilledButton(
                onPressed: _submitting ? null : _close,
                child: _submitting
                    ? const SizedBox(
                        height: 22,
                        width: 22,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.4, color: Colors.white),
                      )
                    : const Text('Close session'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({required this.label, this.money, this.count});

  final String label;
  final double? money;
  final int? count;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(color: AppColors.charcoal500)),
          if (money != null)
            MoneyText(money!, size: 15)
          else
            Text('${count ?? 0}',
                style: AppTypography.mono(size: 15, weight: FontWeight.w700)),
        ],
      ),
    );
  }
}
