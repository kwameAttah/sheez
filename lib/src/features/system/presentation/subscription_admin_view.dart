import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/subscription.dart';
import '../../branches/data/branches_repository.dart';
import '../../subscription/data/subscription_repository.dart';
import '../data/system_repository.dart';

String _isoDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// "15 Dec 2026". Billing dates are UTC days (Ghana is UTC), so they are read
/// as UTC — a local conversion would show the day before west of Greenwich.
String _day(DateTime d) => DateFormat('d MMM y').format(d.toUtc());

String _ghs(double v) => NumberFormat.currency(symbol: 'GHS ').format(v);

/// System console → Subscription: platform staff set the current store's
/// entitlement here — Trial (with an end date) or Subscribed (period start +
/// end) — plus the renewal prices the tenant pays through the central Paystack
/// gateway and the warning/grace enforcement config. Saving this for the first
/// time is what turns expiry enforcement ON for the store. The tenant's own
/// page (/settings/subscription) is read-and-pay-only.
class SubscriptionAdminView extends ConsumerStatefulWidget {
  const SubscriptionAdminView({super.key});

  @override
  ConsumerState<SubscriptionAdminView> createState() =>
      _SubscriptionAdminViewState();
}

class _SubscriptionAdminViewState extends ConsumerState<SubscriptionAdminView> {
  String _mode = 'TRIAL';
  DateTime? _trialEndsAt;
  DateTime? _periodStart;
  DateTime? _periodEnd;
  final _monthlyPrice = TextEditingController();
  final _minMonths = TextEditingController(text: '1');
  final _warnDays = TextEditingController(text: '7');
  final _graceDays = TextEditingController(text: '7');
  final _warnMessage = TextEditingController();
  bool _saving = false;
  bool _extending = false;
  bool _seeded = false;
  /// The line as last loaded — so a save can tell staff when it ended an
  /// extension (the server drops one when the paid-up date changes).
  SubscriptionSummary? _loaded;
  /// When the store bills per-branch, which branch the editor is currently on.
  /// Null = the whole-store / central line. Set during build.
  String? _selectedBranchId;
  String? _activeBranchId;

  @override
  void initState() {
    super.initState();
    // Live-update the "tenants pay GHS X" hint as the price/term are typed.
    _monthlyPrice.addListener(_recompute);
    _minMonths.addListener(_recompute);
  }

