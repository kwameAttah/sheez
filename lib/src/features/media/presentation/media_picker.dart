import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/media.dart';
import '../data/media_repository.dart';

/// Shows the tenant's media library as an image picker and returns the selected
/// image's URL (or null if dismissed). Per the app's media rules this only
/// **selects** existing media — new files are uploaded in the Media library.
Future<String?> pickMediaUrl(BuildContext context) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => const _MediaPickerSheet(),
  );
}

class _MediaPickerSheet extends ConsumerWidget {
  const _MediaPickerSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final media = ref.watch(mediaListProvider);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      maxChildSize: 0.92,
      builder: (context, scrollController) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Choose from media', style: AppTypography.display(size: 20)),
            const SizedBox(height: 4),
            const Text('Upload new files in the Media library.',
                style: TextStyle(color: AppColors.charcoal500)),
            const SizedBox(height: 16),
            Expanded(
              child: AsyncValueView<Paginated<Media>>(
                value: media,
                onRetry: () => ref.invalidate(mediaListProvider),
                isEmpty: (d) =>
                    !d.items.any((m) => m.isImage && m.url.isNotEmpty),
                empty: const EmptyState(
                  title: 'No images yet',
                  message: 'Add images in the Media library first.',
                  icon: Icons.photo_library_rounded,
                ),
                data: (page) {
                  final images = page.items
                      .where((m) => m.isImage && m.url.isNotEmpty)
                      .toList();
                  return GridView.builder(
                    controller: scrollController,
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 130,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                    ),
                    itemCount: images.length,
                    itemBuilder: (_, i) {
                      final m = images[i];
                      return Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => Navigator.pop(context, m.url),
                          borderRadius: BorderRadius.circular(12),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: CachedNetworkImage(
                              imageUrl: m.url,
                              fit: BoxFit.cover,
                              errorWidget: (_, __, ___) => Container(
                                color: AppColors.cream100,
                                child: const Icon(Icons.broken_image_rounded,
                                    color: AppColors.cream700),
                              ),
                              placeholder: (_, __) =>
                                  Container(color: AppColors.cream100),
                            ),
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
