import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../sms/data/sms_repository.dart';
import '../application/acting_tenant_controller.dart';
import '../data/system_repository.dart';
import 'requires_store.dart';

/// System-console WhatsApp (waapi) surface — three cards:
///  1. the platform-wide gateway (token, enable, prices),
///  2. the acting tenant's instance (provision / connection status / logout),
///  3. the acting tenant's price + anti-ban overrides.
///
/// The owner-side pairing (QR scan, routing toggles) stays on the tenant's SMS
/// page — this tab is the platform-staff half. All per-tenant cards target the
/// picked tenant via the acting-tenant header automatically.
class WhatsappTab extends ConsumerWidget {
  const WhatsappTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bundle = ref.watch(whatsappAdminProvider);
    // The central gateway card is platform-wide; the instance + overrides
    // cards manage ONE store, so they gate on a picked store (no home store).
    final acting = ref.watch(actingTenantControllerProvider).valueOrNull;

    return AsyncValueView(
      value: bundle,
      onRetry: () => ref.invalidate(whatsappAdminProvider),
      data: (data) => ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        children: [
          _GatewayCard(bundle: data),
          const SizedBox(height: 20),
          if (acting == null)
            const SizedBox(
              height: 320,
              child: RequiresStore(child: SizedBox.shrink()),
            )
          else ...[
            _InstanceCard(bundle: data),
            const SizedBox(height: 20),
            _CostCard(bundle: data),
            const SizedBox(height: 12),
            const Text(
              'The shop owner connects their own number (QR scan) and chooses '
              'WhatsApp routing from their SMS page — those are their actions, '
              'not the platform\'s.',
              style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
          ],
        ],
      ),
    );
  }
}

void _snackOf(BuildContext context, String message, {bool danger = false}) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: danger ? AppColors.danger : null));
}

InputDecoration _dec(String hint, {String? prefix}) => InputDecoration(
      isDense: true,
      hintText: hint,
      prefixText: prefix,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
    );

Widget _label(String text) => Text(text,
    style: const TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        color: AppColors.charcoal700));

/// ── 1. Central waapi gateway (platform-wide) ──
class _GatewayCard extends ConsumerStatefulWidget {
  const _GatewayCard({required this.bundle});

  final WhatsappAdminBundle bundle;

  @override
  ConsumerState<_GatewayCard> createState() => _GatewayCardState();
}

class _GatewayCardState extends ConsumerState<_GatewayCard> {
  final _token = TextEditingController();
  late final _resell =
      TextEditingController(text: widget.bundle.centralResellPrice.toString());
  late final _base = TextEditingController(
      text: widget.bundle.centralBaseCost > 0
          ? widget.bundle.centralBaseCost.toString()
          : '');
  bool? _enabledOverride;
  bool _obscure = true;
  bool _saving = false;

