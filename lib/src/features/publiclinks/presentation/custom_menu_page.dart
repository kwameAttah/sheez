import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../media/presentation/media_picker.dart';
import '../../storefront/application/storefront_menu_tree.dart';
import '../../storefront/data/storefront_models.dart';
import '../../storefront/presentation/storefront_widgets.dart';
import '../data/storefront_design_repository.dart';
import 'storefront_arrange_sheet.dart';
import 'storefront_preview.dart';
import 'storefront_product_picker.dart';
import 'storefront_save_bar.dart';

/// Online store › Custom menu: the shop's own main menus and sub-menus for the
/// "Menu sections" design. Only names, order, photos and WHICH items — prices,
/// photos of items and stock always come from the products.
///
/// Products come from the store's public menu, so the builder can only offer
/// what customers can actually buy, and an item that stops being sold quietly
/// drops out of the chips as well as the store.
class CustomMenuPage extends ConsumerWidget {
  const CustomMenuPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final saved = ref.watch(customMenuProvider);
    final menu = ref.watch(sellableMenuProvider);
    final design = ref.watch(storefrontDesignProvider);
    final branding = ref.watch(sellableBrandingProvider);

    final error = saved.error ?? menu.error ?? design.error;
    Widget body;
    if (saved.hasValue && menu.hasValue && design.hasValue) {
      // "Copy my POS menu" is only offered once the categories AND products
      // have loaded — copying from a half-loaded menu copied nothing.
      body = _Builder(
        saved: saved.value!,
        menu: menu.value!,
        design: design.value!,
        symbol: branding.valueOrNull?.currencySymbol ?? '₵',
      );
    } else if (error != null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                error is ApiException
                    ? error.message
                    : "Couldn't load your menu.",
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () {
                  ref.invalidate(customMenuProvider);
                  ref.invalidate(sellableMenuProvider);
                  ref.invalidate(storefrontDesignProvider);
                },
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
    } else {
      body = const Center(child: CircularProgressIndicator(strokeWidth: 2.4));
    }
    if (body is _Builder) return body;
    return Scaffold(
      appBar: AppBar(title: const Text('Custom menu')),
      body: body,
    );
  }
}

class _Builder extends ConsumerStatefulWidget {
  const _Builder({
    required this.saved,
    required this.menu,
    required this.design,
    required this.symbol,
  });

  final List<CustomMainMenu> saved;
  final MenuResponse menu;
  final StorefrontDesign design;
  final String symbol;

  @override
  ConsumerState<_Builder> createState() => _BuilderState();
}

class _BuilderState extends ConsumerState<_Builder> {
  late List<CustomMainMenu> _mains = widget.saved;
  late String _savedJson = _json(widget.saved);
  late final List<MenuProduct> _products = regularMenuProducts(widget.menu);
  late final Map<String, MenuProduct> _byId = {
    for (final p in _products) p.id: p,
  };
  bool _saving = false;
  bool _applying = false;

  static String _json(List<CustomMainMenu> m) =>
      jsonEncode([for (final x in m) x.toJson()]);
  bool get _dirty => _json(_mains) != _savedJson;
  bool get _inUse =>
      widget.design.layout == StorefrontLayout.menu &&
      widget.design.menuSource == StoreMenuSource.custom;

  static String _newId() {
    final r = Random();
    return List.generate(8, (_) => '0123456789abcdef'[r.nextInt(16)]).join();
  }

  // ---- edits -----------------------------------------------------------------

  void _set(List<CustomMainMenu> m) => setState(() => _mains = m);

  void _replaceMain(int i, CustomMainMenu m) => _set([..._mains]..[i] = m);

  /// The POS tree as a starting point: groups → main menus with their
  /// categories as sub-menus, ungrouped categories → their own menus.
  List<CustomMainMenu> _fromPos() => [
    for (final s in buildMenuSections(widget.menu, StoreMenuSource.pos))
      CustomMainMenu(
        id: _newId(),
        name: s.name,
        productIds: [for (final p in s.lead) p.id],
        subs: [
          for (final sub in s.subs)
            CustomSubMenu(
              id: _newId(),
              name: sub.name,
              productIds: [for (final p in sub.products) p.id],
            ),
        ],
      ),
  ];

