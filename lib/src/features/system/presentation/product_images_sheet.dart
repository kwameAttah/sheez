import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../models/product.dart';
import '../data/system_repository.dart';

/// Console photo assignment: the store's products in a grid (photo-less ones
/// first), tap a product → pick from the PLATFORM IMAGE LIBRARY (console
/// uploads + every store's images, labeled by source) → the server copies the
/// object into this store's own media and points the product at its copy.
///
/// Opened from the Setup card's "Products added" / "Product photos" rows.
/// Callers invalidate tenantSetupProvider afterwards so the checklist and
/// photo counts refresh.
Future<void> showProductImagesSheet(
  BuildContext context, {
  required String tenantId,
  required String storeName,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _ProductImagesSheet(tenantId: tenantId, storeName: storeName),
  );
}

class _ProductImagesSheet extends ConsumerStatefulWidget {
  const _ProductImagesSheet({required this.tenantId, required this.storeName});

  final String tenantId;
  final String storeName;

  @override
  ConsumerState<_ProductImagesSheet> createState() => _ProductImagesSheetState();
}

class _ProductImagesSheetState extends ConsumerState<_ProductImagesSheet> {
  List<Product>? _products;
  bool _loading = true;
  String? _error;
  String _search = '';
  Timer? _debounce;

  /// Product currently being assigned (spinner on its tile).
  String? _assigningId;

