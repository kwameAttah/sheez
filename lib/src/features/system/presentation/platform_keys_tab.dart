import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../data/system_repository.dart';

/// Platform API keys — hashed bearer credentials external services use to call
/// the platform admin API (`/api/super-admin/*`). Platform-wide, NOT
/// per-tenant, so it lives with the other central credentials on the
/// Providers tab and the store picker has no effect on it.
class PlatformKeysCard extends ConsumerWidget {
  const PlatformKeysCard({super.key});

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New platform API key'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 60,
          decoration: const InputDecoration(
            labelText: 'Name',
            hintText: 'e.g. Zapier integration',
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('Create key'),
          ),
        ],
      ),
    );
    if (name == null || name.trim().length < 2 || !context.mounted) return;
    try {
      final key =
          await ref.read(systemRepositoryProvider).createApiKey(name.trim());
      ref.invalidate(platformApiKeysProvider);
      if (context.mounted) await _showRawKey(context, key);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Could not create key: $e'),
            backgroundColor: AppColors.danger));
      }
    }
  }

  /// The one and only display of the raw key.
  Future<void> _showRawKey(BuildContext context, PlatformApiKey key) =>
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: Text('Key "${key.name}" created'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Copy it now — this is the ONLY time it is shown. '
                'The server stores a hash and cannot recover it.',
                style: TextStyle(fontSize: 13, color: AppColors.charcoal600),
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.cream100,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SelectableText(
                  key.raw ?? '',
                  style: const TextStyle(
                      fontFamily: 'monospace', fontSize: 13, height: 1.4),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('Copy'),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: key.raw ?? ''));
                    ScaffoldMessenger.of(ctx).showSnackBar(
                        const SnackBar(content: Text('Key copied')));
                  },
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Use it as:  Authorization: Bearer <key>  against /api/super-admin/*',
                style: TextStyle(fontSize: 11.5, color: AppColors.charcoal500),
              ),
            ],
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text("I've copied it"),
            ),
          ],
        ),
      );

  Future<void> _confirmAnd(
    BuildContext context,
    WidgetRef ref, {
    required PlatformApiKey key,
    required bool rotate,
  }) async {
    final verb = rotate ? 'Rotate' : 'Revoke';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$verb "${key.name}"?'),
        content: Text(rotate
            ? 'The current key (${key.fingerprint}) stops working immediately and a new one is issued under the same name.'
            : 'The key (${key.fingerprint}) stops working immediately. This cannot be undone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          FilledButton(
            style: rotate
                ? null
                : FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(verb),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      if (rotate) {
        final fresh =
            await ref.read(systemRepositoryProvider).rotateApiKey(key.id);
        ref.invalidate(platformApiKeysProvider);
        if (context.mounted) await _showRawKey(context, fresh);
      } else {
        await ref.read(systemRepositoryProvider).revokeApiKey(key.id);
        ref.invalidate(platformApiKeysProvider);
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Key "${key.name}" revoked')));
        }
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('$verb failed: $e'),
            backgroundColor: AppColors.danger));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final keys = ref.watch(platformApiKeysProvider);

    return AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text('Platform API keys',
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w700)),
                  ),
                  FilledButton.icon(
                    onPressed: () => _create(context, ref),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('New key'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                'Bearer credentials for external services calling the platform '
                'admin API. Platform-wide — the store picker does not apply. '
                'Keys are hashed at rest; each raw key is shown once.',
                style:
                    TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
              ),
              const SizedBox(height: 12),
              AsyncValueView(
                value: keys,
                onRetry: () => ref.invalidate(platformApiKeysProvider),
                data: (list) => list.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Text('No active keys.',
                            style:
                                TextStyle(color: AppColors.charcoal500)),
                      )
                    : Column(
                        children: [
                          for (final k in list) ...[
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.vpn_key_outlined,
                                  size: 20),
                              title: Text(k.name,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                              subtitle: Text(
                                '${k.fingerprint}'
                                '${k.createdAt != null ? ' · created ${Formatters.date(k.createdAt!)}' : ''}'
                                ' · ${k.lastUsedAt != null ? 'last used ${Formatters.smartDate(k.lastUsedAt!)}' : 'never used'}',
                                style: const TextStyle(fontSize: 12),
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    tooltip: 'Rotate (reissue)',
                                    icon: const Icon(Icons.autorenew_rounded,
                                        size: 19),
                                    onPressed: () => _confirmAnd(context, ref,
                                        key: k, rotate: true),
                                  ),
                                  IconButton(
                                    tooltip: 'Revoke',
                                    icon: const Icon(
                                        Icons.delete_outline_rounded,
                                        size: 19,
                                        color: AppColors.danger),
                                    onPressed: () => _confirmAnd(context, ref,
                                        key: k, rotate: false),
                                  ),
                                ],
                              ),
                            ),
                            const Divider(height: 1),
                          ],
                        ],
                      ),
              ),
            ],
          ),
        );
  }
}
