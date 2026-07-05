import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../data/pre_orders_models.dart';
import '../data/pre_orders_repository.dart';

/// Pre-Orders → Links. Unguessable pre-order links the merchant shares with
/// selected customers or groups. Ported (link-management parts only) from the
/// React client's `PrivateLinksPage.tsx` — the per-link availability and
/// checkout-form editors live on their own screens, not here.
///
/// Presented as a filterable, client-paginated table: `/links` returns every
/// link at once, so search (by name) + a status filter + paging all run over
/// the in-memory list.
class PreOrdersLinksPage extends ConsumerStatefulWidget {
  const PreOrdersLinksPage({super.key});

  @override
  ConsumerState<PreOrdersLinksPage> createState() => _PreOrdersLinksPageState();
}

/// Fixed column widths so the header and every row align; their sum is the
/// table's intrinsic width, which is what makes it horizontal-scroll on a
/// narrow screen instead of overflowing.
const double _kColName = 240;
const double _kColStatus = 120;
const double _kColUrl = 320;
const double _kColActions = 160;
const double _kTableWidth = _kColName + _kColStatus + _kColUrl + _kColActions;
const EdgeInsets _kCellPad = EdgeInsets.symmetric(horizontal: 12, vertical: 8);
const int _kRowsPerPage = 10;

enum _StatusFilter { all, active, disabled }

