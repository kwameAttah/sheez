import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/enums.dart';
import '../../auth/application/auth_controller.dart';
import '../../system/data/system_repository.dart';
import '../application/payout_schedule.dart';
import '../data/payout_repository.dart';
import '../../settings/presentation/settings_shell.dart';

/// Automatic Payouts — ONE view, TWO audiences, split by who owns the field.
///
/// The store's online orders are collected into GoFoodBase's central gateway; the
/// balance is then transferred to the shop's mobile-money account on a schedule.
///
/// The shop owner owns exactly one thing here: the PAYOUT ACCOUNT — the momo
/// destination its money is sent to. That is the shop's own bank detail, and
/// platform staff should not be typing it for them, so it stays on the owner's
/// Settings page (`POST /api/payout/momo`, which owners may call).
///
/// The platform owns everything else, and sets it from the System console: whether
/// payouts run at all, the schedule, the minimum, and the fee it keeps. All of that
/// moves real money out of GoFoodBase's own Paystack balance. `PUT
/// /api/payout/config` is SYSTEM_ADMIN-gated to match, so an owner cannot reach it
/// even by hand.
///
/// The split is by SURFACE, not by who is logged in.
///
/// * `/settings/payouts` ([PayoutSettingsPage]) is the SHOP's page: the pending
///   balance, the payout account, and the payout history. That is the whole of it,
///   for everyone — a platform admin opening a shop's own page should see the shop's
///   page, not a control panel.
/// * System console → Payouts ([PayoutSettingsView] with `showPlatformControls`) is
///   where the levers live: the Paystack readiness probe, the enable switch, the
///   cadence, the fee, the minimum, and every failed attempt.
///
/// One widget serves both. `showPlatformControls` picks the surface; the role check
/// in `_isPlatformStaff` is kept as a second gate so the levers can never render for
/// a non-admin. The server draws the same line and that one is the real boundary:
/// `PUT /api/payout/config` and `POST /api/payout/run-now` are SYSTEM_ADMIN-gated,
/// while `POST /api/payout/momo` — the shop's own account — is not.
class PayoutSettingsView extends ConsumerWidget {
  const PayoutSettingsView({super.key, this.showPlatformControls = false});

  /// True only on the System console tab. Off everywhere else, including for admins.
  final bool showPlatformControls;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(payoutStatusProvider);
    return AsyncValueView<PayoutStatus>(
      value: status,
      onRetry: () => ref.invalidate(payoutStatusProvider),
      data: (s) =>
          _Editor(status: s, showPlatformControls: showPlatformControls),
    );
  }
}

class PayoutSettingsPage extends ConsumerWidget {
  const PayoutSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The shop's own page — pending balance, payout account, payout history — and
    // nothing else, whoever is looking at it. The platform's controls are NOT here;
    // they are on the System console. Note the payout account stays editable: it is
    // the shop's own mobile-money number, and `POST /api/payout/momo` is the one
    // write an owner may make.
    return Scaffold(
      appBar: settingsAppBar('Payouts'),
      body: const PayoutSettingsView(),
    );
  }
}

String _money(int cents) => 'GH₵${(cents / 100).toStringAsFixed(2)}';

const _networks = <(String, String)>[
  ('MTN', 'MTN Mobile Money'),
  ('VOD', 'Telecel / Vodafone Cash'),
  ('ATL', 'AirtelTigo Money'),
];

class _Editor extends ConsumerStatefulWidget {
  const _Editor({required this.status, required this.showPlatformControls});
  final PayoutStatus status;
  final bool showPlatformControls;

  @override
  ConsumerState<_Editor> createState() => _EditorState();
}

class _EditorState extends ConsumerState<_Editor> {
  late bool _enabled = widget.status.config.enabled;
  late String _cadence = widget.status.config.schedule.cadence;
  late int _hourOfDay = widget.status.config.schedule.hourOfDay;
  late final _everyHoursCtrl = TextEditingController(
    text: widget.status.config.schedule.everyHours.toString(),
  );
  late final _feeCtrl = TextEditingController(
    text: widget.status.config.platformFeePercent.toString(),
  );
  late final _minCtrl = TextEditingController(
    text: (widget.status.config.minPayoutCents / 100).toStringAsFixed(2),
  );

  bool _saving = false;
  bool _showMomoForm = false;

  PayoutConfig get _config => widget.status.config;
  bool get _canUse => widget.status.collectsCentrally;
  bool get _hasMomo => _config.momo != null;

  /// Whether to render the platform's controls (Paystack probe, schedule, cadence,
  /// fee, minimum, Save).
  ///
  /// Gated on the SURFACE first, then the role. `/settings/payouts` is the SHOP's
  /// page — what it is owed, where that money goes, and what has been sent — and it
  /// stays that way no matter who is looking at it, because platform staff opening a
  /// shop's own page should see the shop's page. The levers live in exactly one
  /// place: System console → Payouts.
  ///
  /// The role check stays as the second half of the AND, so the platform controls can
  /// never render for a non-admin even if a future caller passes the flag by mistake.
  /// The server draws the same line and that one is the real boundary (PUT
  /// /api/payout/config and POST /api/payout/run-now are SYSTEM_ADMIN-gated; POST
  /// /api/payout/momo, the shop's own account, is not).
  bool get _isPlatformStaff =>
      widget.showPlatformControls &&
      ref.watch(authControllerProvider).valueOrNull?.user?.role ==
          UserRole.systemAdmin;