  /// Assignments made this session — Product has no copyWith, so freshly
  /// assigned URLs live here and win over the fetched value when rendering.
  final Map<String, String> _assigned = {};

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
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final products = await ref
          .read(systemRepositoryProvider)
          .storeProducts(widget.tenantId);
      // Photo-less first, then alphabetical — the work is at the top.
      products.sort((a, b) {
        final aMissing = _imageOf(a) == null ? 0 : 1;
        final bMissing = _imageOf(b) == null ? 0 : 1;
        if (aMissing != bMissing) return aMissing.compareTo(bMissing);
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
      setState(() => _products = products);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = 'Could not load this store\'s products.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// The effective image URL (session assignment wins; '' counts as none —
  /// the tenant editor clears images with an empty string).
  String? _imageOf(Product p) {
    final url = _assigned[p.id] ?? p.image;
    return (url == null || url.isEmpty) ? null : url;
  }

  List<Product> get _filtered {
    final all = _products ?? const <Product>[];
    if (_search.isEmpty) return all;
    final s = _search.toLowerCase();
    return all
        .where((p) =>
            p.name.toLowerCase().contains(s) ||
            (p.category?.name.toLowerCase().contains(s) ?? false))
        .toList();
  }

  int get _withPhoto =>
      (_products ?? const <Product>[]).where((p) => _imageOf(p) != null).length;

  Future<void> _assign(Product p) async {
    final image = await pickLibraryImage(context, productName: p.name);
    if (image == null || !mounted) return;
    setState(() {
      _assigningId = p.id;
      _error = null;
    });
    try {
      final url = await ref.read(systemRepositoryProvider).assignProductImage(
            tenantId: widget.tenantId,
            productId: p.id,
            image: image,
          );
      setState(() => _assigned[p.id] = url);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = 'Could not assign that image. Try again.');
    } finally {
      if (mounted) setState(() => _assigningId = null);
    }
  }

  Future<void> _remove(Product p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove the photo from "${p.name}"?'),
        content: const Text(
            'The product goes back to "No photo". The image itself stays in '
            'the store\'s media library.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _assigningId = p.id;
      _error = null;
    });
    try {
      await ref.read(systemRepositoryProvider).clearProductImage(
            tenantId: widget.tenantId,
            productId: p.id,
          );
      // '' = "none" in the session-override map (matches the tenant editor's
      // clear semantics).
      setState(() => _assigned[p.id] = '');
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = 'Could not remove the photo. Try again.');
    } finally {
      if (mounted) setState(() => _assigningId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.of(context).size.height * 0.92;
    final total = _products?.length ?? 0;

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 920, maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Product photos',
                            style: TextStyle(
                                fontSize: 18, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text(
                          '${widget.storeName} · '
                          '${total == 0 ? 'no products yet' : '$_withPhoto of $total have photos'}'
                          ' · tap any product to set or CHANGE its photo',
                          style: const TextStyle(
                              fontSize: 12.5, color: AppColors.charcoal500),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Refresh',
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                    onPressed: _loading ? null : _load,
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: TextField(
                onChanged: (v) {
                  _debounce?.cancel();
                  _debounce = Timer(const Duration(milliseconds: 300), () {
                    if (mounted) setState(() => _search = v.trim());
                  });
                },
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search_rounded, size: 20),
                  hintText: 'Search products',
                  isDense: true,
                ),
              ),
            ),
            if (_error != null)
              Container(
                margin: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: AppColors.danger.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.error_outline_rounded,
                        size: 18, color: AppColors.danger),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(_error!,
                          style: const TextStyle(
                              fontSize: 12.5, color: AppColors.danger)),
                    ),
                  ],
                ),
              ),
            Flexible(
              child: _loading
                  ? const Padding(
                      padding: EdgeInsets.all(48),
                      child: CircularProgressIndicator(),
                    )
                  : _filtered.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(40),
                          child: Text(
                            total == 0
                                ? 'No products yet — seed the catalog first (Onboard with AI, or the store adds them).'
                                : 'No products match "$_search".',
                            style: const TextStyle(
                                color: AppColors.charcoal500, fontSize: 13),
                            textAlign: TextAlign.center,
                          ),
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 170,
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 12,
                            childAspectRatio: 0.74,
                          ),
                          itemCount: _filtered.length,
                          itemBuilder: (context, i) =>
                              _tile(_filtered[i]),
                        ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(Product p) {
    final url = _imageOf(p);
    final assigning = _assigningId == p.id;
    return InkWell(
      onTap: assigning ? null : () => _assign(p),
      borderRadius: BorderRadius.circular(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: url != null
                      ? CachedNetworkImage(
                          imageUrl: url,
                          fit: BoxFit.cover,
                          placeholder: (_, __) => const SizedBox.shrink(),
                          errorWidget: (_, __, ___) => const ColoredBox(
                            color: AppColors.cream100,
                            child: Icon(Icons.broken_image_rounded,
                                color: AppColors.charcoal400),
                          ),
                        )
                      : const ColoredBox(
                          color: AppColors.cream100,
                          child: Icon(Icons.add_photo_alternate_outlined,
                              size: 32, color: AppColors.charcoal400),
                        ),
                ),
                if (url == null)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.warning.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text('No photo',
                          style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: Colors.white)),
                    ),
                  ),
                // Explicit change/remove — onboarding sits with us, so staff
                // must be able to swap a photo, not just fill blanks.
                if (!assigning)
                  Positioned(
                    right: 4,
                    bottom: 4,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _MiniAction(
                          icon: url == null
                              ? Icons.add_photo_alternate_outlined
                              : Icons.swap_horiz_rounded,
                          tooltip: url == null ? 'Set photo' : 'Change photo',
                          onTap: () => _assign(p),
                        ),
                        if (url != null) ...[
                          const SizedBox(width: 4),
                          _MiniAction(
                            icon: Icons.delete_outline_rounded,
                            tooltip: 'Remove photo',
                            onTap: () => _remove(p),
                          ),
                        ],
                      ],
                    ),
                  ),
                if (assigning)
                  const ColoredBox(
                    color: Colors.black38,
                    child: Center(
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.5, color: Colors.white),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(p.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style:
                  const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
          const SizedBox(height: 1),
          Text(Formatters.money(p.sellingPrice),
              style: const TextStyle(
                  fontSize: 11.5, color: AppColors.charcoal500)),
        ],
      ),
    );
  }
}