  Future<void> _copyPos({required bool confirm}) async {
    if (confirm) {
      final ok = await _confirm(
        'Start again from your POS menu?',
        'This replaces the menu you have built here with your POS main menus and categories.',
        'Replace',
      );
      if (ok != true) return;
    }
    _set(_fromPos());
  }

  Future<String?> _askName(
    String title, {
    String initial = '',
    String action = 'Save',
  }) {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c,
          autofocus: true,
          maxLength: StorefrontDesignLimits.name,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'e.g. Lunch specials'),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, c.text.trim()),
            child: Text(action),
          ),
        ],
      ),
    ).then((v) => (v == null || v.isEmpty) ? null : v);
  }

  Future<bool?> _confirm(String title, String body, String action) =>
      showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action),
            ),
          ],
        ),
      );

  Future<void> _addMain() async {
    if (_mains.length >= StorefrontDesignLimits.mains) return;
    final name = await _askName('New main menu', action: 'Add');
    if (name == null) return;
    _set([..._mains, CustomMainMenu(id: _newId(), name: name)]);
  }

  Future<List<String>?> _pick(String title, List<String> current) =>
      pickStorefrontProducts(
        context,
        products: _products,
        selected: current,
        title: title,
        symbol: widget.symbol,
      );

  int _liveCount(List<String> ids) => ids.where(_byId.containsKey).length;

  String _mainSummary(CustomMainMenu m) {
    final subs = m.subs.isEmpty
        ? 'No sub-menus'
        : m.subs.length == 1
        ? '1 sub-menu'
        : '${m.subs.length} sub-menus';
    final items =
        _liveCount(m.productIds) +
        m.subs.fold(0, (n, s) => n + _liveCount(s.productIds));
    return '$subs · ${items == 1 ? '1 item' : '$items items'}';
  }

  // Order is the list order: main menus, each one's sub-menus and every list
  // of items are saved, and shown to customers, exactly as arranged here.

  Future<void> _arrangeMains() async {
    final order = await arrangeStorefrontRows(
      context,
      title: 'Arrange main menus',
      hint: 'Customers see your main menus in this order, 1 at the top.',
      rows: [
        for (final m in _mains)
          ArrangeRow(id: m.id, title: m.name, subtitle: _mainSummary(m)),
      ],
    );
    if (order == null) return;
    final byId = {for (final m in _mains) m.id: m};
    _set([for (final id in order) byId[id]!]);
  }

  Future<void> _arrangeSubs(int i) async {
    final m = _mains[i];
    final order = await arrangeStorefrontRows(
      context,
      title: 'Arrange sub-menus in ${m.name}',
      hint: 'Customers see these sub-menus in this order, 1 at the top.',
      rows: [
        for (final s in m.subs)
          ArrangeRow(
            id: s.id,
            title: s.name,
            subtitle: _liveCount(s.productIds) == 1
                ? '1 item'
                : '${_liveCount(s.productIds)} items',
          ),
      ],
    );
    if (order == null) return;
    final byId = {for (final s in m.subs) s.id: s};
    _replaceMain(i, m.copyWith(subs: [for (final id in order) byId[id]!]));
  }

  /// Items not on sale right now keep their place at the end rather than being
  /// dropped: arranging is not choosing, and they return when back on sale.
  Future<List<String>?> _arrangeItems(String name, List<String> current) async {
    final order = await arrangeStorefrontRows(
      context,
      title: 'Arrange items in $name',
      hint: 'Customers see these items in this order, 1 at the top.',
      rows: [
        for (final id in current.where(_byId.containsKey))
          ArrangeRow(
            id: id,
            title: _byId[id]!.name,
            subtitle: Formatters.money(
              _byId[id]!.sellingPrice,
              symbol: widget.symbol,
            ),
            photo: _byId[id]!.image,
            photoSeed: _byId[id]!.name,
          ),
      ],
    );
    if (order == null) return null;
    return [...order, ...current.where((id) => !_byId.containsKey(id))];
  }

  Future<void> _onMainAction(int i, String action) async {
    final m = _mains[i];
    switch (action) {
      case 'rename':
        final name = await _askName('Rename menu', initial: m.name);
        if (name != null) _replaceMain(i, m.copyWith(name: name));
      case 'sub':
        if (m.subs.length >= StorefrontDesignLimits.subs) return;
        final name = await _askName('New sub-menu in ${m.name}', action: 'Add');
        if (name != null) {
          _replaceMain(
            i,
            m.copyWith(
              subs: [
                ...m.subs,
                CustomSubMenu(id: _newId(), name: name),
              ],
            ),
          );
        }
      case 'up':
        if (i > 0) {
          _set(
            [..._mains]
              ..removeAt(i)
              ..insert(i - 1, m),
          );
        }
      case 'down':
        if (i < _mains.length - 1) {
          _set(
            [..._mains]
              ..removeAt(i)
              ..insert(i + 1, m),
          );
        }
      case 'remove':
        final ok = await _confirm(
          'Remove "${m.name}"?',
          'Its sub-menus go too. The products themselves are not touched.',
          'Remove',
        );
        if (ok == true) _set([..._mains]..removeAt(i));
    }
  }

  Future<void> _onSubAction(int i, int j, String action) async {
    final m = _mains[i];
    final s = m.subs[j];
    final subs = [...m.subs];
    switch (action) {
      case 'rename':
        final name = await _askName('Rename sub-menu', initial: s.name);
        if (name != null) {
          _replaceMain(i, m.copyWith(subs: subs..[j] = s.copyWith(name: name)));
        }
      case 'up':
        if (j > 0) {
          _replaceMain(
            i,
            m.copyWith(
              subs: subs
                ..removeAt(j)
                ..insert(j - 1, s),
            ),
          );
        }
      case 'down':
        if (j < subs.length - 1) {
          _replaceMain(
            i,
            m.copyWith(
              subs: subs
                ..removeAt(j)
                ..insert(j + 1, s),
            ),
          );
        }
      case 'remove':
        final ok = await _confirm(
          'Remove "${s.name}"?',
          'The products themselves are not touched.',
          'Remove',
        );
        if (ok == true) _replaceMain(i, m.copyWith(subs: subs..removeAt(j)));
    }
  }

  // ---- save ------------------------------------------------------------------

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final saved = await ref
          .read(storefrontDesignRepositoryProvider)
          .saveMenu(_mains);
      setState(() {
        _mains = saved;
        _savedJson = _json(saved);
      });
      ref.invalidate(customMenuProvider);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Custom menu saved.')));
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _useOnStore() async {
    setState(() => _applying = true);
    try {
      await ref.read(storefrontDesignRepositoryProvider).update({
        'layout': StorefrontLayout.menu.wire,
        'menuSource': StoreMenuSource.custom.wire,
      });
      ref.invalidate(storefrontDesignProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Your store now shows this menu.')),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  // ---- UI --------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Custom menu'),
        actions: [
          TextButton.icon(
            onPressed: () => showStorefrontPreview(
              context,
              draft: StorefrontPreviewDraft(
                layout: StorefrontLayout.menu,
                menuSource: StoreMenuSource.custom,
                customMenu: _mains,
              ),
            ),
            icon: const Icon(Icons.visibility_outlined, size: 18),
            label: const Text('Preview'),
          ),
          const SizedBox(width: 6),
        ],
      ),
      bottomNavigationBar: StorefrontSaveBar(
        dirty: _dirty,
        saving: _saving,
        onSave: _save,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
            children: [
              const Text(
                'Name the main menus customers see first, add sub-menus under them, then pick the '
                'items in each. Prices, photos and stock come from your products.',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: AppColors.charcoal500,
                ),
              ),
              const SizedBox(height: 14),
              if (!_inUse) _notice(),
              if (_mains.isEmpty)
                _empty()
              else ...[
                if (_mains.length > 1)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _arrangeMains,
                      icon: const Icon(Icons.swap_vert_rounded, size: 18),
                      label: const Text('Arrange main menus'),
                    ),
                  ),
                for (var i = 0; i < _mains.length; i++) _mainCard(i),
                const SizedBox(height: 4),
                OutlinedButton.icon(
                  onPressed: _mains.length >= StorefrontDesignLimits.mains
                      ? null
                      : _addMain,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Add main menu'),
                ),
                const SizedBox(height: 4),
                TextButton(
                  onPressed: () => _copyPos(confirm: true),
                  child: const Text('Start again from my POS menu'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _notice() {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: AppColors.brand50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.brand100),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.info_outline_rounded,
                color: AppColors.brand700,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _dirty
                      ? "Your store isn't showing this menu yet. Save your changes, then switch it on."
                      : "Your store isn't showing this menu yet.",
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppColors.brand800,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.tonal(
              onPressed: _dirty || _applying || _mains.isEmpty
                  ? null
                  : _useOnStore,
              child: const Text('Use on my store'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty() {
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 26, 20, 22),
      child: Column(
        children: [
          const Icon(
            Icons.menu_book_rounded,
            size: 40,
            color: AppColors.charcoal300,
          ),
          const SizedBox(height: 10),
          Text('No menu yet', style: AppTypography.display(size: 20)),
          const SizedBox(height: 6),
          const Text(
            'Start from your POS menu and adjust it, or build one from scratch.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.charcoal500),
          ),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                onPressed: _products.isEmpty
                    ? null
                    : () => _copyPos(confirm: false),
                icon: const Icon(Icons.content_copy_rounded, size: 18),
                label: const Text('Copy my POS menu'),
              ),
              OutlinedButton(
                onPressed: _addMain,
                child: const Text('Start from scratch'),
              ),
            ],
          ),
          if (_products.isEmpty) ...[
            const SizedBox(height: 10),
            const Text(
              'Your store has no products on sale yet.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
          ],
        ],
      ),
    );
  }

  Widget _mainCard(int i) {
    final m = _mains[i];
    final live = m.productIds.where(_byId.containsKey).toList();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        padding: const EdgeInsets.fromLTRB(14, 14, 6, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _MainPhoto(
                  url: m.imageUrl,
                  onPick: () async {
                    final url = await pickMediaUrl(context);
                    if (url != null) {
                      _replaceMain(i, m.copyWith(imageUrl: () => url));
                    }
                  },
                  onClear: () =>
                      _replaceMain(i, m.copyWith(imageUrl: () => null)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(m.name, style: AppTypography.display(size: 17)),
                      Text(
                        _mainSummary(m),
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.charcoal500,
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Menu options',
                  onSelected: (a) => _onMainAction(i, a),
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'rename', child: Text('Rename')),
                    const PopupMenuItem(
                      value: 'sub',
                      child: Text('Add sub-menu'),
                    ),
                    if (i > 0)
                      const PopupMenuItem(value: 'up', child: Text('Move up')),
                    if (i < _mains.length - 1)
                      const PopupMenuItem(
                        value: 'down',
                        child: Text('Move down'),
                      ),
                    const PopupMenuItem(
                      value: 'remove',
                      child: Text(
                        'Remove',
                        style: TextStyle(color: AppColors.danger),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              m.subs.isEmpty ? 'Items' : 'Shown above the sub-menus',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal700,
              ),
            ),
            _Chips(
              ids: live,
              byId: _byId,
              onPick: () async {
                final ids = await _pick(m.name, m.productIds);
                if (ids != null) _replaceMain(i, m.copyWith(productIds: ids));
              },
              onArrange: () async {
                final ids = await _arrangeItems(m.name, m.productIds);
                if (ids != null) _replaceMain(i, m.copyWith(productIds: ids));
              },
            ),
            if (m.subs.length > 1)
              Padding(
                padding: const EdgeInsets.only(top: 10, right: 8),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Sub-menus',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.charcoal700,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => _arrangeSubs(i),
                      icon: const Icon(Icons.swap_vert_rounded, size: 18),
                      label: const Text('Arrange sub-menus'),
                    ),
                  ],
                ),
              ),
            for (var j = 0; j < m.subs.length; j++) _subBlock(i, j),
            if (m.subs.isNotEmpty || m.productIds.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: TextButton.icon(
                  onPressed: m.subs.length >= StorefrontDesignLimits.subs
                      ? null
                      : () => _onMainAction(i, 'sub'),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Add sub-menu'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _subBlock(int i, int j) {
    final m = _mains[i];
    final s = m.subs[j];
    return Container(
      margin: const EdgeInsets.only(top: 12, left: 4, right: 8),
      padding: const EdgeInsets.only(left: 12),
      decoration: const BoxDecoration(
        border: Border(left: BorderSide(color: AppColors.brand200, width: 2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  s.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Sub-menu options',
                iconSize: 20,
                onSelected: (a) => _onSubAction(i, j, a),
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'rename', child: Text('Rename')),
                  if (j > 0)
                    const PopupMenuItem(value: 'up', child: Text('Move up')),
                  if (j < m.subs.length - 1)
                    const PopupMenuItem(
                      value: 'down',
                      child: Text('Move down'),
                    ),
                  const PopupMenuItem(
                    value: 'remove',
                    child: Text(
                      'Remove',
                      style: TextStyle(color: AppColors.danger),
                    ),
                  ),
                ],
              ),
            ],
          ),
          _Chips(
            ids: s.productIds.where(_byId.containsKey).toList(),
            byId: _byId,
            onPick: () async {
              final ids = await _pick(s.name, s.productIds);
              if (ids != null) {
                _replaceMain(
                  i,
                  m.copyWith(
                    subs: [...m.subs]..[j] = s.copyWith(productIds: ids),
                  ),
                );
              }
            },
            onArrange: () async {
              final ids = await _arrangeItems(s.name, s.productIds);
              if (ids != null) {
                _replaceMain(
                  i,
                  m.copyWith(
                    subs: [...m.subs]..[j] = s.copyWith(productIds: ids),
                  ),
                );
              }
            },
          ),
        ],
      ),
    );
  }
}

