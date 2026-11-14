import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../data/system_repository.dart';

final graceConfigProvider = FutureProvider.autoDispose<GraceReminderConfig>(
  (ref) => ref.watch(systemRepositoryProvider).graceReminderConfig(),
);

final graceDueProvider = FutureProvider.autoDispose<List<GraceDueStore>>(
  (ref) => ref.watch(systemRepositoryProvider).graceDueStores(),
);

final graceLogProvider = FutureProvider.autoDispose<List<GraceLogRow>>(
  (ref) => ref.watch(systemRepositoryProvider).graceReminderLog(),
);

/// System console → Subscription → **Reminders**.
///
/// Three panels, in the order a question actually gets asked:
///   1. **Who is lapsing and will they hear about it** — the stores in grace,
///      each one saying when it was last texted and, crucially, when it CANNOT
///      be (no phone number on file, no renewal price set). A store silently
///      losing access because nobody recorded a number is the failure this
///      whole feature exists to stop, so it is the first thing on screen.
///   2. **What we say**, with a live preview and the SMS part count — because
///      the wording is what staff came here to change and every edit has a
///      price.
///   3. **What we have said** — the log, SKIPPED rows included.
class GraceRemindersView extends ConsumerWidget {
  const GraceRemindersView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
      children: const [
        _SettingsCard(),
        SizedBox(height: 16),
        _DueCard(),
        SizedBox(height: 16),
        _TemplateCard(),
        SizedBox(height: 16),
        _LogCard(),
      ],
    );
  }
}

// ---------------------------------------------------------------------------

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title, {this.subtitle, this.trailing});
  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: AppTypography.display(size: 17)),
              if (subtitle != null) ...[
                const SizedBox(height: 3),
                Text(subtitle!,
                    style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        color: AppColors.charcoal500)),
              ],
            ],
          ),
        ),
        if (trailing != null) trailing!,
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 1. Settings — the switch, the sender, the cadence.
// ---------------------------------------------------------------------------

class _SettingsCard extends ConsumerStatefulWidget {
  const _SettingsCard();

  @override
  ConsumerState<_SettingsCard> createState() => _SettingsCardState();
}

class _SettingsCardState extends ConsumerState<_SettingsCard> {
  final _sender = TextEditingController();
  final _cadence = TextEditingController();
  bool _seeded = false;
  bool _busy = false;
  GraceGatewayProbe? _probe;

  @override
  void dispose() {
    _sender.dispose();
    _cadence.dispose();
    super.dispose();
  }

