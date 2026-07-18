import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
  bool _seeded = false;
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
    if (mounted) setState(() {});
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
    try {
      await ref.read(systemRepositoryProvider).updateSystemSubscription(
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
      _snack('Subscription saved');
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
        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          children: [
            if (branchPicker != null) branchPicker,
            _currentStateCard(s),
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
              Text('Current state', style: AppTypography.display(size: 16)),
              const Spacer(),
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