  @override
  void dispose() {
    _token.dispose();
    _resell.dispose();
    _base.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final resell = double.tryParse(_resell.text.trim());
    if (_resell.text.trim().isNotEmpty && (resell == null || resell < 0)) {
      _snackOf(context, 'Enter a valid resell price', danger: true);
      return;
    }
    final base = double.tryParse(_base.text.trim());
    setState(() => _saving = true);
    try {
      await ref.read(smsRepositoryProvider).updateWhatsappCentral(
            apiToken: _token.text.trim().isNotEmpty ? _token.text.trim() : null,
            isEnabled: _enabledOverride,
            resellPrice: resell,
            baseCost: base,
          );
      ref.invalidate(whatsappAdminProvider);
      ref.invalidate(messageCostsProvider);
      _token.clear();
      if (mounted) _snackOf(context, 'WhatsApp gateway saved');
    } on ApiException catch (e) {
      if (mounted) _snackOf(context, e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.bundle;
    final enabled = _enabledOverride ?? b.centralEnabled;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('Platform WhatsApp gateway (waapi)',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ),
              StatusChip(
                b.hasToken
                    ? (b.centralEnabled ? 'ENABLED' : 'DISABLED')
                    : 'NO TOKEN',
                tone: b.hasToken && b.centralEnabled
                    ? StatusTone.success
                    : StatusTone.warning,
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'Platform-wide, like the central SMS gateway: the waapi.app account '
            'every store\'s instance runs on. Unofficial WhatsApp — mind the '
            'anti-ban limits below before enabling bulk sends.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Expanded(child: Text('Enabled')),
              Switch(
                value: enabled,
                onChanged: (v) => setState(() => _enabledOverride = v),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _label('waapi API token'),
          const SizedBox(height: 6),
          TextField(
            controller: _token,
            obscureText: _obscure,
            style: AppTypography.mono(size: 13),
            decoration: _dec(
              b.hasToken
                  ? 'Saved (${b.maskedToken ?? '••••'}) — blank keeps it'
                  : 'waapi.app API token',
            ).copyWith(
              suffixIcon: IconButton(
                icon: Icon(
                    _obscure
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    size: 18),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label('Resell price (per message)'),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _resell,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      style: AppTypography.mono(size: 13),
                      decoration: _dec('e.g. 0.10', prefix: '₵ '),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label('Base cost (per message)'),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _base,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      style: AppTypography.mono(size: 13),
                      decoration: _dec('what waapi costs us', prefix: '₵ '),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: Text(_saving ? 'Saving…' : 'Save gateway'),
            ),
          ),
        ],
      ),
    );
  }
}

/// ── 2. This store's instance (provision / status / logout) ──
class _InstanceCard extends ConsumerStatefulWidget {
  const _InstanceCard({required this.bundle});

  final WhatsappAdminBundle bundle;

  @override
  ConsumerState<_InstanceCard> createState() => _InstanceCardState();
}

class _InstanceCardState extends ConsumerState<_InstanceCard> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action, String doneMessage) async {
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(whatsappAdminProvider);
      if (mounted) _snackOf(context, doneMessage);
    } on ApiException catch (e) {
      if (mounted) _snackOf(context, e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.bundle;
    final repo = ref.read(smsRepositoryProvider);
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text("This store's instance",
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ),
              if (b.provisioned)
                StatusChip(
                  b.connected
                      ? 'CONNECTED${b.connectedNumber != null ? ' · ${b.connectedNumber}' : ''}'
                      : (b.status ?? 'NOT CONNECTED'),
                  tone: b.connected ? StatusTone.success : StatusTone.warning,
                )
              else
                const StatusChip('NOT PROVISIONED', tone: StatusTone.neutral),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'One waapi instance = one connectable WhatsApp number for this '
            'store (~US\$10/month to the platform). After provisioning, the '
            'owner scans the pairing QR from their SMS page.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 12),
          // A Wrap, not a Row: three buttons do not fit one line on a phone.
          Wrap(
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!b.provisioned)
                FilledButton.icon(
                  onPressed: _busy || !b.hasToken
                      ? null
                      : () => _run(() async {
                            await repo.provisionWhatsapp();
                          }, 'Instance provisioned'),
                  icon: const Icon(Icons.add_circle_outline, size: 18),
                  label: const Text('Provision instance'),
                )
              else ...[
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _run(() async {
                            await repo.whatsappStatus();
                          }, 'Status refreshed'),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Refresh status'),
                ),
                const SizedBox(width: 10),
                // Needed once per store before the WhatsApp inbox receives
                // anything: moves the instance onto the secret webhook address.
                Tooltip(
                  message: 'Send this number\'s incoming messages to the store\'s Chat (WhatsApp inbox)',
                  child: OutlinedButton.icon(
                    key: const Key('wa-register-webhook'),
                    onPressed: _busy
                        ? null
                        : () => _run(() async {
                              await repo.registerWhatsappWebhook();
                            }, 'Incoming messages connected'),
                    icon: const Icon(Icons.call_received_rounded, size: 18),
                    label: const Text('Connect incoming'),
                  ),
                ),
                const SizedBox(width: 10),
                if (b.connected)
                  OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _run(() async {
                              await repo.whatsappLogout();
                            }, 'Number disconnected'),
                    style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.danger),
                    icon: const Icon(Icons.logout_rounded, size: 18),
                    label: const Text('Disconnect number'),
                  ),
              ],
            ],
          ),
          if (!b.hasToken) ...[
            const SizedBox(height: 8),
            const Text(
              'Save the platform gateway token above before provisioning.',
              style: TextStyle(fontSize: 12, color: AppColors.warning),
            ),
          ],
        ],
      ),
    );
  }
}

