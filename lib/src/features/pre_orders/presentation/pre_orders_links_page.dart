import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../data/pre_orders_models.dart';
import '../data/pre_orders_repository.dart';

/// Pre-Orders → Links. Unguessable pre-order links the merchant shares with
/// selected customers or groups. Ported (link-management parts only) from the
/// React client's `PrivateLinksPage.tsx` — the per-link availability and
/// checkout-form editors live on their own screens, not here.
class PreOrdersLinksPage extends ConsumerWidget {
  const PreOrdersLinksPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final links = ref.watch(preOrdersLinksProvider);
    // The module can be OFF while links still exist — surface a banner so the
    // merchant knows the links won't open until they enable pre-ordering.
    final configOff = ref.watch(preOrdersConfigProvider).valueOrNull?.enabled == false;

    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(preOrdersConfigProvider);
        ref.invalidate(preOrdersLinksProvider);
        await ref.read(preOrdersLinksProvider.future);
      },
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Pre-order links',
                        style: AppTypography.display(size: 26)),
                    const SizedBox(height: 2),
                    const Text(
                      'Unguessable links you share with selected customers or groups',
                      style: TextStyle(color: AppColors.charcoal500),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.icon(
                onPressed: () => _openCreate(context),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('New link'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (configOff) ...[
            const _ConfigOffBanner(),
            const SizedBox(height: 16),
          ],
          AsyncValueView<List<PrivateLink>>(
            value: links,
            onRetry: () => ref.invalidate(preOrdersLinksProvider),
            isEmpty: (l) => l.isEmpty,
            empty: EmptyState(
              title: 'No links yet',
              message:
                  'Create a link and share it with the people who should be able to pre-order.',
              icon: Icons.link_rounded,
              action: FilledButton.icon(
                onPressed: () => _openCreate(context),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('New link'),
              ),
            ),
            data: (list) => Column(
              children: [
                for (var i = 0; i < list.length; i++) ...[
                  if (i > 0) const SizedBox(height: 12),
                  _LinkCard(link: list[i]),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _openCreate(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (_) => const _CreateLinkDialog(),
    );
  }
}

/// Amber notice shown when the tenant has links but pre-ordering is switched
/// OFF — tapping through lands on the settings screen where it's re-enabled.
class _ConfigOffBanner extends StatelessWidget {
  const _ConfigOffBanner();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded,
              color: AppColors.warning, size: 20),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              "Pre-ordering is turned off — customers can't order yet",
              style: TextStyle(color: AppColors.charcoal800, fontSize: 13),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () => context.go('/pre-orders/settings'),
            child: const Text('Settings'),
          ),
        ],
      ),
    );
  }
}

/// One link row: name + status, the customer URL, an active toggle, and
/// copy / QR actions.
class _LinkCard extends ConsumerStatefulWidget {
  const _LinkCard({required this.link});

  final PrivateLink link;

  @override
  ConsumerState<_LinkCard> createState() => _LinkCardState();
}

class _LinkCardState extends ConsumerState<_LinkCard> {
  bool _busy = false;

  Future<void> _toggle(bool value) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await ref
          .read(preOrdersRepositoryProvider)
          .setActive(widget.link.id, value);
      if (!mounted) return;
      ref.invalidate(preOrdersLinksProvider);
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Could not update the link')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy() async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: widget.link.url));
    messenger.showSnackBar(const SnackBar(content: Text('Link copied')));
  }

  void _showQr() {
    showDialog<void>(
      context: context,
      builder: (_) => _LinkQrDialog(link: widget.link),
    );
  }

  @override
  Widget build(BuildContext context) {
    final link = widget.link;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        link.name.isEmpty ? 'Untitled link' : link.name,
                        style: AppTypography.display(size: 18),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    _StatusBadge(active: link.isActive),
                  ],
                ),
              ),
              Switch(
                value: link.isActive,
                onChanged: _busy ? null : _toggle,
              ),
            ],
          ),
          const SizedBox(height: 8),
          // The customer URL. It carries an unguessable token, so we keep it to
          // one line — copy / QR / share are how it's actually handed out.
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.cream100,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.cream300),
            ),
            child: Row(
              children: [
                const Icon(Icons.link_rounded,
                    size: 15, color: AppColors.charcoal400),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    link.url,
                    style: AppTypography.mono(size: 12.5),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _copy,
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('Copy'),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: _showQr,
                icon: const Icon(Icons.qr_code_2_rounded, size: 16),
                label: const Text('QR'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Small pill showing whether a link is currently live.
class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.active});

  final bool active;

  @override
  Widget build(BuildContext context) {
    final bg = active ? AppColors.sage50 : AppColors.charcoal100;
    final fg = active ? AppColors.sage700 : AppColors.charcoal500;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Text(
        active ? 'Active' : 'Disabled',
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg),
      ),
    );
  }
}