  @override
  void dispose() {
    _everyHoursCtrl.dispose();
    _feeCtrl.dispose();
    _minCtrl.dispose();
    super.dispose();
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? AppColors.danger : null,
      ),
    );
  }

  /// Platform staff only — every field behind it is the platform's, and the server
  /// agrees (PUT /api/payout/config is SYSTEM_ADMIN-gated). The owner's payout
  /// account saves through its own form, against its own endpoint, so there is no
  /// "Save changes" button on their view at all.
  Future<void> _save() async {
    if (_enabled && !_hasMomo) {
      _toast(
        'Add a mobile-money payout number before turning payouts on',
        error: true,
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final everyHours = int.tryParse(_everyHoursCtrl.text.trim()) ?? 6;
      final fee = num.tryParse(_feeCtrl.text.trim()) ?? 0;
      final minGhs = num.tryParse(_minCtrl.text.trim()) ?? 0;
      final patch = <String, dynamic>{
        'enabled': _enabled,
        'schedule': {
          'cadence': _cadence,
          'everyHours': everyHours,
          'hourOfDay': _hourOfDay,
        },
        'platformFeePercent': fee,
        'minPayoutCents': (minGhs * 100).round(),
      };
      await ref.read(payoutRepositoryProvider).updateConfig(patch);
      ref.invalidate(payoutStatusProvider);
      _toast('Payout settings saved');
    } on ApiException catch (e) {
      _toast(e.message, error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  bool _checkingTransfers = false;
  String? _transferResult;
  bool _transferOk = false;
  String? _transferSeverity;

  bool _retrying = false;
  String? _retryResult;
  bool _retryOk = false;

  /// Run the sweep immediately instead of waiting for the next scheduled one.
  ///
  /// A failed transfer is never lost — the money goes back to the pending balance
  /// and the next sweep retries it. But the schedule is advanced before Paystack is
  /// called, so that retry sits a full cadence away. This is the "don't make me wait
  /// an hour to find out" button.
  Future<void> _retryNow() async {
    setState(() {
      _retrying = true;
      _retryResult = null;
    });
    try {
      final r = await ref.read(payoutRepositoryProvider).runNow();
      if (!mounted) return;
      setState(() {
        _retryOk = r.ok;
        _retryResult = r.message;
      });
      ref.invalidate(payoutStatusProvider);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _retryOk = false;
          _retryResult = e.message;
        });
      }
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  /// "Can this account actually pay out?" — distinct from "are the keys valid".
  /// The server probes with a deliberately over-balance transfer, so no money can
  /// move: Paystack rejects on permission (Transfers off) or on balance (on).
  Future<void> _checkTransfers() async {
    setState(() {
      _checkingTransfers = true;
      _transferResult = null;
      _transferSeverity = null; // else the previous run's amber sits next to the spinner
    });
    try {
      final r = await ref
          .read(systemRepositoryProvider)
          .checkPaystackTransfers();
      if (mounted) {
        setState(() {
          _transferOk = r.ok;
          _transferSeverity = r.severity;
          _transferResult = r.message;
        });
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _transferOk = false;
          _transferSeverity = 'error';
          _transferResult = e.message;
        });
      }
    } finally {
      if (mounted) setState(() => _checkingTransfers = false);
    }
  }

  /// "This shop is owed money and the platform's gateway cannot send it."
  ///
  /// Null unless that is actually true, so the banner appears only when there is
  /// something to act on. Platform staff only — `gateway` is null for owners.
  String? _blockedBanner() {
    final g = widget.status.gateway;
    if (g == null || !g.readable || !g.blocked) return null;
    final pending = widget.status.balance.pendingCents;
    // Derive the fee from what the server actually required, rather than hard-coding
    // it — otherwise a change to TRANSFER_FEE_CENTS server-side would make this line
    // contradict the requiredCents printed in the same sentence.
    final feeCents = g.requiredCents - pending;
    return 'Payouts are BLOCKED. The central Paystack balance is ${_money(g.availableCents)}, but this '
        "shop's next payout needs ${_money(g.requiredCents)} "
        '(${_money(pending)} + ${_money(feeCents)} Paystack transfer fee). '
        'No money is at risk — the balance keeps accruing and goes out automatically once the gateway is '
        'funded. Paystack Ghana auto-settles collections to the bank by default: ask support@paystack.com to '
        'switch the central business to "Manual payouts", or top the balance up.';
  }

  /// The probe answers TWO questions and `ok` only carries one of them.
  ///
  /// An empty Paystack balance rejects the probe on balance rather than on
  /// permission, which proves Transfers are enabled — `ok: true` — while being the
  /// exact state in which every payout fails. So when the server says
  /// `severity: 'warning'`, render amber, never the green tick that hid this for a
  /// day. Endpoints that send no severity fall back to the old ok/not-ok colours.
  ({IconData icon, Color color}) _severityStyle(String? severity, bool ok) {
    switch (severity) {
      case 'warning':
        return (icon: Icons.warning_amber_rounded, color: AppColors.warning);
      case 'error':
        return (icon: Icons.error_outline_rounded, color: AppColors.danger);
      case 'ok':
        return (icon: Icons.check_circle_rounded, color: AppColors.success);
      default:
        return ok
            ? (icon: Icons.check_circle_rounded, color: AppColors.success)
            : (icon: Icons.error_outline_rounded, color: AppColors.danger);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        ListView(
          // Bottom room for the floating Save button — which only platform staff get.
          padding: EdgeInsets.fromLTRB(16, 16, 16, _isPlatformStaff ? 96 : 24),
          children: [
            // Platform ops: whether Paystack has approved GoFoodBase's account for
            // Transfers, and forcing a sweep. Both are about the PLATFORM's Paystack
            // account, not the shop's money — owners neither need nor should see it.
            if (_isPlatformStaff)
              AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Can this account pay out?',
                      style: AppTypography.display(size: 16),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Paystack must approve the account for Transfers before any payout '
                      'can leave it. This check moves NO money.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppColors.charcoal500,
                      ),
                    ),
                    // Standing warning: money is owed and the gateway cannot send it.
                    // Shown without needing to press anything — the whole point is
                    // that this condition used to be invisible.
                    if (_blockedBanner() case final String blocked) ...[
                      const SizedBox(height: 10),
                      _banner(
                        icon: Icons.account_balance_rounded,
                        color: AppColors.warning,
                        text: blocked,
                      ),
                    ],
                    if (_transferResult != null) ...[
                      const SizedBox(height: 10),
                      Builder(
                        builder: (_) {
                          final s = _severityStyle(_transferSeverity, _transferOk);
                          return _banner(
                            icon: s.icon,
                            color: s.color,
                            text: _transferResult!,
                          );
                        },
                      ),
                    ],
                    if (_retryResult != null) ...[
                      const SizedBox(height: 10),
                      _banner(
                        icon: _retryOk
                            ? Icons.check_circle_rounded
                            : Icons.info_outline_rounded,
                        color: _retryOk ? AppColors.success : AppColors.warning,
                        text: _retryResult!,
                      ),
                    ],
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _checkingTransfers
                              ? null
                              : _checkTransfers,
                          icon: _checkingTransfers
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.swap_horiz_rounded, size: 18),
                          label: Text(
                            _checkingTransfers
                                ? 'Checking…'
                                : 'Check transfers',
                          ),
                        ),
                        // A failed payout is retried automatically on the next sweep —
                        // this just skips the wait (up to a full cadence).
                        OutlinedButton.icon(
                          onPressed: (_retrying || !_canUse) ? null : _retryNow,
                          icon: _retrying
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.refresh_rounded, size: 18),
                          label: Text(
                            _retrying ? 'Paying out…' : 'Retry payout now',
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 20),
            // The collecting account moved to this console's "API keys" tab, so
            // point there — telling someone to go to Settings → Payments would send
            // them to a screen that no longer has the control.
            if (!_canUse) ...[
              _banner(
                icon: Icons.info_outline_rounded,
                color: AppColors.danger,
                // Different audiences, different truths. Platform staff can fix this
                // (it is the Payment account on the console's API-keys tab). A shop
                // owner cannot — that control is not theirs — so telling them to go
                // and change it would send them to a screen they cannot see, via a
                // tab controller that does not exist outside the console.
                text: _isPlatformStaff
                    ? 'Automatic payouts need this store to collect through the central '
                          'GoFoodBase gateway. It is currently using its own Paystack keys, '
                          'so the money already lands with the shop and there is nothing to '
                          'pay out. Set the Payment account on the "API keys" tab.'
                    : 'Your online payments currently land directly in your own Paystack '
                          'account, so there is nothing for GoFoodBase to pay out to you. '
                          'Contact support if you would like us to collect and pay you out '
                          'instead.',
              ),
              if (_isPlatformStaff) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () =>
                        DefaultTabController.maybeOf(context)?.animateTo(1),
                    icon: const Icon(Icons.credit_card_rounded, size: 18),
                    label: const Text('Open the Payment account settings'),
                  ),
                ),
              ],
              const SizedBox(height: 20),
            ],

            // The wallet. One warm card that answers the owner's questions in order:
            // what am I owed, why hasn't it gone out yet (progress to the minimum),
            // and how much have I been paid — with a way into the orders that make up
            // the balance. Replaces the old one-number card for owners and staff alike.
            _walletHero(context),
            const SizedBox(height: 24),

            // Payout destination
            Text('Payout account', style: AppTypography.display(size: 18)),
            const SizedBox(height: 4),
            const Text(
              'The mobile-money account your collected money is transferred to.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            if (_hasMomo && !_showMomoForm)
              AppCard(
                child: Row(
                  children: [
                    const Icon(
                      Icons.account_balance_wallet_rounded,
                      color: AppColors.brand600,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${_config.momo!.accountName} · ${_config.momo!.network}',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _config.momo!.phone,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: AppColors.charcoal500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _showMomoForm = true),
                      child: const Text('Change'),
                    ),
                  ],
                ),
              )
            else if (!_showMomoForm)
              OutlinedButton.icon(
                onPressed: () => setState(() => _showMomoForm = true),
                icon: const Icon(Icons.add),
                label: const Text('Add payout number'),
              ),
            if (_showMomoForm)
              _MomoForm(onDone: () => setState(() => _showMomoForm = false)),
            const SizedBox(height: 24),

            // Whether payouts run at all is the platform's call: it is what turns the
            // sweep on against GoFoodBase's own Paystack balance. The owner sees none
            // of it — not even a read-only "payouts are ON" line. Their page is three
            // things: what they are owed, where it is sent, and what has been sent.
            // Anything else is a lever they cannot pull or a status they cannot act on.
            if (_isPlatformStaff) ...[
              Text('Schedule', style: AppTypography.display(size: 18)),
              const SizedBox(height: 12),
              AppCard(
                // AppCard is a DecoratedBox, and a ListTile paints its ink splashes
                // on the nearest Material ancestor — so without this the card's own
                // background swallows them (and Flutter asserts about it in debug).
                child: Material(
                  type: MaterialType.transparency,
                  child: SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Enable automatic payouts'),
                    subtitle: const Text(
                      'Off by default. The shop needs a mobile-money number on file first.',
                      style: TextStyle(fontSize: 12),
                    ),
                    value: _enabled,
                    activeThumbColor: AppColors.brand500,
                    onChanged: (_canUse && _hasMomo)
                        ? (v) => setState(() => _enabled = v)
                        : null,
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],

            // Cadence — platform-only: how often the shop's money moves, and each
            // transfer costs a Paystack fee.
            if (_isPlatformStaff)
              AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'How often to pay out',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      initialValue: _cadence,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'DAILY',
                          child: Text('Once a day'),
                        ),
                        DropdownMenuItem(
                          value: 'EVERY_N_HOURS',
                          child: Text('Every N hours'),
                        ),
                      ],
                      onChanged: (v) => setState(() => _cadence = v ?? 'DAILY'),
                    ),
                    const SizedBox(height: 12),
                    if (_cadence == 'DAILY')
                      DropdownButtonFormField<int>(
                        initialValue: _hourOfDay,
                        decoration: const InputDecoration(
                          labelText: 'Hour of day (24h, GMT)',
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (var h = 0; h < 24; h++)
                            DropdownMenuItem(
                              value: h,
                              child: Text('${h.toString().padLeft(2, '0')}:00'),
                            ),
                        ],
                        onChanged: (v) => setState(() => _hourOfDay = v ?? 0),
                      )
                    else
                      TextField(
                        controller: _everyHoursCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Interval in hours (1–168)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                  ],
                ),
              ),
            if (_isPlatformStaff) const SizedBox(height: 24),

            // Fee + minimum — platform-only. platformFeePercent is the platform's cut
            // of the shop's takings; a shop owner must not be able to set it to 0.
            if (_isPlatformStaff) ...[
              Text('Amounts', style: AppTypography.display(size: 18)),
              const SizedBox(height: 12),
              AppCard(
                child: Column(
                  children: [
                    TextField(
                      controller: _feeCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Platform fee kept (%)',
                        helperText: '0 pays the whole amount to the owner',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _minCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Minimum payout (GH₵)',
                        helperText: 'Balances below this wait for the next run',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
            ],

            _HistorySection(isPlatformStaff: _isPlatformStaff),
          ],
        ),

        // Only platform staff have anything to save here. The owner's payout account
        // commits through its own form, so a "Save changes" button on their view
        // would save nothing — and every field behind it is the platform's anyway.
        if (_isPlatformStaff)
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
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Save changes'),
              ),
            ),
          ),
      ],
    );
  }

  /// The wallet card: pending balance as the hero, a progress meter toward the
  /// minimum payout (the reason money waits), the live schedule status, lifetime
  /// paid, and a way into the orders that make up the balance.
  Widget _walletHero(BuildContext context) {
    final pending = widget.status.balance.pendingCents;
    final lifetime = widget.status.balance.lifetimePaidCents;
    final min = _config.minPayoutCents;
    final belowMin = min > 0 && pending > 0 && pending < min;
    final ready = pending > 0 && (min <= 0 || pending >= min);
    final progress =
        min > 0 ? (pending / min).clamp(0.0, 1.0) : (pending > 0 ? 1.0 : 0.0);
    // The live schedule sentence already says the true thing in every state
    // ("waiting to reach the minimum — GH₵75 so far", "payouts are off", etc.).
    final status = payoutScheduleLabel(_config, widget.status.balance);
    final onCard = Colors.white;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [AppColors.brand600, AppColors.brand900],
            ),
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: AppColors.brand900.withValues(alpha: 0.26),
                blurRadius: 22,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    'PENDING BALANCE',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.3,
                      color: onCard.withValues(alpha: 0.72),
                    ),
                  ),
                  const Spacer(),
                  if (ready)
                    Container(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                      decoration: BoxDecoration(
                        color: onCard.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.check_circle_rounded,
                              size: 13, color: onCard),
                          const SizedBox(width: 4),
                          Text('Ready',
                              style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: onCard)),
                        ],
                      ),
                    )
                  else
                    Icon(Icons.account_balance_wallet_rounded,
                        size: 20, color: onCard.withValues(alpha: 0.5)),
                ],
              ),
              const SizedBox(height: 10),
              Text(_money(pending),
                  style: AppTypography.display(size: 40, color: onCard)),
              if (belowMin) ...[
                const SizedBox(height: 16),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 8,
                    backgroundColor: onCard.withValues(alpha: 0.18),
                    valueColor: AlwaysStoppedAnimation(onCard),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Text(
                status,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.35,
                  color: onCard.withValues(alpha: 0.9),
                ),
              ),
              const SizedBox(height: 16),
              Divider(height: 1, color: onCard.withValues(alpha: 0.18)),
              const SizedBox(height: 14),
              Row(
                children: [
                  Icon(Icons.savings_rounded,
                      size: 16, color: onCard.withValues(alpha: 0.7)),
                  const SizedBox(width: 8),
                  Text('Paid to you so far',
                      style: TextStyle(
                          fontSize: 12.5,
                          color: onCard.withValues(alpha: 0.8))),
                  const Spacer(),
                  Text(_money(lifetime),
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: onCard)),
                ],
              ),
            ],
          ),
        ),
        if (pending > 0) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () => _showPendingDetails(context),
            icon: const Icon(Icons.receipt_long_rounded, size: 18),
            label: const Text('View the orders in this balance'),
          ),
        ],
      ],
    );
  }

  /// Open the orders that currently make up the pending balance.
  void _showPendingDetails(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.62,
        minChildSize: 0.4,
        maxChildSize: 0.92,
        builder: (_, controller) => _PendingDetailsSheet(
          pendingCents: widget.status.balance.pendingCents,
          minPayoutCents: _config.minPayoutCents,
          scrollController: controller,
        ),
      ),
    );
  }

  Widget _banner({
    required IconData icon,
    required Color color,
    required String text,
  }) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: color.withValues(alpha: 0.35)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ),
      ],
    ),
  );
}