  /// Ask the provider whether the key works and whether our sender is one it
  /// knows — before anyone spends an SMS finding out.
  Future<void> _checkGateway() async {
    setState(() => _busy = true);
    try {
      final probe = await ref.read(systemRepositoryProvider).probeGraceGateway();
      if (mounted) setState(() => _probe = probe);
    } on ApiException catch (e) {
      _snack(e.message, bad: true);
    } catch (_) {
      _snack('Could not reach the SMS gateway.', bad: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String msg, {bool bad = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
          content: Text(msg),
          backgroundColor: bad ? AppColors.danger : null));
  }

  Future<void> _save({bool? enabled}) async {
    setState(() => _busy = true);
    try {
      await ref.read(systemRepositoryProvider).updateGraceReminderConfig(
            enabled: enabled,
            senderId: _sender.text.trim().isEmpty ? null : _sender.text.trim(),
            cadenceDays: int.tryParse(_cadence.text.trim()),
          );
      ref.invalidate(graceConfigProvider);
      ref.invalidate(graceDueProvider);
      _snack('Saved.');
    } on ApiException catch (e) {
      _snack(e.message, bad: true);
    } catch (_) {
      _snack('Could not save.', bad: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendTest() async {
    final phone = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final c = TextEditingController();
        return AlertDialog(
          title: const Text('Send a test message'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Sends the recurring message, with sample figures, to one '
                'number. This is the only way to prove the sender ID is '
                'registered with the active provider.',
                style: TextStyle(fontSize: 13, height: 1.4),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: c,
                autofocus: true,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                    labelText: 'Phone number', hintText: '0244000000'),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, c.text.trim()),
                child: const Text('Send')),
          ],
        );
      },
    );
    if (phone == null || phone.isEmpty) return;
    setState(() => _busy = true);
    try {
      final r = await ref.read(systemRepositoryProvider).testGraceReminder(phone);
      ref.invalidate(graceLogProvider);
      _snack('Sent (${r.parts} part${r.parts == 1 ? '' : 's'}).');
    } on ApiException catch (e) {
      _snack(e.message, bad: true);
    } catch (_) {
      _snack('Could not send the test.', bad: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runSweep() async {
    setState(() => _busy = true);
    try {
      final r = await ref.read(systemRepositoryProvider).runGraceSweep();
      ref.invalidate(graceDueProvider);
      ref.invalidate(graceLogProvider);
      _snack(r.enabled
          ? '${r.sent} sent, ${r.failed} failed, ${r.skipped} skipped.'
          : 'Reminders are switched off — nothing was sent.');
    } on ApiException catch (e) {
      _snack(e.message, bad: true);
    } catch (_) {
      _snack('Could not run the sweep.', bad: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(graceConfigProvider);
    return AppCard(
      child: AsyncValueView<GraceReminderConfig>(
        value: async,
        onRetry: () => ref.invalidate(graceConfigProvider),
        data: (cfg) {
          if (!_seeded) {
            _sender.text = cfg.senderId;
            _cadence.text = '${cfg.cadenceDays}';
            _seeded = true;
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SectionTitle(
                'Grace-period reminders',
                subtitle:
                    'Texts the owner of every store whose trial or subscription '
                    'has ended, while access is still running on grace.',
                trailing: Switch(
                  value: cfg.enabled,
                  onChanged: _busy ? null : (v) => _save(enabled: v),
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.start,
                children: [
                  SizedBox(
                    width: 180,
                    child: TextField(
                      controller: _sender,
                      maxLength: 11,
                      decoration: const InputDecoration(
                        labelText: 'Sender ID',
                        helperText: 'Max 11 chars',
                        counterText: '',
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 150,
                    child: TextField(
                      controller: _cadence,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(
                        labelText: 'Send every',
                        suffixText: 'days',
                        helperText: 'Plus the last day',
                      ),
                    ),
                  ),
                ],
              ),
              // The one thing no code can check: a sender ID has to be
              // registered with whichever provider is live, and an unregistered
              // one fails as "the message never arrived".
              const SizedBox(height: 4),
              if (_probe == null)
                const _Hint(
                  'The sender ID must be registered with the SMS provider that is '
                  'currently active (System → Providers). Use "Check gateway" '
                  'before you switch this on — it verifies the key and the sender '
                  'without spending an SMS.',
                )
              else
                _GatewayResult(probe: _probe!),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  FilledButton(
                      onPressed: _busy ? null : () => _save(),
                      child: const Text('Save settings')),
                  OutlinedButton.icon(
                      onPressed: _busy ? null : _checkGateway,
                      icon: const Icon(Icons.wifi_tethering_rounded, size: 17),
                      label: const Text('Check gateway')),
                  OutlinedButton.icon(
                      onPressed: _busy ? null : _sendTest,
                      icon: const Icon(Icons.sms_outlined, size: 17),
                      label: const Text('Send a test')),
                  OutlinedButton.icon(
                      onPressed: _busy ? null : _runSweep,
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: const Text('Run now')),
                ],
              ),
              if (cfg.updatedAt != null) ...[
                const SizedBox(height: 10),
                Text(
                  'Last changed ${Formatters.dateTime(cfg.updatedAt!)}'
                  '${cfg.updatedBy != null ? ' by ${cfg.updatedBy}' : ''}',
                  style: const TextStyle(
                      fontSize: 11.5, color: AppColors.charcoal400),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// The gateway answer, split into the two things that fail independently: the
/// KEY (does the provider accept us at all) and the SENDER (does it know the
/// name we are sending as). Reporting them together as one red "failed" is what
/// made the first real failure take an afternoon to read.
class _GatewayResult extends StatelessWidget {
  const _GatewayResult({required this.probe});
  final GraceGatewayProbe probe;

  @override
  Widget build(BuildContext context) {
    final senderBad = probe.ok && !probe.senderMatches;
    final tone = !probe.ok
        ? AppColors.danger
        : senderBad
            ? AppColors.warning
            : AppColors.success;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tone.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                  !probe.ok
                      ? Icons.error_outline_rounded
                      : senderBad
                          ? Icons.warning_amber_rounded
                          : Icons.check_circle_outline_rounded,
                  size: 17,
                  color: tone),
              const SizedBox(width: 8),
              Expanded(
                child: Text(probe.message,
                    style: TextStyle(
                        fontSize: 12.5, height: 1.4, fontWeight: FontWeight.w600, color: tone)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              _kv('Active provider', probe.provider),
              _kv('Sending as', probe.senderId),
              _kv('Provider has on file', probe.registeredSenderId ?? 'none'),
              if (probe.balance != null) _kv('Credits', '${probe.balance}'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) => Text.rich(
        TextSpan(
          text: '$k: ',
          style: const TextStyle(fontSize: 11.5, color: AppColors.charcoal500),
          children: [
            TextSpan(
                text: v,
                style: const TextStyle(
                    fontWeight: FontWeight.w700, color: AppColors.charcoal800)),
          ],
        ),
      );
}

class _Hint extends StatelessWidget {
  const _Hint(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.info_outline_rounded,
            size: 15, color: AppColors.charcoal400),
        const SizedBox(width: 7),
        Expanded(
          child: Text(text,
              style: const TextStyle(
                  fontSize: 12, height: 1.4, color: AppColors.charcoal500)),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 2. Stores in grace.
// ---------------------------------------------------------------------------

class _DueCard extends ConsumerStatefulWidget {
  const _DueCard();

  @override
  ConsumerState<_DueCard> createState() => _DueCardState();
}

class _DueCardState extends ConsumerState<_DueCard> {
  String? _sending;

  void _snack(String msg, {bool bad = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
          content: Text(msg),
          backgroundColor: bad ? AppColors.danger : null));
  }

  Future<void> _send(GraceDueStore s) async {
    setState(() => _sending = s.tenantId);
    try {
      final r = await ref.read(systemRepositoryProvider).sendGraceReminder(s.tenantId);
      ref.invalidate(graceDueProvider);
      ref.invalidate(graceLogProvider);
      _snack(switch (r.status) {
        'SENT' => 'Sent to ${s.name}.',
        'SKIPPED' => 'Nothing sent: ${_reasonText(r.reason)}',
        _ => 'Failed: ${_reasonText(r.reason)}',
      }, bad: r.status != 'SENT');
    } on ApiException catch (e) {
      _snack(e.message, bad: true);
    } catch (_) {
      _snack('Could not send.', bad: true);
    } finally {
      if (mounted) setState(() => _sending = null);
    }
  }

  /// The "cancel" a human actually wants. You cannot unsend an SMS and there is
  /// no queue to pull one out of, so cancelling means silencing what has not
  /// gone yet — and the sheet says which of the two silences it is.
  Future<void> _mute(GraceDueStore s) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Stop chasing ${s.name}',
                      style: AppTypography.display(size: 17)),
                  const SizedBox(height: 4),
                  const Text(
                    'Messages already sent cannot be recalled. This silences the '
                    'ones still to come — including the final-day warning.',
                    style: TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        color: AppColors.charcoal500),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            ListTile(
              leading: const Icon(Icons.snooze_rounded),
              title: const Text('Pause for 3 days'),
              subtitle: const Text('They said they will pay shortly'),
              onTap: () => Navigator.pop(ctx, 'days3'),
            ),
            ListTile(
              leading: const Icon(Icons.pause_circle_outline_rounded),
              title: const Text('Pause for the rest of this grace period'),
              subtitle: Text(s.graceEndsAt != null
                  ? 'No more reminders before ${Formatters.date(s.graceEndsAt!)}'
                  : 'No more reminders for this lapse'),
              onTap: () => Navigator.pop(ctx, 'grace'),
            ),
            ListTile(
              leading: const Icon(Icons.block_rounded, color: AppColors.danger),
              title: const Text('Never send reminders to this store'),
              // The distinction that matters: a pause is about this bill, an
              // exclusion is about the store — so only one of them survives a
              // renewal, and staff must be told which they are choosing.
              subtitle: const Text(
                  'A standing arrangement — stays off after they renew'),
              onTap: () => Navigator.pop(ctx, 'exclude'),
            ),
          ],
        ),
      ),
    );
    if (choice == null) return;

    setState(() => _sending = s.tenantId);
    try {
      final repo = ref.read(systemRepositoryProvider);
      switch (choice) {
        case 'days3':
          await repo.muteGraceReminders(s.tenantId,
              until: DateTime.now().add(const Duration(days: 3)));
        case 'grace':
          await repo.muteGraceReminders(s.tenantId, forRestOfGrace: true);
        case 'exclude':
          await repo.muteGraceReminders(s.tenantId, excluded: true);
      }
      ref.invalidate(graceDueProvider);
      _snack(choice == 'exclude'
          ? '${s.name} will not be sent reminders.'
          : 'Reminders paused for ${s.name}.');
    } on ApiException catch (e) {
      _snack(e.message, bad: true);
    } catch (_) {
      _snack('Could not pause reminders.', bad: true);
    } finally {
      if (mounted) setState(() => _sending = null);
    }
  }

  Future<void> _unmute(GraceDueStore s) async {
    setState(() => _sending = s.tenantId);
    try {
      await ref.read(systemRepositoryProvider).unmuteGraceReminders(s.tenantId);
      ref.invalidate(graceDueProvider);
      _snack('Reminders resumed for ${s.name}.');
    } on ApiException catch (e) {
      _snack(e.message, bad: true);
    } catch (_) {
      _snack('Could not resume reminders.', bad: true);
    } finally {
      if (mounted) setState(() => _sending = null);
    }
  }

  Future<void> _copyLink(GraceDueStore s) async {
    try {
      final url = await ref.read(systemRepositoryProvider).renewalLink(s.tenantId);
      await Clipboard.setData(ClipboardData(text: url));
      _snack('Renewal link copied.');
    } on ApiException catch (e) {
      _snack(e.message, bad: true);
    } catch (_) {
      _snack('Could not get the link.', bad: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(graceDueProvider);
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SectionTitle(
            'Stores in grace now',
            subtitle: 'Past their end date, still running. Access pauses when '
                'the grace period runs out.',
            trailing: IconButton(
              tooltip: 'Refresh',
              icon: const Icon(Icons.refresh_rounded, size: 19),
              onPressed: () => ref.invalidate(graceDueProvider),
            ),
          ),
          const SizedBox(height: 6),
          AsyncValueView<List<GraceDueStore>>(
            value: async,
            onRetry: () => ref.invalidate(graceDueProvider),
            isEmpty: (rows) => rows.isEmpty,
            empty: const Padding(
              padding: EdgeInsets.symmetric(vertical: 22),
              child: Center(
                child: Text('No store is in its grace period.',
                    style: TextStyle(
                        fontSize: 13.5, color: AppColors.charcoal500)),
              ),
            ),
            data: (rows) => Column(
              children: [
                for (final s in rows) _DueRow(
                  store: s,
                  sending: _sending == s.tenantId,
                  onSend: () => _send(s),
                  onCopyLink: () => _copyLink(s),
                  onMute: () => _mute(s),
                  onUnmute: () => _unmute(s),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _reasonText(String? reason) => switch (reason) {
      'no_phone_number' => 'no phone number on file for this store',
      'no_renewal_price' => 'no renewal price set on its subscription line',
      'sent_today' => 'a reminder already went out today',
      'not_due_yet' => 'not due yet under the current cadence',
      'gateway_unavailable' => 'the platform SMS gateway is not usable',
      'provider_rejected' => 'the SMS provider rejected the message',
      'already_blocked' => 'access is already paused',
      'muted' => 'reminders are paused for this store',
      'excluded' => 'this store is never sent reminders',
      'not_expired' => 'the store is still paid up',
      _ => reason ?? 'unknown',
    };

class _DueRow extends StatelessWidget {
  const _DueRow({
    required this.store,
    required this.sending,
    required this.onSend,
    required this.onCopyLink,
    required this.onMute,
    required this.onUnmute,
  });

  final GraceDueStore store;
  final bool sending;
  final VoidCallback onSend;
  final VoidCallback onCopyLink;
  final VoidCallback onMute;
  final VoidCallback onUnmute;

  @override
  Widget build(BuildContext context) {
    final blocked = store.blockedBy != null;
    final muted = store.muted;
    final days = store.daysLeft ?? 0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(store.name,
                        style: const TextStyle(
                            fontSize: 14.5, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(
                      [
                        store.mode == 'TRIAL' ? 'Trial' : 'Subscription',
                        if (store.onExtension) 'on extension',
                        if (store.graceEndsAt != null)
                          'pauses ${Formatters.date(store.graceEndsAt!)}',
                        if (store.lastSentAt != null)
                          'last texted ${Formatters.date(store.lastSentAt!)}'
                        else
                          'never texted',
                      ].join(' · '),
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.charcoal500),
                    ),
                  ],
                ),
              ),
              StatusChip(
                muted
                    ? (store.excluded ? 'Never' : 'Paused')
                    : days <= 0
                        ? 'Last day'
                        : '$days day${days == 1 ? '' : 's'} left',
                tone: muted
                    ? StatusTone.neutral
                    : days <= 1
                        ? StatusTone.danger
                        : StatusTone.warning,
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Copy renewal link',
                icon: const Icon(Icons.link_rounded, size: 18),
                onPressed: onCopyLink,
              ),
              IconButton(
                tooltip: muted ? 'Resume reminders' : 'Stop chasing this store',
                icon: Icon(
                    muted
                        ? Icons.notifications_active_outlined
                        : Icons.notifications_off_outlined,
                    size: 18,
                    color: muted ? AppColors.brand600 : AppColors.charcoal500),
                onPressed: muted ? onUnmute : onMute,
              ),
              SizedBox(
                width: 96,
                child: sending
                    ? const Center(
                        child: SizedBox(
                            height: 16,
                            width: 16,
                            child: CircularProgressIndicator(strokeWidth: 2)))
                    // Send-now is disabled while silenced: the server refuses it
                    // anyway, so a live button would only ever be a dead end.
                    : OutlinedButton(
                        onPressed: blocked || muted ? null : onSend,
                        style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact),
                        child: const Text('Send now',
                            style: TextStyle(fontSize: 12.5)),
                      ),
              ),
            ],
          ),
          // A silence is a decision someone made, so it reads as a neutral
          // note and takes precedence over the "unreachable" warning — telling
          // staff to go add a phone number for a store they chose not to chase
          // would be nagging about the wrong thing.
          if (muted) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: AppColors.charcoal50,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.charcoal100),
              ),
              child: Row(
                children: [
                  const Icon(Icons.notifications_off_outlined,
                      size: 15, color: AppColors.charcoal500),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      [
                        store.excluded
                            ? 'Never sent reminders — a standing arrangement '
                                'that stays off after they renew.'
                            : store.mutedUntil != null
                                ? 'Paused until '
                                    '${Formatters.dateTime(store.mutedUntil!)}. '
                                    'The final-day warning is paused too.'
                                : 'Paused for this grace period. The final-day '
                                    'warning is paused too.',
                        if (store.muteReason != null) '"${store.muteReason}"',
                        if (store.mutedBy != null) 'by ${store.mutedBy}',
                      ].join(' '),
                      style: const TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: AppColors.charcoal600),
                    ),
                  ),
                ],
              ),
            ),
          ]
          // The reason this store will get nothing at all — the single most
          // useful line on the page, so it is stated in full, not as a code.
          else if (blocked) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: AppColors.danger.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(8),
                border:
                    Border.all(color: AppColors.danger.withValues(alpha: 0.25)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.warning_amber_rounded,
                      size: 15, color: AppColors.danger),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      store.blockedBy == 'no_phone_number'
                          // Name BOTH places, and the shop's own page first:
                          // that is where a number actually turns out to be,
                          // and pointing only at System → Stores sent staff
                          // looking for a field no store has ever filled in.
                          ? 'No usable phone number — this store will get NO '
                              'warning before its access is paused. Add one in '
                              "the store's Settings → Store information, or on "
                              'System → Stores. (A number with the wrong number '
                              'of digits counts as missing.)'
                          : 'No renewal price on its subscription line — the '
                              'payment link would not work, so nothing is sent. '
                              'Set a monthly price above.',
                      style: const TextStyle(
                          fontSize: 12, height: 1.35, color: AppColors.danger),
                    ),
                  ),
                ],
              ),
            ),
          ] else if (store.phone != null) ...[
            const SizedBox(height: 4),
            Text('Texts ${store.phone} (${store.recipientSource})',
                style: const TextStyle(
                    fontSize: 11.5, color: AppColors.charcoal400)),
          ],
          const Divider(height: 18),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 3. The message.
// ---------------------------------------------------------------------------

class _TemplateCard extends ConsumerStatefulWidget {
  const _TemplateCard();

  @override
  ConsumerState<_TemplateCard> createState() => _TemplateCardState();
}

class _TemplateCardState extends ConsumerState<_TemplateCard> {
  final _template = TextEditingController();
  final _final = TextEditingController();
  bool _seeded = false;
  bool _busy = false;

  @override
  void dispose() {
    _template.dispose();
    _final.dispose();
    super.dispose();
  }

  void _snack(String msg, {bool bad = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
          content: Text(msg),
          backgroundColor: bad ? AppColors.danger : null));
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      await ref.read(systemRepositoryProvider).updateGraceReminderConfig(
            template: _template.text.trim(),
            finalTemplate: _final.text.trim(),
          );
      ref.invalidate(graceConfigProvider);
      _snack('Message saved.');
    } on ApiException catch (e) {
      _snack(e.message, bad: true);
    } catch (_) {
      _snack('Could not save the message.', bad: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(graceConfigProvider);
    return AppCard(
      child: AsyncValueView<GraceReminderConfig>(
        value: async,
        onRetry: () => ref.invalidate(graceConfigProvider),
        data: (cfg) {
          if (!_seeded) {
            _template.text = cfg.template;
            _final.text = cfg.finalTemplate;
            _seeded = true;
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const _SectionTitle(
                'The message',
                subtitle: 'What the owner reads. Every reminder must carry '
                    '{link} — without it there is nothing for them to do.',
              ),
              const SizedBox(height: 12),
              const _Placeholders(),
              const SizedBox(height: 14),
              _MessageField(
                controller: _template,
                label: 'Every few days, while in grace',
                onChanged: () => setState(() {}),
              ),
              const SizedBox(height: 16),
              _MessageField(
                controller: _final,
                label: 'On the last day of grace',
                onChanged: () => setState(() {}),
              ),
              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton(
                    onPressed: _busy ? null : _save,
                    child: const Text('Save message')),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Placeholders extends StatelessWidget {
  const _Placeholders();

  @override
  Widget build(BuildContext context) {
    const items = {
      '{store}': 'store name',
      '{plan}': '"trial" / "subscription"',
      '{expiry}': 'the date it ended',
      '{graceEnds}': 'the date access pauses',
      '{daysLeft}': 'days until it pauses',
      '{amount}': 'renewal amount',
      '{link}': 'the payment link',
    };
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final e in items.entries)
          Tooltip(
            message: e.value,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.charcoal50,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: AppColors.charcoal100),
              ),
              child: Text(e.key,
                  style: AppTypography.mono(size: 11.5)
                      .copyWith(color: AppColors.charcoal700)),
            ),
          ),
      ],
    );
  }
}

/// A message field that shows what the edit COSTS. The part count and encoding
/// are live because a single "₵" or curly quote silently re-encodes the whole
/// message as UCS-2 and cuts the budget from 160 characters to 70.
class _MessageField extends StatelessWidget {
  const _MessageField({
    required this.controller,
    required this.label,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String label;
  final VoidCallback onChanged;

  static bool _isGsm7(String s) =>
      !RegExp(r'[^\x20-\x7E\n\r@£$¥èéùìòÇØøÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉÄÖÑÜ§¿äöñüà]')
          .hasMatch(s);

  @override
  Widget build(BuildContext context) {
    final text = controller.text;
    final gsm7 = _isGsm7(text);
    final per = gsm7 ? 160 : 70;
    final perConcat = gsm7 ? 153 : 67;
    final parts = text.isEmpty
        ? 0
        : (text.length <= per ? 1 : (text.length / perConcat).ceil());
    final hasLink = text.contains('{link}');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: controller,
          maxLines: 3,
          onChanged: (_) => onChanged(),
          decoration: InputDecoration(
            labelText: label,
            alignLabelWithHint: true,
            errorText: hasLink ? null : 'Must include {link}',
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Text(
              '${text.length} chars · $parts SMS part${parts == 1 ? '' : 's'}'
              ' · ${gsm7 ? 'GSM-7' : 'UCS-2'}',
              style: TextStyle(
                fontSize: 11.5,
                color: gsm7 ? AppColors.charcoal500 : AppColors.warning,
              ),
            ),
            if (!gsm7) ...[
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'A special character has forced Unicode — only 70 chars per '
                  'part, so this costs more than twice as much to send.',
                  style: TextStyle(fontSize: 11.5, color: AppColors.warning),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 4. The log.
// ---------------------------------------------------------------------------

class _LogCard extends ConsumerWidget {
  const _LogCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(graceLogProvider);
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SectionTitle(
            'Messages sent',
            subtitle: 'Every decision, including the stores that were passed '
                'over and why.',
            trailing: IconButton(
              tooltip: 'Refresh',
              icon: const Icon(Icons.refresh_rounded, size: 19),
              onPressed: () => ref.invalidate(graceLogProvider),
            ),
          ),
          const SizedBox(height: 6),
          AsyncValueView<List<GraceLogRow>>(
            value: async,
            onRetry: () => ref.invalidate(graceLogProvider),
            isEmpty: (rows) => rows.isEmpty,
            empty: const Padding(
              padding: EdgeInsets.symmetric(vertical: 22),
              child: Center(
                child: Text('Nothing has been sent yet.',
                    style: TextStyle(
                        fontSize: 13.5, color: AppColors.charcoal500)),
              ),
            ),
            data: (rows) => Column(
              children: [for (final r in rows) _LogRow(row: r)],
            ),
          ),
        ],
      ),
    );
  }
}

class _LogRow extends ConsumerStatefulWidget {
  const _LogRow({required this.row});
  final GraceLogRow row;

  @override
  ConsumerState<_LogRow> createState() => _LogRowState();
}

class _LogRowState extends ConsumerState<_LogRow> {
  bool _checking = false;
  String? _delivery;
  String? _deliveryError;

  GraceLogRow get row => widget.row;
  String? get delivery => _delivery ?? row.deliveryStatus;

  /// "Submitted", never "Sent". The provider accepting a message is not the
  /// same event as a phone ringing, and the whole point of this feature is that
  /// somebody hears about their bill — so the word that promises delivery is
  /// reserved for a delivery report that says so.
  String get _statusLabel => switch (row.status) {
        'SENT' => 'Submitted',
        'SKIPPED' => 'Not sent',
        _ => row.status.toLowerCase(),
      };

  StatusTone get _tone => switch (row.status) {
        // Submitted is not success. It goes green only once the provider's
        // delivery report says DELIVERED.
        'SENT' => switch (delivery) {
            'DELIVERED' => StatusTone.success,
            'FAILED' => StatusTone.danger,
            _ => StatusTone.info,
          },
        'FAILED' => StatusTone.danger,
        _ => StatusTone.neutral,
      };

  Future<void> _check() async {
    setState(() => _checking = true);
    try {
      final r = await ref.read(systemRepositoryProvider).checkGraceDelivery(row.id);
      if (mounted) {
        setState(() {
          _delivery = r.deliveryStatus;
          _deliveryError = r.deliveryError;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _deliveryError = e.message);
    } catch (_) {
      if (mounted) setState(() => _deliveryError = 'Could not reach the provider.');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 10),
      shape: const Border(),
      collapsedShape: const Border(),
      title: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(row.tenantName,
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(
                  [
                    if (row.createdAt != null) Formatters.dateTime(row.createdAt!),
                    if (row.kind != null) row.kind!.toLowerCase(),
                    if (row.trigger == 'MANUAL') 'sent by hand',
                    if (row.trigger == 'TEST') 'test',
                    if (row.phone != null) row.phone!,
                    if (row.parts != null) '${row.parts} part${row.parts == 1 ? '' : 's'}',
                  ].join(' · '),
                  style: const TextStyle(
                      fontSize: 11.5, color: AppColors.charcoal500),
                ),
              ],
            ),
          ),
          if (delivery != null) ...[
            StatusChip(
              switch (delivery) {
                'DELIVERED' => 'Delivered',
                'FAILED' => 'Not delivered',
                'PENDING' => 'In flight',
                _ => 'Unknown',
              },
              tone: switch (delivery) {
                'DELIVERED' => StatusTone.success,
                'FAILED' => StatusTone.danger,
                _ => StatusTone.neutral,
              },
            ),
            const SizedBox(width: 6),
          ],
          StatusChip(_statusLabel, tone: _tone),
        ],
      ),
      children: [
        if (row.status == 'SENT') ...[
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _checking ? null : _check,
                icon: _checking
                    ? const SizedBox(
                        height: 13,
                        width: 13,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.fact_check_outlined, size: 16),
                label: const Text('Check delivery',
                    style: TextStyle(fontSize: 12.5)),
                style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  delivery == null
                      // The distinction this whole panel exists to make.
                      ? 'The provider accepted this message. Whether it arrived '
                          'is a separate question — ask it here.'
                      : switch (delivery) {
                          'DELIVERED' => 'The provider confirms it was delivered.',
                          'FAILED' => 'The provider says it was NOT delivered. '
                              'Usually no SMS credit, or a sender ID the route '
                              'will not carry.',
                          'PENDING' => 'Still in flight — check again shortly.',
                          _ => 'The provider gave no verdict.',
                        },
                  style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: delivery == 'FAILED'
                          ? AppColors.danger
                          : AppColors.charcoal600),
                ),
              ),
            ],
          ),
          if (_deliveryError != null) ...[
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(_deliveryError!,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.danger)),
            ),
          ],
          const SizedBox(height: 8),
        ],
        if (row.reason != null)
          Align(
            alignment: Alignment.centerLeft,
            child: Text('Reason: ${_reasonText(row.reason)}',
                style: const TextStyle(
                    fontSize: 12.5, color: AppColors.charcoal600)),
          ),
        if (row.errorMessage != null) ...[
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(row.errorMessage!,
                style:
                    const TextStyle(fontSize: 12.5, color: AppColors.danger)),
          ),
        ],
        if (row.message != null) ...[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: AppColors.charcoal50,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(row.message!,
                style: const TextStyle(fontSize: 12.5, height: 1.4)),
          ),
        ],
      ],
    );
  }
}