class _PreOrdersLinksPageState extends ConsumerState<PreOrdersLinksPage> {
  final _searchController = TextEditingController();
  Timer? _debounce;
  String _search = '';
  _StatusFilter _status = _StatusFilter.all;
  int _page = 0;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      setState(() {
        _search = value.trim().toLowerCase();
        _page = 0; // back to first page
      });
    });
  }

  void _setStatus(_StatusFilter status) {
    setState(() {
      _status = status;
      _page = 0; // back to first page
    });
  }

  List<PrivateLink> _applyFilters(List<PrivateLink> all) {
    return all.where((l) {
      if (_status == _StatusFilter.active && !l.isActive) return false;
      if (_status == _StatusFilter.disabled && l.isActive) return false;
      if (_search.isNotEmpty && !l.name.toLowerCase().contains(_search)) {
        return false;
      }
      return true;
    }).toList();
  }

  void _openCreate() {
    showDialog<void>(
      context: context,
      builder: (_) => const _CreateLinkDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final linksAsync = ref.watch(preOrdersLinksProvider);
    // The module can be OFF while links still exist — surface a banner so the
    // merchant knows the links won't open until they enable pre-ordering.
    final configOff =
        ref.watch(preOrdersConfigProvider).valueOrNull?.enabled == false;

    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, c) {
            final isPhone = c.maxWidth < 720;
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1100),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
                      child: Row(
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
                          IconButton(
                            tooltip: 'Refresh',
                            icon: const Icon(Icons.refresh_rounded),
                            onPressed: () {
                              ref.invalidate(preOrdersConfigProvider);
                              ref.invalidate(preOrdersLinksProvider);
                            },
                          ),
                          const SizedBox(width: 4),
                          FilledButton.icon(
                            onPressed: _openCreate,
                            icon: const Icon(Icons.add_rounded, size: 18),
                            label: const Text('New link'),
                          ),
                        ],
                      ),
                    ),
                    if (configOff)
                      const Padding(
                        padding: EdgeInsets.fromLTRB(20, 0, 20, 12),
                        child: _ConfigOffBanner(),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                      child: _filters(isPhone),
                    ),
                    Expanded(
                      child: AsyncValueView<List<PrivateLink>>(
                        value: linksAsync,
                        onRetry: () => ref.invalidate(preOrdersLinksProvider),
                        isEmpty: (l) => l.isEmpty,
                        empty: EmptyState(
                          title: 'No links yet',
                          message:
                              'Create a link and share it with the people who should be able to pre-order.',
                          icon: Icons.link_rounded,
                          action: FilledButton.icon(
                            onPressed: _openCreate,
                            icon: const Icon(Icons.add_rounded, size: 18),
                            label: const Text('New link'),
                          ),
                        ),
                        data: _tableArea,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _filters(bool isPhone) {
    final search = TextField(
      controller: _searchController,
      onChanged: _onSearchChanged,
      textInputAction: TextInputAction.search,
      decoration: const InputDecoration(
        hintText: 'Search by name',
        prefixIcon: Icon(Icons.search_rounded),
      ),
    );

    final selector = SegmentedButton<_StatusFilter>(
      showSelectedIcon: false,
      segments: const [
        ButtonSegment(value: _StatusFilter.all, label: Text('All')),
        ButtonSegment(value: _StatusFilter.active, label: Text('Active')),
        ButtonSegment(value: _StatusFilter.disabled, label: Text('Disabled')),
      ],
      selected: {_status},
      onSelectionChanged: (s) => _setStatus(s.first),
    );

    if (isPhone) {
      return Column(
        children: [
          search,
          const SizedBox(height: 10),
          SizedBox(width: double.infinity, child: selector),
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: search),
        const SizedBox(width: 12),
        selector,
      ],
    );
  }

  Widget _tableArea(List<PrivateLink> all) {
    final filtered = _applyFilters(all);
    if (filtered.isEmpty) {
      return const EmptyState(
        title: 'No matches',
        message: 'No links match your search or filter.',
        icon: Icons.search_off_rounded,
      );
    }

    final pageCount = (filtered.length / _kRowsPerPage).ceil();
    final page = _page < 0 ? 0 : (_page >= pageCount ? pageCount - 1 : _page);
    final start = page * _kRowsPerPage;
    var end = start + _kRowsPerPage;
    if (end > filtered.length) end = filtered.length;
    final rows = filtered.sublist(start, end);

    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: AppCard(
                padding: EdgeInsets.zero,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                  child: SizedBox(
                    width: _kTableWidth,
                    child: Column(
                      children: [
                        const _TableHeader(),
                        for (final link in rows) _LinkRow(link: link),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        _PagerBar(
          page: page,
          pageCount: pageCount,
          total: filtered.length,
          onPrev: page <= 0 ? null : () => setState(() => _page = page - 1),
          onNext:
              page >= pageCount - 1 ? null : () => setState(() => _page = page + 1),
        ),
      ],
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

/// The table's column-label row.
class _TableHeader extends StatelessWidget {
  const _TableHeader();

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      color: AppColors.charcoal500,
    );
    return Container(
      color: AppColors.cream100,
      child: const Row(
        children: [
          SizedBox(
              width: _kColName,
              child: Padding(padding: _kCellPad, child: Text('Name', style: style))),
          SizedBox(
              width: _kColStatus,
              child: Padding(
                  padding: _kCellPad, child: Text('Status', style: style))),
          SizedBox(
              width: _kColUrl,
              child: Padding(padding: _kCellPad, child: Text('Link', style: style))),
          SizedBox(
              width: _kColActions,
              child: Padding(
                  padding: _kCellPad, child: Text('Actions', style: style))),
        ],
      ),
    );
  }
}

/// One table row: name, status chip, the customer URL with a copy button, and
/// the QR + active-toggle actions.
class _LinkRow extends ConsumerStatefulWidget {
  const _LinkRow({required this.link});

  final PrivateLink link;

  @override
  ConsumerState<_LinkRow> createState() => _LinkRowState();
}

class _LinkRowState extends ConsumerState<_LinkRow> {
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
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.cream100)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: _kColName,
            child: Padding(
              padding: _kCellPad,
              child: Text(
                link.name.isEmpty ? 'Untitled link' : link.name,
                style: const TextStyle(fontWeight: FontWeight.w600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          SizedBox(
            width: _kColStatus,
            child: Padding(
              padding: _kCellPad,
              child: Align(
                alignment: Alignment.centerLeft,
                child: StatusChip(
                  link.isActive ? 'Active' : 'Disabled',
                  tone: link.isActive ? StatusTone.success : StatusTone.neutral,
                ),
              ),
            ),
          ),
          SizedBox(
            width: _kColUrl,
            child: Padding(
              padding: _kCellPad,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      link.url,
                      style: AppTypography.mono(size: 12.5),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  _IconAction(
                    icon: Icons.copy_rounded,
                    tooltip: 'Copy link',
                    onPressed: _copy,
                  ),
                ],
              ),
            ),
          ),
          SizedBox(
            width: _kColActions,
            child: Padding(
              padding: _kCellPad,
              child: Row(
                children: [
                  _IconAction(
                    icon: Icons.qr_code_2_rounded,
                    tooltip: 'QR code',
                    onPressed: _showQr,
                  ),
                  const SizedBox(width: 4),
                  Switch(
                    value: link.isActive,
                    onChanged: _busy ? null : _toggle,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact icon button sized to sit neatly inside a table cell.
class _IconAction extends StatelessWidget {
  const _IconAction({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(icon, size: 18),
      tooltip: tooltip,
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      color: AppColors.charcoal600,
    );
  }
}

/// Page counter + Prev/Next, pinned below the table. Mirrors the customers
/// list pager.
class _PagerBar extends StatelessWidget {
  const _PagerBar({
    required this.page,
    required this.pageCount,
    required this.total,
    required this.onPrev,
    required this.onNext,
  });

  final int page;
  final int pageCount;
  final int total;
  final VoidCallback? onPrev;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: AppColors.cream100)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(
            child: Text(
              'Page ${page + 1} of $pageCount · $total ${total == 1 ? 'link' : 'links'}',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
            ),
          ),
          if (pageCount > 1)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton.icon(
                  onPressed: onPrev,
                  icon: const Icon(Icons.chevron_left_rounded, size: 18),
                  label: const Text('Prev'),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: onNext,
                  icon: const Icon(Icons.chevron_right_rounded, size: 18),
                  label: const Text('Next'),
                ),
              ],
            ),
        ],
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