class _MomoForm extends ConsumerStatefulWidget {
  const _MomoForm({required this.onDone});
  final VoidCallback onDone;

  @override
  ConsumerState<_MomoForm> createState() => _MomoFormState();
}

class _MomoFormState extends ConsumerState<_MomoForm> {
  String _network = _networks.first.$1;
  final _phoneCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _phoneCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() => _saving = true);
    try {
      await ref
          .read(payoutRepositoryProvider)
          .registerMomo(
            network: _network,
            phone: _phoneCtrl.text.trim(),
            accountName: _nameCtrl.text.trim(),
          );
      ref.invalidate(payoutStatusProvider);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Payout account saved')));
        widget.onDone();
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
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DropdownButtonFormField<String>(
            initialValue: _network,
            decoration: const InputDecoration(
              labelText: 'Network',
              border: OutlineInputBorder(),
            ),
            items: [
              for (final n in _networks)
                DropdownMenuItem(value: n.$1, child: Text(n.$2)),
            ],
            onChanged: (v) =>
                setState(() => _network = v ?? _networks.first.$1),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _phoneCtrl,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: 'Mobile-money number',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(
              labelText: 'Account name',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              TextButton(
                onPressed: _saving ? null : widget.onDone,
                child: const Text('Cancel'),
              ),
              const Spacer(),
              FilledButton(
                onPressed: _saving ? null : _submit,
                child: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Verify & save'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HistorySection extends ConsumerWidget {
  const _HistorySection({required this.isPlatformStaff});

  /// Failed and reversed attempts are hidden from the SHOP.
  ///
  /// A failure here is a platform problem (the gateway was unfunded, or Paystack
  /// has not approved us for transfers) and the shop's money is never at risk — it
  /// is restored to the pending balance and goes out on the next run. Showing the
  /// owner a wall of red FAILED rows quoting Paystack at her would alarm her about
  /// something she cannot act on and has not lost. She sees what was sent and what
  /// is still coming; platform staff see every attempt, on the System console.
  final bool isPlatformStaff;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(payoutHistoryProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          isPlatformStaff ? 'Recent payouts' : 'Payout history',
          style: AppTypography.display(size: 18),
        ),
        const SizedBox(height: 12),
        history.when(
          loading: () => const Center(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: CircularProgressIndicator(),
            ),
          ),
          error: (_, __) => const Text(
            'Could not load payout history',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          data: (all) {
            final items = isPlatformStaff
                ? all
                : all.where((p) => p.status != 'FAILED' && p.status != 'REVERSED').toList();
            if (items.isEmpty) {
              return Text(
                isPlatformStaff
                    ? 'No payouts yet.'
                    : "No payouts yet — your first one will appear here once it's sent.",
                style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
              );
            }
            return Column(
              children: [
                for (final p in items) ...[
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () =>
                        _showPayoutDetails(context, p, isPlatformStaff),
                    child: AppCard(
                      child: Row(
                        children: [
                          _statusDot(p.status),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _money(p.amountCents),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '${p.network} · ${p.phone}',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppColors.charcoal500,
                                  ),
                                ),
                                // Transparency at a glance: how many orders funded
                                // this payout, and that a full breakdown is a tap away.
                                if (p.orderCount != null && p.orderCount! > 0) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    '${p.orderCount} ${p.orderCount == 1 ? 'order' : 'orders'} · tap for breakdown',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AppColors.brand600,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                                // WHEN. A payout the shop cannot date is a payout she
                                // cannot reconcile against her momo statement. Show the
                                // moment it actually landed (settledAt) for a completed
                                // one, and when it was started for anything still moving.
                                if (_when(p) case final String stamp) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    stamp,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AppColors.charcoal500,
                                    ),
                                  ),
                                ],
                                // Its own line, in danger red. Glued onto the
                                // destination in muted grey, "Your balance is not
                                // enough to fulfil this request" read like metadata
                                // rather than the reason the shop was not paid.
                                // Staff-only — see the note on `isPlatformStaff`.
                                if (isPlatformStaff && p.failureReason != null) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    p.failureReason!,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AppColors.danger,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                _statusLabel(p.status),
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: _statusColor(p.status),
                                ),
                              ),
                              const SizedBox(height: 4),
                              const Icon(
                                Icons.chevron_right_rounded,
                                size: 18,
                                color: AppColors.charcoal500,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
              ],
            );
          },
        ),
      ],
    );
  }

  /// "Paid 14 Jul, 4:40 AM" once it has settled; otherwise when it was started.
  /// Null when Firestore has not stamped a timestamp yet (a row mid-write).
  String? _when(PayoutEntry p) {
    if (p.status == 'SUCCESS' && p.settledAt != null) {
      return 'Paid ${Formatters.smartDate(p.settledAt!)}';
    }
    if (p.createdAt != null) return Formatters.smartDate(p.createdAt!);
    return null;
  }

  /// The shop reads this, so say it in her words. PENDING does not mean "stuck",
  /// it means the money has left and Paystack is confirming it.
  String _statusLabel(String s) {
    if (isPlatformStaff) return s;
    return switch (s) {
      'SUCCESS' => 'PAID',
      'PENDING' => 'SENDING',
      _ => s,
    };
  }

  Color _statusColor(String s) => switch (s) {
    'SUCCESS' => AppColors.success,
    'FAILED' || 'REVERSED' => AppColors.danger,
    _ => AppColors.charcoal500,
  };

  Widget _statusDot(String s) => Container(
    width: 10,
    height: 10,
    decoration: BoxDecoration(color: _statusColor(s), shape: BoxShape.circle),
  );
}