class _MainPhoto extends StatelessWidget {
  const _MainPhoto({
    required this.url,
    required this.onPick,
    required this.onClear,
  });

  final String? url;
  final VoidCallback onPick;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final has = url != null && url!.isNotEmpty;
    return SizedBox(
      width: 60,
      height: 60,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Tooltip(
            message: has ? 'Change photo' : 'Add a photo (optional)',
            child: InkWell(
              onTap: onPick,
              borderRadius: BorderRadius.circular(12),
              child: has
                  ? SfProductImage(url: url, height: 60, borderRadius: 12)
                  : Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: AppColors.cream400,
                          width: 1.5,
                        ),
                      ),
                      child: const Center(
                        child: Icon(
                          Icons.add_photo_alternate_outlined,
                          color: AppColors.charcoal400,
                        ),
                      ),
                    ),
            ),
          ),
          if (has)
            Positioned(
              top: -6,
              right: -6,
              child: Material(
                color: AppColors.charcoal900,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onClear,
                  child: const Padding(
                    padding: EdgeInsets.all(3),
                    child: Icon(
                      Icons.close_rounded,
                      size: 14,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Chips extends StatelessWidget {
  const _Chips({
    required this.ids,
    required this.byId,
    required this.onPick,
    required this.onArrange,
  });

  final List<String> ids;
  final Map<String, MenuProduct> byId;
  final VoidCallback onPick;

  /// Offered once there are two or more items to put in order.
  final VoidCallback onArrange;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6, right: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final id in ids)
            Chip(
              avatar: CircleAvatar(
                backgroundColor: AppColors.cream200,
                child: ClipOval(
                  child: SfProductImage(
                    url: byId[id]!.image,
                    seed: byId[id]!.name,
                    height: 24,
                  ),
                ),
              ),
              label: Text(
                byId[id]!.name,
                style: const TextStyle(fontSize: 12.5),
              ),
              visualDensity: VisualDensity.compact,
              side: const BorderSide(color: AppColors.cream300),
              backgroundColor: AppColors.cream50,
            ),
          ActionChip(
            avatar: Icon(
              ids.isEmpty ? Icons.add_rounded : Icons.checklist_rounded,
              size: 16,
              color: AppColors.brand600,
            ),
            label: Text(ids.isEmpty ? 'Pick items' : 'Change items'),
            labelStyle: const TextStyle(
              fontSize: 12.5,
              color: AppColors.brand700,
              fontWeight: FontWeight.w600,
            ),
            side: const BorderSide(color: AppColors.brand300),
            backgroundColor: Colors.white,
            visualDensity: VisualDensity.compact,
            onPressed: onPick,
          ),
          if (ids.length > 1)
            ActionChip(
              avatar: const Icon(
                Icons.swap_vert_rounded,
                size: 16,
                color: AppColors.brand600,
              ),
              label: const Text('Arrange items'),
              labelStyle: const TextStyle(
                fontSize: 12.5,
                color: AppColors.brand700,
                fontWeight: FontWeight.w600,
              ),
              side: const BorderSide(color: AppColors.brand300),
              backgroundColor: Colors.white,
              visualDensity: VisualDensity.compact,
              onPressed: onArrange,
            ),
        ],
      ),
    );
  }
}
