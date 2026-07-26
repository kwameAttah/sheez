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

  // Multi-select state. Selection persists across pages (keyed by media id) so a
  // user can gather images from several pages before deleting them in one go.
  bool _selectionMode = false;
  final Set<String> _selectedIds = {};
  bool _deleting = false;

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
      // Downscale on pick, same bounds as the console's media library. Shop
      // owners pick multi-MB camera photos straight off their phone, and this
      // exact file is what every storefront visitor then downloads full-bleed
      // behind the welcome screen — unresized, it dominated the storefront's
      // load time on mobile data.
      final picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1800,
        imageQuality: 75,
      );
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

  // ---- Selection helpers --------------------------------------------------

  void _enterSelection() => setState(() => _selectionMode = true);

  void _exitSelection() => setState(() {
        _selectionMode = false;
        _selectedIds.clear();
      });

  /// Long-press a tile: switch on selection mode (if off) and select that item.
  void _enterSelectionWith(String id) => setState(() {
        _selectionMode = true;
        _selectedIds.add(id);
      });

  void _toggleSelect(String id) => setState(() {
        if (!_selectedIds.remove(id)) _selectedIds.add(id);
      });

  /// Toggle "select all on this page": selects every item on the current page,
  /// or clears the current page's items if they're already all selected.
  void _toggleSelectAll(List<Media> pageItems) => setState(() {
        final allSelected = pageItems.isNotEmpty &&
            pageItems.every((m) => _selectedIds.contains(m.id));
        for (final m in pageItems) {
          allSelected ? _selectedIds.remove(m.id) : _selectedIds.add(m.id);
        }
      });

  /// Confirm, then delete every selected media. Each delete removes the file
  /// from Cloud Storage AND the Firestore record server-side (DELETE /media/:id).
  Future<void> _confirmAndDeleteSelected() async {
    final ids = _selectedIds.toList();
    if (ids.isEmpty) return;
    final n = ids.length;
    final noun = n == 1 ? 'image' : 'images';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete $n $noun?'),
        content: Text(
          'The selected $noun will be permanently removed from your media '
          'library and from storage. This can’t be undone.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete $n'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _deleting = true);
    final failed = await _bulkDelete(ids);
    if (!mounted) return;
    setState(() {
      _deleting = false;
      _selectionMode = false;
      _selectedIds.clear();
    });
    ref.invalidate(mediaListProvider);

    final deleted = n - failed;
    final msg = failed == 0
        ? 'Deleted $deleted ${deleted == 1 ? 'image' : 'images'}.'
        : 'Deleted $deleted of $n · $failed could not be deleted.';
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  /// Delete [ids] with bounded concurrency (5 at a time) so a large selection
  /// doesn't fire dozens of simultaneous requests. Returns the failure count;
  /// individual failures are tolerated so one bad item can't abort the batch.
  Future<int> _bulkDelete(List<String> ids) async {
    final repo = ref.read(mediaRepositoryProvider);
    var failed = 0;
    const concurrency = 5;
    for (var i = 0; i < ids.length; i += concurrency) {
      final chunk = ids.skip(i).take(concurrency);
      await Future.wait(chunk.map((id) async {
        try {
          await repo.deleteMedia(id);
        } catch (_) {
          failed++;
        }
      }));
    }
    return failed;
  }

  @override
  Widget build(BuildContext context) {
    final media = ref.watch(mediaListProvider);
    final perms = ref.watch(permissionsProvider);
    final total = media.valueOrNull?.pagination.total;
    final pageItems = media.valueOrNull?.items ?? const <Media>[];
    final canDelete = perms.can('media.delete');
    final canUpload = perms.can('media.upload');

    // Jump back to the top whenever the page number changes.
    ref.listen<int>(mediaPageProvider, (prev, next) {
      if (prev != next && _scroll.hasClients) {
        _scroll.animateTo(0,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });

    return Stack(
      children: [
        Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: _selectionMode
                  ? _selectionHeader(pageItems)
                  : _normalHeader(
                      canUpload: canUpload, canDelete: canDelete, total: total),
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
                    itemBuilder: (_, i) {
                      final item = page.items[i];
                      return _MediaTile(
                        media: item,
                        selectionMode: _selectionMode,
                        selected: _selectedIds.contains(item.id),
                        onTap: () => _selectionMode
                            ? _toggleSelect(item.id)
                            : _openDetail(item),
                        onLongPress: canDelete
                            ? () => _enterSelectionWith(item.id)
                            : null,
                      );
                    },
                  ),
                ),
              ),
            ),
            const _MediaPager(),
          ],
        ),
        if (_deleting)
          const Positioned.fill(child: _DeletingOverlay()),
      ],
    );
  }

  /// Default header: title + image count, an optional "Select" button, Upload.
  Widget _normalHeader({
    required bool canUpload,
    required bool canDelete,
    required int? total,
  }) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Media library', style: AppTypography.display(size: 26)),
              Text(
                total == null ? ' ' : _mediaCountLabel(total),
                style:
                    const TextStyle(fontSize: 13, color: AppColors.charcoal500),
              ),
            ],
          ),
        ),
        if (canDelete && (total ?? 0) > 0) ...[
          OutlinedButton.icon(
            onPressed: _enterSelection,
            icon: const Icon(Icons.check_circle_outline_rounded, size: 20),
            label: const Text('Select'),
          ),
          const SizedBox(width: 8),
        ],
        if (canUpload)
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
    );
  }

  /// Selection-mode header: close, "N selected", select-all toggle, Delete.
  Widget _selectionHeader(List<Media> pageItems) {
    final count = _selectedIds.length;
    final allSelected = pageItems.isNotEmpty &&
        pageItems.every((m) => _selectedIds.contains(m.id));
    return Row(
      children: [
        IconButton(
          tooltip: 'Cancel selection',
          onPressed: _deleting ? null : _exitSelection,
          icon: const Icon(Icons.close_rounded),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            count == 0 ? 'Select images' : '$count selected',
            style: AppTypography.display(size: 20),
          ),
        ),
        if (pageItems.isNotEmpty)
          TextButton(
            onPressed: _deleting ? null : () => _toggleSelectAll(pageItems),
            child: Text(allSelected ? 'Clear page' : 'Select all'),
          ),
        const SizedBox(width: 4),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
          onPressed: (_selectedIds.isEmpty || _deleting)
              ? null
              : _confirmAndDeleteSelected,
          icon: const Icon(Icons.delete_outline_rounded, size: 20),
          label: Text(count == 0 ? 'Delete' : 'Delete ($count)'),
        ),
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

/// Full-screen blocking overlay shown while a bulk delete is in flight, so the
/// grid can't be tapped mid-delete.
class _DeletingOverlay extends StatelessWidget {
  const _DeletingOverlay();

  @override
  Widget build(BuildContext context) {
    // Opaque gesture behavior over the whole fill so taps can't leak through to
    // the grid below while the delete batch is in flight.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: ColoredBox(
        color: Colors.black26,
        child: Center(
          child: Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  Text('Deleting…', style: AppTypography.display(size: 16)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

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
  const _MediaTile({
    required this.media,
    required this.onTap,
    this.onLongPress,
    this.selectionMode = false,
    this.selected = false,
  });
  final Media media;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool selectionMode;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: AppColors.cream100,
                    borderRadius: BorderRadius.circular(14),
                    border: selected
                        ? Border.all(color: primary, width: 3)
                        : null,
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      media.isImage && media.url.isNotEmpty
                          ? CachedNetworkImage(
                              imageUrl: media.url,
                              fit: BoxFit.cover,
                              errorWidget: (_, __, ___) => const Icon(
                                  Icons.broken_image_rounded,
                                  color: AppColors.cream700),
                              placeholder: (_, __) => const SizedBox.shrink(),
                            )
                          : const Icon(Icons.insert_drive_file_rounded,
                              color: AppColors.cream700),
                      // Dim selected tiles so the check badge reads clearly.
                      if (selected)
                        ColoredBox(color: primary.withValues(alpha: 0.18)),
                      if (selectionMode)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: _SelectionBadge(
                              selected: selected, color: primary),
                        ),
                    ],
                  ),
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

/// The circular check indicator shown on each tile in selection mode.
class _SelectionBadge extends StatelessWidget {
  const _SelectionBadge({required this.selected, required this.color});
  final bool selected;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        color: selected ? color : Colors.black.withValues(alpha: 0.35),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 2),
      ),
      child: selected
          ? const Icon(Icons.check_rounded, size: 15, color: Colors.white)
          : null,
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