/// Opens the transparency breakdown for one payout: the orders that funded it and
/// the deduction that produced the net amount the shop received. Both the owner and
/// platform staff open the same view — it is the shared "what was this payout,
/// exactly?" answer.
void _showPayoutDetails(
  BuildContext context,
  PayoutEntry payout,
  bool isPlatformStaff,
) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.62,
      minChildSize: 0.4,
      maxChildSize: 0.92,
      builder: (_, controller) => _PayoutDetailsSheet(
        payout: payout,
        isPlatformStaff: isPlatformStaff,
        scrollController: controller,
      ),
    ),
  );
}

/// "Platform fee (10%)" — the rate is derived from the actual deduction so it stays
/// truthful even if the fee changed between the orders and now.
String _feePctLabel(int feeCents, int grossCents) {
  if (grossCents <= 0) return 'Platform fee';
  final pct = feeCents / grossCents * 100;
  final s =
      pct == pct.roundToDouble() ? pct.toStringAsFixed(0) : pct.toStringAsFixed(1);
  return 'Platform fee ($s%)';
}

/// "Online processing fee (2.5%)" — the customer-side surcharge, rate derived from
/// the actual amount charged against the goods total.
String _procFeePctLabel(int feeCents, int grossCents) {
  if (grossCents <= 0) return 'Online processing fee';
  final pct = feeCents / grossCents * 100;
  final s =
      pct == pct.roundToDouble() ? pct.toStringAsFixed(0) : pct.toStringAsFixed(1);
  return 'Online processing fee ($s%)';
}

