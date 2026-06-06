import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/media.dart';
import '../../roles/data/roles_repository.dart';
import '../data/media_repository.dart';

class MediaGalleryPage extends ConsumerStatefulWidget {
  const MediaGalleryPage({super.key});

  @override
  ConsumerState<MediaGalleryPage> createState() => _MediaGalleryPageState();
}

class _MediaGalleryPageState extends ConsumerState<MediaGalleryPage> {
  final _controller = TextEditingController();
  final _scroll = ScrollController();
  Timer? _debounce;
  bool _uploading = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      ref.read(mediaSearchProvider.notifier).state = value.trim();
      ref.read(mediaPageProvider.notifier).state = 1; // new search → page 1
    });
  }

  Future<void> _upload() async {
    try {
      final picked =
          await ImagePicker().pickImage(source: ImageSource.gallery);
      if (picked == null) return;
      setState(() => _uploading = true);
      final bytes = await picked.readAsBytes();
      await ref.read(mediaRepositoryProvider).upload(
            bytes,
            picked.name,
            mimeType: picked.mimeType,
          );
      ref.invalidate(mediaListProvider);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Uploaded to media.')));
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = ref.watch(mediaListProvider);
    final perms = ref.watch(permissionsProvider);
    final total = media.valueOrNull?.pagination.total;

    // Jump back to the top whenever the page number changes.
    ref.listen<int>(mediaPageProvider, (prev, next) {
      if (prev != next && _scroll.hasClients) {
        _scroll.animateTo(0,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Media library',
                        style: AppTypography.display(size: 26)),
                    Text(
                      total == null ? ' ' : _mediaCountLabel(total),
                      style: const TextStyle(
                          fontSize: 13, color: AppColors.charcoal500),
                    ),
                  ],
                ),
              ),
              if (perms.can('media.upload'))
                FilledButton.icon(
                  onPressed: _uploading ? null : _upload,
                icon: _uploading
                    ? const SizedBox(
                        height: 18,
                        width: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.upload_rounded, size: 20),
                label: Text(_uploading ? 'Uploading…' : 'Upload'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
          child: TextField(
            controller: _controller,
            onChanged: _onChanged,
            decoration: const InputDecoration(
              hintText: 'Search by filename',
              prefixIcon: Icon(Icons.search_rounded),
            ),
          ),
        ),
        Expanded(
          child: AsyncValueView<Paginated<Media>>(
            value: media,
            onRetry: () => ref.invalidate(mediaListProvider),
            isEmpty: (d) => d.items.isEmpty,
            empty: const EmptyState(
              title: 'No media yet',
              message: 'Tap Upload to add images to your library.',
              icon: Icons.photo_library_rounded,
            ),
            data: (page) => RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(mediaListProvider);
                await ref.read(mediaListProvider.future);
              },
              child: GridView.builder(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                gridDelegate:
                    const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 180,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 0.82,
                ),
                itemCount: page.items.length,
                itemBuilder: (_, i) => _MediaTile(
                  media: page.items[i],
                  onTap: () => _openDetail(page.items[i]),
                ),
              ),
            ),
          ),
        ),
        const _MediaPager(),
      ],
    );
  }

  void _openDetail(Media m) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _MediaDetailSheet(
        media: m,
        onDeleted: () => ref.invalidate(mediaListProvider),
      ),
    );
  }
}

/// "N images" label shown under the Media library title (total across pages).
String _mediaCountLabel(int n) => n == 1 ? '1 image' : '$n images';

/// Prev / "Page X of Y" / Next bar pinned under the media grid. Hidden when
/// there's only a single page. Mirrors the Products/Sales pager.
class _MediaPager extends ConsumerWidget {
  const _MediaPager();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pagination = ref.watch(mediaListProvider).valueOrNull?.pagination;
    if (pagination == null || pagination.totalPages <= 1) {
      return const SizedBox.shrink();
    }
    void go(int page) => ref.read(mediaPageProvider.notifier).state = page;
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: AppColors.cream200)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: SafeArea(
        top: false,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton.icon(
              onPressed:
                  pagination.page > 1 ? () => go(pagination.page - 1) : null,
              icon: const Icon(Icons.chevron_left_rounded),
              label: const Text('Prev'),
            ),
            Text('Page ${pagination.page} of ${pagination.totalPages}',
                style: const TextStyle(color: AppColors.charcoal500)),
            TextButton(
              onPressed:
                  pagination.hasMore ? () => go(pagination.page + 1) : null,
              child: const Row(mainAxisSize: MainAxisSize.min, children: [
                Text('Next'),
                Icon(Icons.chevron_right_rounded),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}

class _MediaTile extends StatelessWidget {
  const _MediaTile({required this.media, required this.onTap});
  final Media media;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  color: AppColors.cream100,
                  width: double.infinity,
                  child: media.isImage && media.url.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: media.url,
                          fit: BoxFit.cover,
                          errorWidget: (_, __, ___) => const Icon(
                              Icons.broken_image_rounded,
                              color: AppColors.cream700),
                          placeholder: (_, __) =>
                              const SizedBox.shrink(),
                        )
                      : const Icon(Icons.insert_drive_file_rounded,
                          color: AppColors.cream700),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(media.originalName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w600)),
            Text(media.prettySize,
                style: const TextStyle(
                    fontSize: 11, color: AppColors.charcoal500)),
          ],
        ),
      ),
    );
  }
}

class _MediaDetailSheet extends ConsumerStatefulWidget {
  const _MediaDetailSheet({required this.media, required this.onDeleted});
  final Media media;
  final VoidCallback onDeleted;

  @override
  ConsumerState<_MediaDetailSheet> createState() => _MediaDetailSheetState();
}

class _MediaDetailSheetState extends ConsumerState<_MediaDetailSheet> {
  bool _deleting = false;

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete media?'),
        content: Text('"${widget.media.originalName}" will be removed.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _deleting = true);
    try {
      await ref.read(mediaRepositoryProvider).deleteMedia(widget.media.id);
      widget.onDeleted();
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _deleting = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.media;
    final perms = ref.watch(permissionsProvider);
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (m.isImage && m.url.isNotEmpty)
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: CachedNetworkImage(
                  imageUrl: m.url, fit: BoxFit.contain, height: 220),
            ),
          const SizedBox(height: 16),
          Text(m.originalName,
              style: AppTypography.display(size: 18),
              maxLines: 2,
              overflow: TextOverflow.ellipsis),
          const SizedBox(height: 4),
          Text('${m.prettySize} · ${m.folder}',
              style: const TextStyle(color: AppColors.charcoal500)),
          const SizedBox(height: 20),
          if (perms.can('media.delete'))
            OutlinedButton.icon(
              onPressed: _deleting ? null : _delete,
            icon: _deleting
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.delete_outline_rounded,
                    color: AppColors.danger),
            label: const Text('Delete',
                style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
  }
}
