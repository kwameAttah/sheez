import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/enums.dart';
import '../../../models/sms.dart';
import '../../auth/application/auth_controller.dart';
import '../data/sms_repository.dart';

/// Owner-facing WhatsApp channel card: connect the shop's own number (QR), see
/// connection status, and toggle whether order/transactional messages go over
/// WhatsApp instead of SMS. Hidden entirely when the platform hasn't enabled the
/// WhatsApp gateway. A SYSTEM_ADMIN additionally gets a "Provision" button for a
/// store that has no waapi instance yet. Rendered on the tenant Settings page
/// (and reusable anywhere the shop configures messaging).
class WhatsappConnectionCard extends ConsumerStatefulWidget {
  const WhatsappConnectionCard({super.key});

  @override
  ConsumerState<WhatsappConnectionCard> createState() =>
      _WhatsappConnectionCardState();
}

class _WhatsappConnectionCardState
    extends ConsumerState<WhatsappConnectionCard> {
  bool _busy = false;

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _toggleTransactional(bool value) async {
    setState(() => _busy = true);
    try {
      await ref
          .read(smsRepositoryProvider)
          .updateWhatsappToggles(whatsappTransactionalEnabled: value);
      ref.invalidate(smsConfigProvider);
      _snack(value
          ? 'Order messages will now be sent over WhatsApp'
          : 'Order messages will be sent over SMS');
    } on ApiException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    setState(() => _busy = true);
    try {
      await ref.read(smsRepositoryProvider).whatsappLogout();
      ref.invalidate(smsConfigProvider);
    } on ApiException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _provision() async {
    setState(() => _busy = true);
    try {
      await ref.read(smsRepositoryProvider).provisionWhatsapp();
      ref.invalidate(smsConfigProvider);
      _snack('WhatsApp provisioned — connect a number to start sending');
    } on ApiException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connect() async {
    await showDialog<void>(
      context: context,
      builder: (_) => const _WhatsappQrDialog(),
    );
    ref.invalidate(smsConfigProvider);
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(smsConfigProvider);
    final isSysAdmin =
        ref.watch(authControllerProvider).valueOrNull?.user?.role ==
            UserRole.systemAdmin;
    return config.maybeWhen(
      orElse: () => const SizedBox.shrink(),
      data: (c) {
        // Only shops whose platform has the WhatsApp gateway configured see this.
        if (!c.whatsappPlatformEnabled) return const SizedBox.shrink();

        final connected = c.whatsappConnected;
        return AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.chat_rounded,
                      color: Color(0xFF25D366), size: 20),
                  const SizedBox(width: 8),
                  Text('WhatsApp', style: AppTypography.display(size: 16)),
                  const Spacer(),
                  StatusChip(
                    connected ? 'Connected' : 'Not connected',
                    tone: connected ? StatusTone.success : StatusTone.neutral,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (!c.whatsappProvisioned)
                if (isSysAdmin) ...[
                  const Text(
                    'Provision a WhatsApp instance for this store, then connect a '
                    'number below. (Uses one waapi instance — platform-billed.)',
                    style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed: _busy ? null : _provision,
                    icon: const Icon(Icons.add_link_rounded, size: 18),
                    label: const Text('Provision WhatsApp'),
                  ),
                ] else
                  const Text(
                    'WhatsApp isn\'t set up for your store yet. Ask support to '
                    'enable it, then connect your number here.',
                    style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
                  )
              else if (!connected) ...[
                const Text(
                  'Connect your WhatsApp number to send order confirmations and '
                  'campaigns over WhatsApp.',
                  style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: _busy ? null : _connect,
                  icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                  label: const Text('Connect number'),
                ),
              ] else ...[
                Text(
                  'Connected as ${c.whatsappConnectedNumber ?? 'your number'}.',
                  style: const TextStyle(
                      fontSize: 13, color: AppColors.charcoal500),
                ),
                const SizedBox(height: 6),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Send order messages via WhatsApp'),
                  subtitle: Text(
                    'Order confirmations, receipts and delivery updates go over '
                    'WhatsApp instead of SMS (GHS ${c.whatsappResellPrice.toStringAsFixed(2)}/message).',
                    style: const TextStyle(fontSize: 12),
                  ),
                  value: c.whatsappTransactionalEnabled,
                  onChanged: _busy ? null : _toggleTransactional,
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _busy ? null : _disconnect,
                    icon: const Icon(Icons.logout_rounded, size: 16),
                    label: const Text('Disconnect'),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Shows the pairing QR and polls the connection status every few seconds,
/// closing itself the moment the number connects.
class _WhatsappQrDialog extends ConsumerStatefulWidget {
  const _WhatsappQrDialog();

  @override
  ConsumerState<_WhatsappQrDialog> createState() => _WhatsappQrDialogState();
}

class _WhatsappQrDialogState extends ConsumerState<_WhatsappQrDialog> {
  WhatsappQr? _qr;
  String? _error;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _checkStatus());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final qr = await ref.read(smsRepositoryProvider).whatsappQr();
      if (!mounted) return;
      if (qr.connected) {
        Navigator.of(context).pop();
        return;
      }
      setState(() => _qr = qr);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _checkStatus() async {
    try {
      final s = await ref.read(smsRepositoryProvider).whatsappStatus();
      if (!mounted) return;
      if (s.connected) {
        Navigator.of(context).pop();
      }
    } catch (_) {
      // transient — keep polling
    }
  }

  /// Decode a data-URI / base64 QR image to bytes; null if it isn't an image.
  Uint8List? _decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    var data = raw;
    final marker = data.indexOf('base64,');
    if (marker != -1) data = data.substring(marker + 'base64,'.length);
    try {
      return base64Decode(data);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _decode(_qr?.qr);
    return AlertDialog(
      title: const Text('Connect WhatsApp'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Open WhatsApp on the shop\'s phone → Settings → Linked devices → '
            'Link a device, then scan this code.',
            style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 16),
          if (_error != null)
            Text(_error!, style: const TextStyle(color: AppColors.danger))
          else if (bytes != null)
            Image.memory(bytes, width: 240, height: 240)
          else
            const SizedBox(
              width: 240,
              height: 240,
              child: Center(child: CircularProgressIndicator()),
            ),
          const SizedBox(height: 12),
          const Text('Waiting for you to scan…',
              style: TextStyle(fontSize: 12, color: AppColors.charcoal500)),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
        TextButton(onPressed: _load, child: const Text('Refresh code')),
      ],
    );
  }
}