  void _recompute() {
    if (!mounted) return;
    // `_seed` fills these fields DURING build, and that same build already
    // reads the new values — a setState from there is the "setState() called
    // during build" assertion, not a needed rebuild.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      return;
    }
    setState(() {});
  }

  @override
  void dispose() {
    _monthlyPrice.dispose();
    _minMonths.dispose();
    _warnDays.dispose();
    _graceDays.dispose();
    _warnMessage.dispose();
    super.dispose();
  }

  void _seed(SubscriptionSummary s) {
    if (_seeded) return;
    _seeded = true;
    _mode = s.isTrial ? 'TRIAL' : 'SUBSCRIPTION';
    _trialEndsAt = s.trialEndsAt ?? s.expiresAt;
    _periodStart = s.currentPeriodStart;
    _periodEnd = s.currentPeriodEnd ?? (s.isTrial ? null : s.expiresAt);
    _monthlyPrice.text = s.monthlyPrice?.toStringAsFixed(2) ?? '';
    _minMonths.text = s.minMonths.toString();
    _warnDays.text = s.warnDays.toString();
    _graceDays.text = s.graceDays.toString();
    _warnMessage.text = s.warnMessage ?? '';
  }

  void _snack(String message, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message),
        backgroundColor: danger ? AppColors.danger : null));
  }

  /// Live "tenants pay GHS X for N months" preview under the price fields.
  Widget _minTermHint() {
    final monthly = double.tryParse(_monthlyPrice.text.trim());
    final months = int.tryParse(_minMonths.text.trim());
    if (monthly == null || monthly <= 0 || months == null || months < 1) {
      return const SizedBox.shrink();
    }
    final total = (monthly * months).toStringAsFixed(2);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(
        'Tenants pay GHS $total to renew for $months month${months == 1 ? '' : 's'}.',
        style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: AppColors.charcoal700),
      ),
    );
  }

  double? _price(TextEditingController c, String label) {
    final text = c.text.trim();
    if (text.isEmpty) return null;
    final parsed = double.tryParse(text);
    if (parsed == null || parsed < 0) {
      throw FormatException('Enter a valid $label (or leave blank)');
    }
    return parsed;
  }

  Future<void> _save() async {
    final int warnDays = int.tryParse(_warnDays.text.trim()) ?? -1;
    final int graceDays = int.tryParse(_graceDays.text.trim()) ?? -1;
    if (warnDays < 0 || warnDays > 90 || graceDays < 0 || graceDays > 90) {
      _snack('Warning and grace days must be between 0 and 90', danger: true);
      return;
    }
    double? monthly;
    try {
      monthly = _price(_monthlyPrice, 'price per month');
    } on FormatException catch (e) {
      _snack(e.message, danger: true);
      return;
    }
    final int minMonths = int.tryParse(_minMonths.text.trim()) ?? 0;
    if (minMonths < 1 || minMonths > 60) {
      _snack('Minimum subscription must be between 1 and 60 months', danger: true);
      return;
    }
    if (_mode == 'TRIAL' && _trialEndsAt == null) {
      _snack('Pick the trial end date', danger: true);
      return;
    }
    if (_mode == 'SUBSCRIPTION' && (_periodStart == null || _periodEnd == null)) {
      _snack('Pick the subscription start and end dates', danger: true);
      return;
    }
    if (_mode == 'SUBSCRIPTION' &&
        !_periodEnd!.isAfter(_periodStart!)) {
      _snack('The end date must be after the start date', danger: true);
      return;
    }

    setState(() => _saving = true);
    final hadExtension = _loaded?.extension != null;
    try {
      final saved = await ref.read(systemRepositoryProvider).updateSystemSubscription(
            mode: _mode,
            branchId: _activeBranchId,
            trialEndsAt: _mode == 'TRIAL' ? _isoDay(_trialEndsAt!) : null,
            periodStart:
                _mode == 'SUBSCRIPTION' ? _isoDay(_periodStart!) : null,
            periodEnd: _mode == 'SUBSCRIPTION' ? _isoDay(_periodEnd!) : null,
            monthlyPrice: monthly,
            minMonths: minMonths,
            warnDays: warnDays,
            graceDays: graceDays,
            warnMessage: _warnMessage.text.trim().isEmpty
                ? null
                : _warnMessage.text.trim(),
          );
      ref.invalidate(systemSubscriptionProvider(_activeBranchId));
      // The store's banner + Subscription page read this one.
      ref.invalidate(subscriptionSummaryProvider);
      ref.invalidate(systemStatsProvider);
      _snack(hadExtension && saved.extension == null
          ? 'Subscription saved. The paid-up date changed, so the extension '
              'ended — give it again if it still applies.'
          : 'Subscription saved');
    } on ApiException catch (e) {
      _snack(e.message, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final perBranch =
        ref.watch(branchingConfigProvider).valueOrNull?.perBranchBilling ?? false;

    if (!perBranch) {
      _activeBranchId = null;
      return _editor(branchPicker: null);
    }

    // Per-branch billing: the editor targets one branch at a time.
    final branches = ref.watch(activeBranchesProvider);
    if (branches.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('No active branches to bill. Add a branch first.',
              style: TextStyle(color: AppColors.charcoal500)),
        ),
      );
    }
    final selected = branches.any((b) => b.id == _selectedBranchId)
        ? _selectedBranchId!
        : branches.first.id;
    _activeBranchId = selected;

    return _editor(
      branchPicker: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.storefront_outlined,
                      size: 18, color: AppColors.brand600),
                  const SizedBox(width: 8),
                  Text('Branch', style: AppTypography.display(size: 15)),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                'This store bills each branch separately. Set the subscription '
                'for one branch at a time.',
                style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
              ),
              const SizedBox(height: 10),
              InputDecorator(
                decoration: const InputDecoration(
                    isDense: true, border: OutlineInputBorder()),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    value: selected,
                    items: [
                      for (final b in branches)
                        DropdownMenuItem(value: b.id, child: Text(b.name)),
                    ],
                    onChanged: (v) {
                      if (v == null || v == selected) return;
                      setState(() {
                        _selectedBranchId = v;
                        _seeded = false; // re-seed from the new branch's line
                      });
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _editor({required Widget? branchPicker}) {
    final summary = ref.watch(systemSubscriptionProvider(_activeBranchId));
    return AsyncValueView<SubscriptionSummary>(
      value: summary,
      onRetry: () => ref.invalidate(systemSubscriptionProvider(_activeBranchId)),
      data: (s) {
        _seed(s);
        _loaded = s;
        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          children: [
            if (branchPicker != null) branchPicker,
            _currentStateCard(s),
            const SizedBox(height: 12),
            _extensionCard(s),
            const SizedBox(height: 12),
            _editorCard(),
          ],
        );
      },
    );
  }

  Widget _currentStateCard(SubscriptionSummary s) {
    final (tone, label) = s.blocked
        ? (StatusTone.danger, 'Blocked')
        : s.onExtension
            ? (StatusTone.warning, 'On extension')
            : s.inGrace
            ? (StatusTone.danger, 'In grace period')
            : s.warningActive
                ? (StatusTone.brand, 'Warning shown')
                : s.configured
                    ? (StatusTone.success, 'OK')
                    : (StatusTone.neutral, 'Not configured');
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Current state',
                    style: AppTypography.display(size: 16)),
              ),
              StatusChip(label, tone: tone),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            [
              s.isTrial ? 'Trial' : 'Subscribed',
              if (s.expiresAt != null)
                'expires ${_isoDay(s.expiresAt!.toUtc())}',
              if (s.daysLeft != null) '(${s.daysLeft} days left)',
            ].join(' · '),
            style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
          ),
          if (!s.configured)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Warnings and expiry enforcement are OFF for this store until '
                'you save the settings below.',
                style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
              ),
            ),
        ],
      ),
    );
  }

  // ── More time to pay (an extension on credit) ──────────────────────────

  Future<void> _refreshAfterExtension() async {
    ref.invalidate(systemSubscriptionProvider(_activeBranchId));
    ref.invalidate(subscriptionSummaryProvider);
    ref.invalidate(systemStatsProvider);
  }

  Future<void> _giveExtension(SubscriptionSummary s) async {
    final current = s.extension;
    final result = await showDialog<({DateTime until, String? note})>(
      context: context,
      builder: (_) => ExtensionDialog(
        paidUpTo: s.expiresAt,
        initialUntil: current?.until,
        initialNote: current?.note,
        changing: current != null && current.active,
      ),
    );
    if (result == null || !mounted) return;
    setState(() => _extending = true);
    try {
      await ref.read(systemRepositoryProvider).grantSubscriptionExtension(
            branchId: _activeBranchId,
            until: _isoDay(result.until),
            note: result.note,
          );
      await _refreshAfterExtension();
      _snack('Extension saved — this store keeps working until '
          '${_day(DateTime.utc(result.until.year, result.until.month, result.until.day))}.');
    } on ApiException catch (e) {
      _snack(e.message, danger: true);
    } finally {
      if (mounted) setState(() => _extending = false);
    }
  }

  Future<void> _endExtension(SubscriptionSummary s) async {
    final pastGrace = s.expiresAt != null &&
        DateTime.now()
            .isAfter(s.expiresAt!.add(Duration(days: s.graceDays)));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('End the extension?'),
        content: Text(
          pastGrace
              ? 'This store is past its grace period, so ending the extension '
                  'pauses it straight away. It can still pay from its '
                  'Subscription page to get back in.'
              : 'The store goes back to its normal grace period, which ends '
                  '${s.expiresAt == null ? 'soon' : _day(s.expiresAt!.add(Duration(days: s.graceDays)))}.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep it')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('End extension'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _extending = true);
    try {
      await ref
          .read(systemRepositoryProvider)
          .endSubscriptionExtension(branchId: _activeBranchId);
      await _refreshAfterExtension();
      _snack('Extension ended');
    } on ApiException catch (e) {
      _snack(e.message, danger: true);
    } finally {
      if (mounted) setState(() => _extending = false);
    }
  }

  Widget _extensionCard(SubscriptionSummary s) {
    final ext = s.extension;
    final owing = s.owing;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.more_time_rounded,
                  size: 18, color: AppColors.brand600),
              const SizedBox(width: 8),
              Expanded(
                child: Text('More time to pay',
                    style: AppTypography.display(size: 16)),
              ),
              if (ext != null)
                StatusChip(ext.active ? 'Running' : 'Ended',
                    tone: ext.active ? StatusTone.warning : StatusTone.neutral),
            ],
          ),
          const SizedBox(height: 4),
          if (ext == null) ...[
            const Text(
              'If this store has asked for time to pay, give it an extension '
              "instead of moving its end date. It keeps working until the day "
              'you pick, but it is still shown as unpaid: the red banner and '
              'the SMS reminders keep asking for the money, and its next '
              'payment covers the extension days first.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed:
                    _extending || !s.configured ? null : () => _giveExtension(s),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Give extension'),
              ),
            ),
            if (!s.configured)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'Save the subscription below first — an extension needs an '
                  'end date to extend.',
                  style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
                ),
              ),
          ] else ...[
            const SizedBox(height: 6),
            _infoRow('Keeps working until', _day(s.graceEndsAt ?? ext.until)),
            if (s.expiresAt != null) _infoRow('Paid up to', _day(s.expiresAt!)),
            if (owing != null) ...[
              _infoRow('Unpaid since', _day(owing.since)),
              _infoRow(
                'Owes',
                '${owing.amount != null ? '${_ghs(owing.amount!)} · ' : ''}'
                    '${owing.months} month${owing.months == 1 ? '' : 's'}',
              ),
            ] else if (ext.active)
              _infoRow('Owes', 'Nothing yet — still paid up'),
            if (ext.note != null && ext.note!.trim().isNotEmpty)
              _infoRow('Note', ext.note!),
            if (ext.grantedAt != null || ext.grantedBy != null)
              _infoRow(
                'Given',
                [
                  if (ext.grantedBy != null) ext.grantedBy!,
                  if (ext.grantedAt != null) _day(ext.grantedAt!),
                ].join(' · '),
              ),
            if (!ext.active)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'This extension has run out and the store is paused until it '
                  'pays. Give a new one if you have agreed more time.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
                ),
              ),
            const SizedBox(height: 4),
            const Text(
              'Record the payment under Payments when it arrives. It covers '
              'the unpaid time first and lifts the extension once the store is '
              'paid past today.',
              style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _extending ? null : () => _giveExtension(s),
                  icon: const Icon(Icons.edit_calendar_rounded, size: 18),
                  label: Text(ext.active ? 'Change date' : 'Give new extension'),
                ),
                TextButton(
                  onPressed: _extending ? null : () => _endExtension(s),
                  style: TextButton.styleFrom(foregroundColor: AppColors.danger),
                  child: const Text('End extension'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(label,
                style: const TextStyle(
                    fontSize: 12.5, color: AppColors.charcoal500)),
          ),
          Expanded(
            child: Text(value,
                style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.charcoal700)),
          ),
        ],
      ),
    );
  }

  Widget _editorCard() {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Subscription', style: AppTypography.display(size: 16)),
          const SizedBox(height: 4),
          const Text(
            'Set whether this store is on a trial or a paid subscription, what '
            'renewing costs, and how expiry is enforced. The store pays through '
            "GoFoodBase's central Paystack account.",
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 16),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'TRIAL', label: Text('Trial')),
              ButtonSegment(value: 'SUBSCRIPTION', label: Text('Subscribed')),
            ],
            selected: {_mode},
            onSelectionChanged: (v) => setState(() => _mode = v.first),
          ),
          const SizedBox(height: 16),
          if (_mode == 'TRIAL')
            _dateField(
              'Trial ends',
              _trialEndsAt,
              (d) => setState(() => _trialEndsAt = d),
            )
          else ...[
            _dateField(
              'Period starts',
              _periodStart,
              (d) => setState(() => _periodStart = d),
            ),
            const SizedBox(height: 14),
            _dateField(
              'Period ends',
              _periodEnd,
              (d) => setState(() => _periodEnd = d),
            ),
          ],
          const Divider(height: 32),
          Text('Renewal pricing', style: AppTypography.display(size: 14)),
          const SizedBox(height: 4),
          const Text(
            'The store renews on its Subscription page in blocks of the minimum '
            'term, charged at the per-month rate × months. Leave the price blank '
            'to disable self-service renewal.',
            style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                  child: _numField(_monthlyPrice, 'Price per month', '₵ ', 'e.g. 250')),
              const SizedBox(width: 12),
              Expanded(
                  child: _numField(_minMonths, 'Minimum term (months)', '', 'e.g. 6')),
            ],
          ),
          _minTermHint(),
          const Divider(height: 32),
          Text('Expiry enforcement', style: AppTypography.display(size: 14)),
          const SizedBox(height: 4),
          const Text(
            'The banner starts this many days before expiry. After expiry the '
            'store keeps access for the grace period, then the app is paused '
            'until they renew (their Subscription page always stays open).',
            style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                  child:
                      _numField(_warnDays, 'Warn (days before)', '', 'e.g. 7')),
              const SizedBox(width: 12),
              Expanded(
                  child:
                      _numField(_graceDays, 'Grace (days after)', '', 'e.g. 7')),
            ],
          ),
          const SizedBox(height: 14),
          _labeled(
            'Banner message (blank = automatic)',
            TextField(
              controller: _warnMessage,
              maxLines: 2,
              maxLength: 300,
              decoration: _inputDecoration(
                  'e.g. Your GoFoodBase subscription ends soon — renew to keep selling.'),
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      height: 16,
                      width: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Text('Save'),
            ),
          ),
        ],
      ),
    );
  }

  InputDecoration _inputDecoration(String? hint) => InputDecoration(
        isDense: true,
        hintText: hint,
        counterText: '',
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      );

  Widget _labeled(String label, Widget child) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal700)),
        const SizedBox(height: 6),
        child,
      ],
    );
  }

  Widget _numField(TextEditingController controller, String label,
      String prefix, String hint) {
    return _labeled(
      label,
      TextField(
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        style: AppTypography.mono(size: 13),
        decoration: InputDecoration(
          isDense: true,
          hintText: hint,
          prefixText: prefix.isEmpty ? null : prefix,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
    );
  }

  Widget _dateField(
      String label, DateTime? value, ValueChanged<DateTime> onPicked) {
    return _labeled(
      label,
      InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () async {
          final now = DateTime.now();
          final picked = await showDatePicker(
            context: context,
            initialDate: value ?? now,
            firstDate: DateTime(now.year - 2),
            lastDate: DateTime(now.year + 5),
          );
          if (picked != null) onPicked(picked);
        },
        child: InputDecorator(
          decoration: _inputDecoration(null),
          child: Row(
            children: [
              const Icon(Icons.event_rounded,
                  size: 18, color: AppColors.charcoal500),
              const SizedBox(width: 8),
              Text(
                value == null ? 'Pick a date' : _isoDay(value),
                style: AppTypography.mono(size: 13),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Pick the day an extension runs to, plus an internal note. Returns null on
/// cancel. Public so the widget test can drive it.
class ExtensionDialog extends StatefulWidget {
  const ExtensionDialog({
    super.key,
    this.paidUpTo,
    this.initialUntil,
    this.initialNote,
    this.changing = false,
  });

  final DateTime? paidUpTo;
  final DateTime? initialUntil;
  final String? initialNote;

  /// Changing a running extension (keeps when the debt started).
  final bool changing;

  @override
  State<ExtensionDialog> createState() => _ExtensionDialogState();
}

class _ExtensionDialogState extends State<ExtensionDialog> {
  DateTime? _until;
  late final TextEditingController _note =
      TextEditingController(text: widget.initialNote ?? '');

  @override
  void initState() {
    super.initState();
    final init = widget.initialUntil?.toUtc();
    _until = init == null ? null : DateTime(init.year, init.month, init.day);
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  DateTime get _earliest {
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final paid = widget.paidUpTo?.toUtc();
    if (paid == null) return tomorrow;
    final dayAfterPaid = DateTime(paid.year, paid.month, paid.day + 1);
    return dayAfterPaid.isAfter(tomorrow) ? dayAfterPaid : tomorrow;
  }

  @override
  Widget build(BuildContext context) {
    final earliest = _earliest;
    return AlertDialog(
      title: Text(widget.changing ? 'Change the extension' : 'Give an extension'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.changing
                    ? 'Pick the new last day. What the store owes still counts '
                        'from the same day as before.'
                    : 'The store keeps working until the end of the day you '
                        'pick. It stays marked as unpaid until the payment is '
                        'recorded.',
                style: const TextStyle(
                    fontSize: 12.5, color: AppColors.charcoal500),
              ),
              const SizedBox(height: 14),
              const Text('Works until',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.charcoal700)),
              const SizedBox(height: 6),
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _until != null && !_until!.isBefore(earliest)
                        ? _until!
                        : earliest,
                    firstDate: earliest,
                    lastDate: DateTime(earliest.year + 1, earliest.month,
                        earliest.day),
                  );
                  if (picked != null) setState(() => _until = picked);
                },
                child: InputDecorator(
                  decoration: InputDecoration(
                    isDense: true,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.event_rounded,
                          size: 18, color: AppColors.charcoal500),
                      const SizedBox(width: 8),
                      Text(
                        _until == null ? 'Pick a date' : _isoDay(_until!),
                        key: const Key('extension-until'),
                        style: AppTypography.mono(size: 13),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              const Text('Note (staff only)',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.charcoal700)),
              const SizedBox(height: 6),
              TextField(
                controller: _note,
                maxLines: 2,
                maxLength: 300,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'e.g. Owner promised to pay by momo on the 15th',
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
          onPressed: _until == null || _until!.isBefore(earliest)
              ? null
              : () => Navigator.pop(context, (
                    until: _until!,
                    note: _note.text.trim().isEmpty ? null : _note.text.trim(),
                  )),
          child: const Text('Save extension'),
        ),
      ],
    );
  }
}
