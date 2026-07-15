import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_config.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../auth/application/auth_controller.dart';
import '../../settings/data/settings_repository.dart';

/// The merchant-facing QR + shareable link for the public ordering page.
///
/// Customers scan the QR (or open the link) to reach `/order/:slug` — the
/// public, no-login storefront where they browse the menu and place an order.
/// Mirrors the web admin's QR generator (`/settings/qr-generator`).
class StorefrontQrCard extends ConsumerWidget {
  const StorefrontQrCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tenant = ref.watch(authControllerProvider).valueOrNull?.tenant;
    final slug = tenant?.slug ?? '';

    if (slug.isEmpty) {
      return const AppCard(
        child: Text(
          'Your public ordering link will appear here once your store is set up.',
          style: TextStyle(color: AppColors.charcoal500),
        ),
      );
    }

    // Brand the link with the tenant's active custom domain when it has one.
    final customHost =
        ref.watch(storeSettingsProvider).valueOrNull?.customDomainHost;
    final url = AppConfig.publicOrderUrl(slug, customHost: customHost);

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.brand50,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.qr_code_2_rounded,
                    color: AppColors.brand600, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Scan to order', style: AppTypography.display(size: 18)),
                    const Text(
                      'Customers scan this to view your menu and order — no app or login needed.',
                      style:
                          TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),

          // The QR. Tap to enlarge for easy scanning at the counter.
          Center(
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => _showFullScreen(context, url),
              child: _QrTile(url: url, size: 188),
            ),
          ),
          const SizedBox(height: 6),
          const Center(
            child: Text('Tap the code to enlarge',
                style: TextStyle(fontSize: 11, color: AppColors.charcoal400)),
          ),
          const SizedBox(height: 16),

          // The link itself — tap to copy.
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _copy(context, url),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: AppColors.cream100,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.cream300),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(url,
                        style: AppTypography.mono(size: 12.5),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                  ),
                  const SizedBox(width: 10),
                  const Icon(Icons.copy_rounded,
                      size: 16, color: AppColors.charcoal500),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),

          // Actions.
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                onPressed: () => _shareLink(url),
                icon: const Icon(Icons.share_rounded, size: 18),
                label: const Text('Share link'),
              ),
              OutlinedButton.icon(
                onPressed: () => _shareQrImage(url),
                icon: const Icon(Icons.image_rounded, size: 18),
                label: const Text('Share QR image'),
              ),
              OutlinedButton.icon(
                onPressed: () => _preview(context, url),
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
                label: const Text('Preview'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _copy(BuildContext context, String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Link copied')),
      );
    }
  }

  Future<void> _shareLink(String url) =>
      Share.share('🍽️ Order online: $url', subject: 'Order online');

  Future<void> _shareQrImage(String url) async {
    final painter = QrPainter(
      data: url,
      version: QrVersions.auto,
      gapless: true,
    );
    final image = await painter.toImageData(1024);
    if (image == null) return;
    final bytes = image.buffer.asUint8List();
    await Share.shareXFiles(
      [XFile.fromData(bytes, name: 'gofoodbase-qr.png', mimeType: 'image/png')],
      text: '🍽️ Scan to order: $url',
    );
  }

  Future<void> _preview(BuildContext context, String url) async {
    final ok = await launchUrl(Uri.parse(url),
        mode: LaunchMode.externalApplication);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open the link')),
      );
    }
  }

  void _showFullScreen(BuildContext context, String url) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black87,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.white,
        insetPadding: const EdgeInsets.all(24),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Scan to order', style: AppTypography.display(size: 22)),
              const SizedBox(height: 20),
              _QrTile(url: url, size: 280),
              const SizedBox(height: 20),
              Text(url,
                  textAlign: TextAlign.center,
                  style: AppTypography.mono(size: 12)
                      .copyWith(color: AppColors.charcoal500)),
              const SizedBox(height: 20),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Close'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A white-padded QR image of [url]. The brand-dark module color keeps it on
/// brand while staying high-contrast for reliable scanning.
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