/// ── 3. This store's price + anti-ban overrides ──
class _CostCard extends ConsumerStatefulWidget {
  const _CostCard({required this.bundle});

  final WhatsappAdminBundle bundle;

  @override
  ConsumerState<_CostCard> createState() => _CostCardState();
}

class _CostCardState extends ConsumerState<_CostCard> {
  late final _price = TextEditingController(
      text: widget.bundle.resellPriceOverride?.toString() ?? '');
  late final _cap = TextEditingController(
      text: widget.bundle.dailyCapOverride?.toString() ?? '');
  late final _failRate = TextEditingController(
      text: widget.bundle.maxFailureRatePercent?.toString() ?? '');
  late final _quietStart = TextEditingController(
      text: widget.bundle.quietHoursStart?.toString() ?? '');
  late final _quietEnd = TextEditingController(
      text: widget.bundle.quietHoursEnd?.toString() ?? '');
  bool _saving = false;

  @override
  void dispose() {
    _price.dispose();
    _cap.dispose();
    _failRate.dispose();
    _quietStart.dispose();
    _quietEnd.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final priceText = _price.text.trim();
    final price = double.tryParse(priceText);
    if (priceText.isNotEmpty && (price == null || price < 0)) {
      _snackOf(context, 'Enter a valid price (or leave blank for central)',
          danger: true);
      return;
    }
    final capText = _cap.text.trim();
    final cap = int.tryParse(capText);
    final failText = _failRate.text.trim();
    final fail = double.tryParse(failText);
    final qsText = _quietStart.text.trim();
    final qeText = _quietEnd.text.trim();
    final qs = int.tryParse(qsText);
    final qe = int.tryParse(qeText);
    final quietProvided = qsText.isNotEmpty || qeText.isNotEmpty;
    if (quietProvided &&
        (qs == null || qe == null || qs < 0 || qs > 23 || qe < 0 || qe > 23)) {
      _snackOf(context, 'Quiet hours need both a start and end hour (0–23)',
          danger: true);
      return;
    }

    setState(() => _saving = true);
    try {
      await ref.read(smsRepositoryProvider).updateWhatsappCost(
            resellPriceOverride: price,
            clearResellPrice: priceText.isEmpty,
            dailyCapOverride: cap,
            clearDailyCap: capText.isEmpty,
            maxFailureRatePercent: fail,
            clearMaxFailureRate: failText.isEmpty,
            quietHours:
                quietProvided ? (start: qs!, end: qe!) : null,
            clearQuietHours: !quietProvided,
          );
      ref.invalidate(whatsappAdminProvider);
      ref.invalidate(messageCostsProvider);
      if (mounted) _snackOf(context, 'WhatsApp overrides saved');
    } on ApiException catch (e) {
      if (mounted) _snackOf(context, e.detailedMessage, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final central = widget.bundle.centralResellPrice;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Store price & anti-ban overrides',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text(
            'Per-store knobs. Blank = the central price / the library\'s safe '
            'defaults (warm-up ramp, pacing, failure auto-pause). Saving with a '
            'field blank clears its override.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label('Price (per message)'),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _price,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      style: AppTypography.mono(size: 13),
                      decoration: _dec(
                          'Blank = central (₵${central.toStringAsFixed(2)})',
                          prefix: '₵ '),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label('Daily send cap'),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _cap,
                      keyboardType: TextInputType.number,
                      style: AppTypography.mono(size: 13),
                      decoration: _dec('Blank = default ramp'),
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
                    _label('Auto-pause failure rate (%)'),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _failRate,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      style: AppTypography.mono(size: 13),
                      decoration: _dec('Blank = default'),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label('Quiet hours (send window)'),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _quietStart,
                            keyboardType: TextInputType.number,
                            style: AppTypography.mono(size: 13),
                            decoration: _dec('from (0–23)'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: _quietEnd,
                            keyboardType: TextInputType.number,
                            style: AppTypography.mono(size: 13),
                            decoration: _dec('to (0–23)'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: Text(_saving ? 'Saving…' : 'Save overrides'),
            ),
          ),
        ],
      ),
    );
  }
}
