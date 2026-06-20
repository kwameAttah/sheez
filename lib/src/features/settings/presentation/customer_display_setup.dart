import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/theme/app_colors.dart';
import '../data/customer_display_download.dart';

/// Setup guide + app download shown under the dual-screen toggle once it's on.
/// The customer display only works in the installed Android POS app (a browser
/// can't drive a second Android screen), so this tells the owner exactly what to
/// do and hands them the installer.
class CustomerDisplaySetup extends ConsumerWidget {
  const CustomerDisplaySetup({super.key});

  static const _steps = [
    'Download the Foodbase POS app for Android using the button below '
        '(open this page on the dual-screen terminal, or transfer the file to it).',
    'On the terminal, open the downloaded file and install it. If prompted, '
        'allow installs from this source.',
    'Open the Foodbase app on the terminal and sign in with this same account.',
    'Start a sale — the order and total appear automatically on the '
        'customer-facing screen while you ring up items on the main screen.',
  ];

  Future<void> _download(BuildContext context, String url) async {
    final ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Couldn't open the download link.")),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final download = ref.watch(customerDisplayDownloadProvider);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.cream100,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.cream300),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.devices_other_rounded,
                  size: 18, color: AppColors.brand600),
              const SizedBox(width: 8),
              Text('Set up the customer display',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: AppColors.charcoal900)),
            ],
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < _steps.length; i++) _step(i + 1, _steps[i]),
          const SizedBox(height: 12),
          download.when(
            loading: () => const _DownloadButton.loading(),
            error: (_, __) => _DownloadButton.unavailable(
              onRetry: () => ref.invalidate(customerDisplayDownloadProvider),
            ),
            data: (d) => d.available
                ? _DownloadButton.ready(
                    version: d.version,
                    onPressed: () => _download(context, d.downloadUrl),
                  )
                : _DownloadButton.unavailable(
                    onRetry: () =>
                        ref.invalidate(customerDisplayDownloadProvider),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _step(int n, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 20,
            height: 20,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: AppColors.brand500,
              shape: BoxShape.circle,
            ),
            child: Text('$n',
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text,
                style: const TextStyle(
                    fontSize: 12.5, height: 1.35, color: AppColors.charcoal700)),
          ),
        ],
      ),
    );
  }
}

class _DownloadButton extends StatelessWidget {
  const _DownloadButton.ready({required this.version, required this.onPressed})
      : loading = false,
        unavailable = false,
        onRetry = null;
  const _DownloadButton.loading()
      : loading = true,
        unavailable = false,
        version = '',
        onPressed = null,
        onRetry = null;
  const _DownloadButton.unavailable({required this.onRetry})
      : loading = false,
        unavailable = true,
        version = '',
        onPressed = null;

  final bool loading;
  final bool unavailable;
  final String version;
  final VoidCallback? onPressed;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const SizedBox(
        height: 44,
        child: Center(
          child: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2.2)),
        ),
      );
    }
    if (unavailable) {
      return Row(
        children: [
          const Expanded(
            child: Text(
              'The installer isn’t published yet — check back soon.',
              style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
          ),
          TextButton(onPressed: onRetry, child: const Text('Refresh')),
        ],
      );
    }
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: onPressed,
        icon: const Icon(Icons.download_rounded, size: 20),
        label: Text(version.isEmpty
            ? 'Download Foodbase for Android'
            : 'Download Foodbase for Android (v$version)'),
      ),
    );
  }
}