class _PayoutDetailsSheet extends ConsumerWidget {
  const _PayoutDetailsSheet({
    required this.payout,
    required this.isPlatformStaff,
    required this.scrollController,
  });

  final PayoutEntry payout;
  final bool isPlatformStaff;
  final ScrollController scrollController;

  String _statusLabel(String s) {
    if (isPlatformStaff) return s;
    return switch (s) {
      'SUCCESS' => 'PAID',
      'PENDING' => 'SENDING',
      _ => s,
    };
  }

  Color _statusColor(String s) => switch (s) {
    'SUCCESS' => AppColors.success,
    'FAILED' || 'REVERSED' => AppColors.danger,
    _ => AppColors.charcoal500,
  };

  Widget _receiptRow(
    String label,
    String value, {
    bool strong = false,
    Color? valueColor,
  }) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontSize: strong ? 14 : 13,
              fontWeight: strong ? FontWeight.w700 : FontWeight.w400,
              color: strong ? null : AppColors.charcoal500,
            ),
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: strong ? 15 : 13,
            fontWeight: strong ? FontWeight.w700 : FontWeight.w600,
            color: valueColor,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(payoutBreakdownProvider(payout.id));
    return ListView(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      children: [
        Center(
          child: Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.charcoal200,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Payout',
                    style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
                  ),
                  const SizedBox(height: 2),
                  Text(_money(payout.amountCents),
                      style: AppTypography.display(size: 26)),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: _statusColor(payout.status).withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                _statusLabel(payout.status),
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: _statusColor(payout.status),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'To ${payout.network} · ${payout.phone}',
          style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
        ),
        if (payout.settledAt != null && payout.status == 'SUCCESS')
          Text('Paid ${Formatters.smartDate(payout.settledAt!)}',
              style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal500))
        else if (payout.createdAt != null)
          Text('Started ${Formatters.smartDate(payout.createdAt!)}',
              style:
                  const TextStyle(fontSize: 12.5, color: AppColors.charcoal500)),
        const SizedBox(height: 20),
        async.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(28),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (_, __) => const Text(
            'Could not load the breakdown. Close and reopen to retry.',
            style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
          ),
          data: _body,
        ),
      ],
    );
  }

  Widget _body(PayoutBreakdown bd) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('What was deducted', style: AppTypography.display(size: 16)),
        const SizedBox(height: 8),
        AppCard(
          child: Column(
            children: [
              // The customer-side processing fee: shown only when one was charged. It
              // sits ABOVE the order subtotal because the customer paid it on top, and
              // GoFoodBase keeps it — it never enters the payout.
              if (bd.processingFeeCents > 0) ...[
                _receiptRow('Customer paid', _money(bd.chargedCents)),
                const SizedBox(height: 10),
                _receiptRow(
                  _procFeePctLabel(bd.processingFeeCents, bd.grossCents),
                  '− ${_money(bd.processingFeeCents)}',
                  valueColor: AppColors.danger,
                ),
                const SizedBox(height: 10),
              ],
              _receiptRow('Orders subtotal', _money(bd.grossCents)),
              // The shop-side platform fee: shown only when one is taken (0 when the
              // shop keeps the full order cost).
              if (bd.platformFeeCents > 0) ...[
                const SizedBox(height: 10),
                _receiptRow(
                  _feePctLabel(bd.platformFeeCents, bd.grossCents),
                  '− ${_money(bd.platformFeeCents)}',
                  valueColor: AppColors.danger,
                ),
              ],
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Divider(height: 1, color: AppColors.charcoal200),
              ),
              _receiptRow('You received', _money(bd.netCents), strong: true),
            ],
          ),
        ),
        // Define what the fees are, so the shop understands where the money went.
        if (bd.processingFeeCents > 0 || bd.platformFeeCents > 0) ...[
          const SizedBox(height: 8),
          Text(
            [
              if (bd.processingFeeCents > 0)
                'The online processing fee is charged to the customer at checkout and kept by GoFoodBase — it is not part of your payout.',
              if (bd.platformFeeCents > 0)
                "The platform fee is GoFoodBase's share of your sales.",
            ].join(' '),
            style: const TextStyle(
              fontSize: 11.5,
              color: AppColors.charcoal500,
              height: 1.35,
            ),
          ),
        ],
        const SizedBox(height: 20),
        Text(
          bd.itemized && bd.orders.isNotEmpty
              ? 'Orders in this payout (${bd.orders.length})'
              : 'Orders in this payout',
          style: AppTypography.display(size: 16),
        ),
        const SizedBox(height: 8),
        if (bd.itemized && bd.orders.isNotEmpty)
          AppCard(
            child: Column(
              children: [
                for (var i = 0; i < bd.orders.length; i++) ...[
                  if (i > 0)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: Divider(height: 1, color: AppColors.charcoal200),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              bd.orders[i].orderNumber ?? 'Order',
                              style: const TextStyle(
                                  fontWeight: FontWeight.w600, fontSize: 13.5),
                            ),
                            if (bd.orders[i].paidAt != null) ...[
                              const SizedBox(height: 2),
                              Text(
                                'Paid ${Formatters.smartDate(bd.orders[i].paidAt!)}',
                                style: const TextStyle(
                                    fontSize: 12, color: AppColors.charcoal500),
                              ),
                            ],
                          ],
                        ),
                      ),
                      Text(
                        bd.orders[i].goodsCents != null
                            ? _money(bd.orders[i].goodsCents!)
                            : '—',
                        style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 13.5),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          )
        else
          Text(
            payout.status == 'FAILED' || payout.status == 'REVERSED'
                ? "This payout didn't go through — the funds returned to your pending balance, and these orders appear on the payout that retried them."
                : "An itemised order list isn't available for this payout.",
            style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
        if (isPlatformStaff) ...[
          const SizedBox(height: 20),
          Text('Reference', style: AppTypography.display(size: 16)),
          const SizedBox(height: 8),
          _kv('Payout reference', payout.reference),
          if (payout.failureReason != null)
            _kv('Failure', payout.failureReason!, danger: true),
        ],
      ],
    );
  }

  Widget _kv(String k, String v, {bool danger = false}) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 120,
              child: Text(k,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500)),
            ),
            Expanded(
              child: Text(v,
                  style: TextStyle(
                      fontSize: 12, color: danger ? AppColors.danger : null)),
            ),
          ],
        ),
      );
}