/// Small dark circular action button overlaid on a product tile.
class _MiniAction extends StatelessWidget {
  const _MiniAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.black45,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Icon(icon, size: 15, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────── the library picker ───────────────────────

/// Pick one image from the platform library. Returns null when dismissed.
Future<LibraryImage?> pickLibraryImage(
  BuildContext context, {
  required String productName,
}) {
  return showModalBottomSheet<LibraryImage>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _LibraryPickerSheet(productName: productName),
  );
}

class _LibraryPickerSheet extends ConsumerStatefulWidget {
  const _LibraryPickerSheet({required this.productName});

  final String productName;

  @override
  ConsumerState<_LibraryPickerSheet> createState() =>
      _LibraryPickerSheetState();
}

class _LibraryPickerSheetState extends ConsumerState<_LibraryPickerSheet> {
  List<LibraryImage>? _images;
  bool _loading = true;
  bool _uploading = false;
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
        setState(() => _error = 'Could not load the image library.');
      }
    } finally {
      if (mounted && req == _reqId) setState(() => _loading = false);
    }
  }

  Future<void> _upload() async {
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 75,
      maxWidth: 1800,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _uploading = true;
      _error = null;
    });
    try {
      final bytes = await picked.readAsBytes();
      final image = await ref.read(systemRepositoryProvider).uploadLibraryImage(
            bytes,
            picked.name,
            mimeType: picked.mimeType,
            alt: widget.productName,
          );
      if (!mounted) return;
      setState(() => _images = [image, ...?_images]);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = 'Upload failed. Try a smaller image.');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.of(context).size.height * 0.85;
    final images = _images ?? const <LibraryImage>[];

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 920, maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Pick a photo for "${widget.productName}"',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 16, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        const Text(
                          'Platform library + images from every store. The pick is '
                          'COPIED into this store — nothing is shared by reference.',
                          style: TextStyle(
                              fontSize: 11.5, color: AppColors.charcoal500),
                        ),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _uploading ? null : _upload,
                    icon: _uploading
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.upload_rounded, size: 18),
                    label: const Text('Upload'),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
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
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                child: Text(_error!,
                    style: const TextStyle(
                        fontSize: 12.5, color: AppColors.danger)),
              ),
            Flexible(
              child: _loading
                  ? const Padding(
                      padding: EdgeInsets.all(48),
                      child: CircularProgressIndicator(),
                    )
                  : images.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.all(40),
                          child: Text(
                            'No images yet — upload the first one.',
                            style: TextStyle(
                                color: AppColors.charcoal500, fontSize: 13),
                          ),
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 140,
                            mainAxisSpacing: 10,
                            crossAxisSpacing: 10,
                            childAspectRatio: 1,
                          ),
                          itemCount: images.length,
                          itemBuilder: (context, i) {
                            final img = images[i];
                            return InkWell(
                              onTap: () => Navigator.of(context).pop(img),
                              borderRadius: BorderRadius.circular(12),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(12),
                                    child: CachedNetworkImage(
                                      imageUrl: img.url,
                                      fit: BoxFit.cover,
                                      placeholder: (_, __) =>
                                          const SizedBox.shrink(),
                                      errorWidget: (_, __, ___) =>
                                          const ColoredBox(
                                        color: AppColors.cream100,
                                        child: Icon(
                                            Icons.broken_image_rounded,
                                            color: AppColors.charcoal400),
                                      ),
                                    ),
                                  ),
                                  Positioned(
                                    left: 4,
                                    bottom: 4,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 5, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: Colors.black54,
                                        borderRadius:
                                            BorderRadius.circular(5),
                                      ),
                                      child: Text(
                                        img.isPlatform
                                            ? 'Library'
                                            : img.source,
                                        style: const TextStyle(
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w600,
                                            color: Colors.white),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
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