/// Name-only creation dialog. The server mints the unguessable URL; the merchant
/// just labels it.
class _CreateLinkDialog extends ConsumerStatefulWidget {
  const _CreateLinkDialog();

  @override
  ConsumerState<_CreateLinkDialog> createState() => _CreateLinkDialogState();
}

class _CreateLinkDialogState extends ConsumerState<_CreateLinkDialog> {
  final _controller = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _controller.text.trim();
    if (name.isEmpty || _saving) return;
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _saving = true);
    try {
      await ref.read(preOrdersRepositoryProvider).createLink(name);
      if (!mounted) return;
      ref.invalidate(preOrdersLinksProvider);
      navigator.pop();
      messenger.showSnackBar(const SnackBar(content: Text('Link created')));
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      messenger.showSnackBar(
        const SnackBar(content: Text('Could not create the link')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final canSubmit = _controller.text.trim().isNotEmpty && !_saving;
    return AlertDialog(
      title: const Text('New link'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            enabled: !_saving,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(
              labelText: 'Link name',
              hintText: 'e.g. Acme Corp staff lunch',
            ),
          ),
          const SizedBox(height: 10),
          const Text(
            'A fresh unguessable URL is generated — only people you share it with can order.',
            style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: canSubmit ? _submit : null,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Create'),
        ),
      ],
    );
  }
}

/// QR + share sheet for a single link. Mirrors the storefront QR card so the
/// two share flows feel identical.
class _LinkQrDialog extends StatelessWidget {
  const _LinkQrDialog({required this.link});

  final PrivateLink link;

  String get _title => link.name.isEmpty ? 'Pre-order link' : link.name;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_title,
                  textAlign: TextAlign.center,
                  style: AppTypography.display(size: 20)),
              const SizedBox(height: 16),
              _QrTile(url: link.url, size: 220),
              const SizedBox(height: 16),
              Text(
                link.url,
                textAlign: TextAlign.center,
                style: AppTypography.mono(size: 12)
                    .copyWith(color: AppColors.charcoal500),
              ),
              const SizedBox(height: 18),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 10,
                runSpacing: 10,
                children: [
                  FilledButton.icon(
                    onPressed: _shareLink,
                    icon: const Icon(Icons.share_rounded, size: 18),
                    label: const Text('Share'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _copy(context),
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: const Text('Copy'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _shareQrImage,
                    icon: const Icon(Icons.image_rounded, size: 18),
                    label: const Text('QR image'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _open(context),
                    icon: const Icon(Icons.open_in_new_rounded, size: 18),
                    label: const Text('Open'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Close'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _copy(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: link.url));
    messenger.showSnackBar(const SnackBar(content: Text('Link copied')));
  }

  Future<void> _open(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await launchUrl(Uri.parse(link.url),
        mode: LaunchMode.externalApplication);
    if (!ok) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Could not open the link')),
      );
    }
  }

  Future<void> _shareLink() =>
      Share.share('Pre-order online: ${link.url}', subject: _title);

  Future<void> _shareQrImage() async {
    final painter = QrPainter(
      data: link.url,
      version: QrVersions.auto,
      gapless: true,
    );
    final image = await painter.toImageData(1024);
    if (image == null) return;
    final bytes = image.buffer.asUint8List();
    await Share.shareXFiles(
      [XFile.fromData(bytes, name: 'pre-order-qr.png', mimeType: 'image/png')],
      text: 'Scan to pre-order: ${link.url}',
    );
  }
}

/// White-padded QR of [url], brand-dark modules for reliable scanning — the
/// same treatment as the storefront QR card.
class _QrTile extends StatelessWidget {
  const _QrTile({required this.url, required this.size});

  final String url;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.cream200),
      ),
      child: QrImageView(
        data: url,
        size: size,
        backgroundColor: Colors.white,
        eyeStyle: const QrEyeStyle(
          eyeShape: QrEyeShape.square,
          color: AppColors.brand950,
        ),
        dataModuleStyle: const QrDataModuleStyle(
          dataModuleShape: QrDataModuleShape.square,
          color: AppColors.brand950,
        ),
      ),
    );
  }
}