/// The orders that make up the CURRENT pending balance — the wallet's "view
/// orders" sheet. Same receipt as a settled payout, but for money still waiting,
/// so it says "you'll receive" and, when short, how much more is needed to pay out.
class _PendingDetailsSheet extends ConsumerWidget {
  const _PendingDetailsSheet({
    required this.pendingCents,
    required this.minPayoutCents,
    required this.scrollController,
  });

  final int pendingCents;
  final int minPayoutCents;
  final ScrollController scrollController;

  Widget _receiptRow(
    String label,
    String value, {
    bool strong = false,
    Color? valueColor,
  }) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontSize: strong ? 14 : 13,
              fontWeight: strong ? FontWeight.w700 : FontWeight.w400,
              color: strong ? null : AppColors.charcoal500,
            ),
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: strong ? 15 : 13,
            fontWeight: strong ? FontWeight.w700 : FontWeight.w600,
            color: valueColor,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(payoutPendingProvider);
    final short = minPayoutCents > 0 && pendingCents < minPayoutCents;
    return ListView(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      children: [
        Center(
          child: Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.charcoal200,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        const SizedBox(height: 16),
        const Text(
          'In your pending balance',
          style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 2),
        Text(_money(pendingCents), style: AppTypography.display(size: 26)),
        const SizedBox(height: 6),
        Text(
          short
              ? 'Pays out once it reaches ${_money(minPayoutCents)} — ${_money(minPayoutCents - pendingCents)} to go.'
              : 'Goes out on the next payout run.',
          style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 20),
        async.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(28),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (_, __) => const Text(
            'Could not load the orders. Close and reopen to retry.',
            style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
          ),
          data: _body,
        ),
      ],
    );
  }

  Widget _body(PayoutPending p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text("What you'll receive", style: AppTypography.display(size: 16)),
        const SizedBox(height: 8),
        AppCard(
          child: Column(
            children: [
              if (p.processingFeeCents > 0) ...[
                _receiptRow('Customer paid', _money(p.chargedCents)),
                const SizedBox(height: 10),
                _receiptRow(
                  _procFeePctLabel(p.processingFeeCents, p.grossCents),
                  '− ${_money(p.processingFeeCents)}',
                  valueColor: AppColors.danger,
                ),
                const SizedBox(height: 10),
              ],
              _receiptRow('Orders subtotal', _money(p.grossCents)),
              if (p.platformFeeCents > 0) ...[
                const SizedBox(height: 10),
                _receiptRow(
                  _feePctLabel(p.platformFeeCents, p.grossCents),
                  '− ${_money(p.platformFeeCents)}',
                  valueColor: AppColors.danger,
                ),
              ],
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Divider(height: 1, color: AppColors.charcoal200),
              ),
              _receiptRow("You'll receive", _money(p.netCents), strong: true),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Text(
          p.orders.isNotEmpty ? 'Orders (${p.orders.length})' : 'Orders',
          style: AppTypography.display(size: 16),
        ),
        const SizedBox(height: 8),
        if (p.orders.isNotEmpty)
          AppCard(
            child: Column(
              children: [
                for (var i = 0; i < p.orders.length; i++) ...[
                  if (i > 0)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: Divider(height: 1, color: AppColors.charcoal200),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              p.orders[i].orderNumber ?? 'Order',
                              style: const TextStyle(
                                  fontWeight: FontWeight.w600, fontSize: 13.5),
                            ),
                            if (p.orders[i].paidAt != null) ...[
                              const SizedBox(height: 2),
                              Text(
                                'Paid ${Formatters.smartDate(p.orders[i].paidAt!)}',
                                style: const TextStyle(
                                    fontSize: 12, color: AppColors.charcoal500),
                              ),
                            ],
                          ],
                        ),
                      ),
                      Text(
                        p.orders[i].goodsCents != null
                            ? _money(p.orders[i].goodsCents!)
                            : '—',
                        style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 13.5),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          )
        else
          const Text(
            'No orders in your pending balance yet.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
      ],
    );
  }
}
