import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/status_chip.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';

/// System Console → Media library: the whole cross-store picture pool the
/// photo-assignment picker draws from — platform uploads (permanent, deletable
/// here) plus, while the switch is on, every store's own images. This page is
/// also where the include-store-images switch LIVES: flip it off once the
/// curated platform set is rich enough, with zero deploys.
class SystemMediaLibraryPage extends StatelessWidget {
  const SystemMediaLibraryPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const ConsolePage(
      title: 'Media library',
      subtitle:
          'One picture pool for onboarding — platform uploads plus, while enabled, every store\'s images.',
      child: _MediaLibraryTab(),
    );
  }
}

class _MediaLibraryTab extends ConsumerStatefulWidget {
  const _MediaLibraryTab();

  @override
  ConsumerState<_MediaLibraryTab> createState() => _MediaLibraryTabState();
}

class _MediaLibraryTabState extends ConsumerState<_MediaLibraryTab> {
  List<LibraryImage>? _images;
  bool _loading = true;
  bool _togglingFlag = false;
  int _uploading = 0;
  String? _error;
  String _search = '';
  Timer? _debounce;
  int _reqId = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final req = ++_reqId;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final images = await ref
          .read(systemRepositoryProvider)
          .imageLibrary(search: _search.isEmpty ? null : _search);
      if (!mounted || req != _reqId) return;
      setState(() => _images = images);
    } on ApiException catch (e) {
      if (mounted && req == _reqId) setState(() => _error = e.message);
    } catch (_) {
      if (mounted && req == _reqId) {
        setState(() => _error = 'Could not load the media library.');
      }
    } finally {
      if (mounted && req == _reqId) setState(() => _loading = false);
    }
  }

  Future<void> _toggleTenantImages(bool include) async {
    setState(() => _togglingFlag = true);
    try {
      await ref
          .read(systemRepositoryProvider)
          .setImageLibraryIncludesTenants(include);
      ref.invalidate(imageLibraryConfigProvider);
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(
              content: Text(include
                  ? 'Store-uploaded images are back in the library'
                  : 'Library now shows ONLY platform uploads (existing product photos are unaffected)')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Could not update the switch: $e'),
            backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _togglingFlag = false);
    }
  }

  Future<void> _upload() async {
    final picked = await ImagePicker().pickMultiImage(
      imageQuality: 75,
      maxWidth: 1800,
    );
    if (picked.isEmpty || !mounted) return;
    setState(() {
      _uploading = picked.length;
      _error = null;
    });
    final repo = ref.read(systemRepositoryProvider);
    for (final x in picked) {
      try {
        final bytes = await x.readAsBytes();
        final image = await repo.uploadLibraryImage(
          bytes,
          x.name,
          mimeType: x.mimeType,
        );
        if (!mounted) return;
        setState(() {
          _images = [image, ...?_images];
          _uploading -= 1;
        });
      } catch (e) {
        if (!mounted) return;
        setState(() => _uploading -= 1);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Upload failed for ${x.name}: $e'),
            backgroundColor: AppColors.danger));
      }
    }
  }

  Future<void> _delete(LibraryImage img) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete "${img.name}" from the library?'),
        content: const Text(
            'The file is removed from platform storage. Product photos already '
            'assigned from it keep working — every store owns its own copy.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(systemRepositoryProvider).deleteLibraryImage(img.id);
      setState(() => _images = (_images ?? const <LibraryImage>[])
          .where((i) => i.id != img.id)
          .toList());
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Delete failed: $e'),
            backgroundColor: AppColors.danger));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final includeTenants = ref.watch(imageLibraryConfigProvider).valueOrNull;
    final images = _images ?? const <LibraryImage>[];
    final platformCount = images.where((i) => i.isPlatform).length;
    final storeCount = images.length - platformCount;

    return Column(
      children: [
        // ── The "later" switch, finally visible ──
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
          child: AppCard(
            child: Row(
              children: [
                const Icon(Icons.storefront_outlined,
                    size: 20, color: AppColors.charcoal600),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Include store-uploaded images',
                          style: TextStyle(
                              fontSize: 13.5, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 2),
                      Text(
                        includeTenants == null
                            ? 'Loading…'
                            : includeTenants
                                ? 'ON — the library shows every store\'s images plus platform uploads. '
                                    'Flip off later to keep only what the console uploads; assigned product photos are never affected.'
                                : 'OFF — only platform uploads are shown. Assigned product photos keep working (each store owns its copies).',
                        style: const TextStyle(
                            fontSize: 11.5, color: AppColors.charcoal500),
                      ),
                    ],
                  ),
                ),
                if (_togglingFlag)
                  const Padding(
                    padding: EdgeInsets.only(right: 12),
                    child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2)),
                  ),
                Switch(
                  value: includeTenants ?? true,
                  onChanged: (includeTenants == null || _togglingFlag)
                      ? null
                      : _toggleTenantImages,
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  onChanged: (v) {
                    _debounce?.cancel();
                    _debounce = Timer(const Duration(milliseconds: 350), () {
                      if (!mounted) return;
                      _search = v.trim();
                      _load();
                    });
                  },
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search_rounded, size: 20),
                    hintText: 'Search by name, dish or store',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _uploading > 0 ? null : _upload,
                icon: _uploading > 0
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.upload_rounded, size: 18),
                label: Text(_uploading > 0 ? 'Uploading $_uploading…' : 'Upload'),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh_rounded, size: 20),
                onPressed: _loading ? null : _load,
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 6,
              children: [
                StatusChip('$platformCount platform', tone: StatusTone.brand),
                if (storeCount > 0)
                  StatusChip('$storeCount from stores',
                      tone: StatusTone.neutral),
              ],
            ),
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text(_error!,
                style:
                    const TextStyle(fontSize: 12.5, color: AppColors.danger)),
          ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : images.isEmpty
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(40),
                        child: Text(
                          'No images match. Upload some — they become the '
                          'permanent platform set every onboarding can use.',
                          style: TextStyle(
                              color: AppColors.charcoal500, fontSize: 13),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : GridView.builder(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 180,
                        mainAxisSpacing: 12,
                        crossAxisSpacing: 12,
                        childAspectRatio: 0.82,
                      ),
                      itemCount: images.length,
                      itemBuilder: (context, i) => _tile(images[i]),
                    ),
        ),
      ],
    );
  }

  Widget _tile(LibraryImage img) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: CachedNetworkImage(
                  imageUrl: img.url,
                  fit: BoxFit.cover,
                  placeholder: (_, __) => const SizedBox.shrink(),
                  errorWidget: (_, __, ___) => const ColoredBox(
                    color: AppColors.cream100,
                    child: Icon(Icons.broken_image_rounded,
                        color: AppColors.charcoal400),
                  ),
                ),
              ),
              Positioned(
                left: 6,
                bottom: 6,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    img.isPlatform ? 'Platform' : img.source,
                    style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: Colors.white),
                  ),
                ),
              ),
              // Only platform uploads are deletable here — store images
              // belong to their store's own Media page.
              if (img.isPlatform)
                Positioned(
                  right: 4,
                  top: 4,
                  child: Material(
                    color: Colors.black45,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => _delete(img),
                      child: const Padding(
                        padding: EdgeInsets.all(5),
                        child: Icon(Icons.delete_outline_rounded,
                            size: 15, color: Colors.white),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 5),
        Text(img.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11.5)),
      ],
    );
  }
}
