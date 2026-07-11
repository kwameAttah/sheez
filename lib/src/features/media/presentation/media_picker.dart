import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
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

/// The picker keeps its OWN paging + search state rather than reusing
/// `mediaListProvider`. That provider is driven by the Media library page's
/// `mediaPageProvider`/`mediaSearchProvider`, so sharing it meant the picker
/// (a) only ever showed a single page of the library and (b) opened on whatever
/// page/search the Media library happened to be left on.
class _MediaPickerSheet extends ConsumerStatefulWidget {
  const _MediaPickerSheet();

  @override
  ConsumerState<_MediaPickerSheet> createState() => _MediaPickerSheetState();
}

class _MediaPickerSheetState extends ConsumerState<_MediaPickerSheet> {
  static const _pageSize = 60;

  /// Keep pulling pages until we have at least this many images to show — a
  /// page can be all non-images (PDFs), which would otherwise leave the grid
  /// too short to scroll and so unable to trigger the next fetch.
  static const _minToFill = 18;

  final _searchCtrl = TextEditingController();
  final _images = <Media>[];

  int _page = 0; // last page successfully loaded
  int _totalPages = 1;
  int _totalFiles = 0;
  bool _loading = false;
  bool _initialLoad = true;
  String? _error;
  String _query = '';
  Timer? _debounce;

  /// Bumped on every request. A response whose id is stale (because a search
  /// reset superseded it) is discarded, so a search typed while a page fetch is
  /// in flight still wins instead of being dropped or racing it in.
  int _reqId = 0;

  bool get _hasMore => _page < _totalPages;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({bool reset = false}) async {
    // A reset (new search) always wins — it supersedes any in-flight page fetch
    // rather than being dropped by the in-flight guard.
    if (!reset && (_loading || !_hasMore)) return;

    final req = ++_reqId;
    if (reset) {
      _page = 0;
      _totalPages = 1;
      _images.clear();
      _initialLoad = true;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final res = await ref
          .read(mediaRepositoryProvider)
          .list(search: _query, page: _page + 1, limit: _pageSize);
      if (!mounted || req != _reqId) return; // superseded
      setState(() {
        _page = res.pagination.page;
        _totalPages = res.pagination.totalPages;
        _totalFiles = res.pagination.total;
        _images.addAll(res.items.where((m) => m.isImage && m.url.isNotEmpty));
        _loading = false;
        _initialLoad = false;
      });
      if (_hasMore && _images.length < _minToFill && mounted && req == _reqId) {
        await _load();
      }
    } on ApiException catch (e) {
      if (!mounted || req != _reqId) return;
      setState(() {
        _error = e.message;
        _loading = false;
        _initialLoad = false;
      });
    }
  }

  void _onSearchChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      final q = v.trim();
      if (q == _query) return;
      _query = q;
      _load(reset: true);
    });
  }

  bool _onScroll(ScrollNotification n) {
    if (n.metrics.pixels >= n.metrics.maxScrollExtent - 300) {
      if (_hasMore && !_loading) _load();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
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
            const SizedBox(height: 12),
            TextField(
              controller: _searchCtrl,
              onChanged: _onSearchChanged,
              decoration: InputDecoration(
                hintText: 'Search images…',
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                suffixIcon: _searchCtrl.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () {
                          _searchCtrl.clear();
                          _onSearchChanged('');
                          setState(() {});
                        },
                      ),
              ),
            ),
            const SizedBox(height: 10),
            Expanded(child: _grid(scrollController)),
            if (_loading && !_initialLoad)
              const Padding(
                padding: EdgeInsets.only(top: 10),
                child: SizedBox(
                  height: 2,
                  child: LinearProgressIndicator(minHeight: 2),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _grid(ScrollController scrollController) {
    if (_initialLoad && _loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _images.isEmpty) {
      return ErrorState(
        message: _error!,
        onRetry: () => _load(reset: true),
      );
    }
    if (_images.isEmpty) {
      return EmptyState(
        icon: Icons.photo_library_rounded,
        title: _query.isEmpty ? 'No images yet' : 'No matching images',
        message: _query.isEmpty
            ? 'Add images in the Media library first.'
            : 'Try a different search.',
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            _hasMore
                ? '${_images.length} of $_totalFiles files — scroll for more'
                : '${_images.length} image${_images.length == 1 ? '' : 's'}',
            style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
        ),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: GridView.builder(
              controller: scrollController,
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 130,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
              ),
              itemCount: _images.length,
              itemBuilder: (_, i) {
                final m = _images[i];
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
            ),
          ),
        ),
      ],
    );
  }
}
