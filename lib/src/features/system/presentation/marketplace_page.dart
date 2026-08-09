import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';

// ===========================================================================
// MARKETPLACE — which of our stores Asetena may see.
//
// Asetena is an AI agent on WhatsApp: a customer says "I want banku" and it
// finds a vendor, shows a menu and places an order. Everything a store puts on
// this marketplace is offered to strangers, so nothing is on it by default.
//
// Two decisions live on this page, and they are different sizes:
//   PUBLISH A STORE  — the whole shop appears in WhatsApp search. Off for every
//                      store until somebody here turns it on.
//   HOLD BACK A DISH — the shop is published but this item (or a whole section)
//                      is not offered: the catering tray that needs three days'
//                      notice, the staff plate. It stays on the shop's POS and
//                      its own storefront; only the marketplace loses it.
//
// The list deliberately shows UNPUBLISHED stores too — the question an operator
// arrives with is usually "who is not on here yet?", which a list of the
// published ones cannot answer.
// ===========================================================================

/// GH₵ from integer pesewas. Money crosses the wire as an integer precisely so
/// it cannot drift; this is the only place it becomes a decimal, for display.
String _cedis(int? pesewas) =>
    pesewas == null ? '—' : Formatters.money(pesewas / 100);

class SystemMarketplacePage extends ConsumerStatefulWidget {
  const SystemMarketplacePage({super.key});

  @override
  ConsumerState<SystemMarketplacePage> createState() =>
      _SystemMarketplacePageState();
}

class _SystemMarketplacePageState extends ConsumerState<SystemMarketplacePage> {
  MarketplaceStore? _selected;
  String _search = '';
  Timer? _debounce;
  bool _busy = false;

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _onSearch(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300),
        () => mounted ? setState(() => _search = v.trim().toLowerCase()) : null);
  }

  void _toast(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: error ? AppColors.danger : null,
    ));
  }

  Future<void> _setPublished(MarketplaceStore store, bool value) async {
    // Publishing a store with no coordinates is allowed but not silent: Asetena
    // ranks and filters by distance, so a vendor without them is shown to
    // everyone — including people it cannot deliver to.
    if (value && !store.listing.hasLocation) {
      final go = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Publish ${store.name} without a location?'),
          content: const Text(
            'Asetena ranks and filters restaurants by distance. Without '
            'coordinates this store is shown to every customer, including '
            'people it cannot deliver to.\n\n'
            'You can publish now and add the location afterwards.',
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Publish anyway')),
          ],
        ),
      );
      if (go != true) return;
    }

    setState(() => _busy = true);
    try {
      await ref
          .read(systemRepositoryProvider)
          .saveMarketplace(store.tenantId, isDiscoverable: value);
      ref.invalidate(marketplaceStoresProvider);
      ref.invalidate(marketplaceDetailProvider(store.tenantId));
      _toast(value
          ? '${store.name} is now on the Asetena marketplace'
          : '${store.name} is off the marketplace');
    } on ApiException catch (e) {
      _toast(e.message, error: true);
    } catch (e) {
      _toast('$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _unpublishAll(List<MarketplaceStore> published) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Take all ${published.length} stores off?'),
        content: const Text(
          'Customers on WhatsApp will stop being able to find or order from '
          'any of them. Nothing else about the stores changes, and you can '
          'publish them again at any time.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Take all off'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _busy = true);
    try {
      final n = await ref.read(systemRepositoryProvider).bulkSetMarketplace(
            published.map((s) => s.tenantId).toList(),
            false,
          );
      ref.invalidate(marketplaceStoresProvider);
      _toast('$n ${n == 1 ? 'store is' : 'stores are'} off the marketplace');
    } on ApiException catch (e) {
      _toast(e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_selected != null) {
      return _StoreListingView(
        store: _selected!,
        onBack: () => setState(() => _selected = null),
      );
    }

    final async = ref.watch(marketplaceStoresProvider);
    return ConsolePage(
      title: 'Marketplace',
      subtitle:
          'Which stores Asetena can find and order from on WhatsApp. Nothing is '
          'published until you publish it.',
      actions: [
        IconButton(
          tooltip: 'Refresh',
          onPressed: () => ref.invalidate(marketplaceStoresProvider),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
      child: AsyncValueView(
        value: async,
        onRetry: () => ref.invalidate(marketplaceStoresProvider),
        data: (data) {
          final published = data.stores.where((s) => s.listing.isDiscoverable).toList();
          final needLocation = published.where((s) => s.needsLocation).length;
          final rows = _search.isEmpty
              ? data.stores
              : data.stores
                  .where((s) =>
                      s.name.toLowerCase().contains(_search) ||
                      s.slug.toLowerCase().contains(_search))
                  .toList();

          return Column(
            children: [
              ConsoleStatRow([
                ConsoleStat(
                  label: 'On the marketplace',
                  value: '${data.publishedCount}/${data.storeCount}',
                  accent: AppColors.brand600,
                ),
                ConsoleStat(
                  label: 'Missing a location',
                  value: '$needLocation',
                  accent: needLocation > 0 ? AppColors.danger : AppColors.charcoal900,
                ),
                ConsoleStat(
                  label: 'Dishes held back',
                  value: '${published.fold<int>(0, (n, s) => n + s.listing.hiddenProductIds.length)}',
                ),
                ConsoleStat(
                  label: 'Sections held back',
                  value: '${published.fold<int>(0, (n, s) => n + s.listing.hiddenCategoryIds.length)}',
                ),
              ]),
              if (data.publishedCount == 0)
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 4, 20, 0),
                  child: _Notice(
                    icon: Icons.storefront_outlined,
                    text:
                        'No store is on the marketplace yet, so Asetena has nothing '
                        'to offer a customer. Publish the stores that have agreed to '
                        'take WhatsApp orders.',
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        onChanged: _onSearch,
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search_rounded, size: 20),
                          hintText: 'Search stores…',
                          isDense: true,
                        ),
                      ),
                    ),
                    if (published.isNotEmpty) ...[
                      const SizedBox(width: 12),
                      TextButton.icon(
                        onPressed: _busy ? null : () => _unpublishAll(published),
                        icon: const Icon(Icons.public_off_rounded, size: 18),
                        label: const Text('Take all off'),
                        style: TextButton.styleFrom(foregroundColor: AppColors.danger),
                      ),
                    ],
                  ],
                ),
              ),
              Expanded(
                child: rows.isEmpty
                    ? const Center(child: Text('No stores match that search.'))
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                        itemCount: rows.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, i) => _StoreRow(
                          store: rows[i],
                          busy: _busy,
                          onToggle: (v) => _setPublished(rows[i], v),
                          onOpen: () => setState(() => _selected = rows[i]),
                        ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _StoreRow extends StatelessWidget {
  const _StoreRow({
    required this.store,
    required this.busy,
    required this.onToggle,
    required this.onOpen,
  });

  final MarketplaceStore store;
  final bool busy;
  final ValueChanged<bool> onToggle;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l = store.listing;
    final where = [l.area, l.city].where((s) => (s ?? '').isNotEmpty).join(', ');
    final hidden = l.hiddenProductIds.length + l.hiddenCategoryIds.length;

    return AppCard(
      onTap: onOpen,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(store.name,
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                          overflow: TextOverflow.ellipsis),
                    ),
                    const SizedBox(width: 8),
                    if (l.isDiscoverable)
                      const StatusChip('On marketplace', tone: StatusTone.success)
                    else
                      const StatusChip('Not published'),
                    if (store.needsLocation) ...[
                      const SizedBox(width: 6),
                      const StatusChip('No location', tone: StatusTone.danger),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    where.isEmpty ? store.slug : where,
                    if (l.deliveryFeePesewas != null)
                      'delivery ${_cedis(l.deliveryFeePesewas)}',
                    if (l.prepTimeMins != null) '${l.prepTimeMins} min prep',
                    if (hidden > 0)
                      '$hidden held back',
                  ].join(' · '),
                  style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal600),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Switch(
            value: l.isDiscoverable,
            onChanged: busy ? null : onToggle,
          ),
          const Icon(Icons.chevron_right_rounded, color: AppColors.charcoal700),
        ],
      ),
    );
  }
}

// ===========================================================================
// One store: the listing Asetena shows, and which dishes it may offer.
// ===========================================================================

class _StoreListingView extends ConsumerStatefulWidget {
  const _StoreListingView({required this.store, required this.onBack});

  final MarketplaceStore store;
  final VoidCallback onBack;

  @override
  ConsumerState<_StoreListingView> createState() => _StoreListingViewState();
}

class _StoreListingViewState extends ConsumerState<_StoreListingView> {
  final _area = TextEditingController();
  final _city = TextEditingController();
  final _region = TextEditingController();
  final _lat = TextEditingController();
  final _lng = TextEditingController();
  final _radius = TextEditingController();
  final _prep = TextEditingController();
  final _fee = TextEditingController();
  final _minOrder = TextEditingController();
  final _serviceAreas = TextEditingController();
  bool _loaded = false;
  bool _saving = false;
  String _itemSearch = '';

  @override
  void dispose() {
    for (final c in [_area, _city, _region, _lat, _lng, _radius, _prep, _fee, _minOrder, _serviceAreas]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Fill the form once, from the server's copy. Re-filling on every rebuild
  /// would fight the operator's typing after a background refresh.
  void _hydrate(MarketplaceListing l) {
    if (_loaded) return;
    _loaded = true;
    _area.text = l.area ?? '';
    _city.text = l.city ?? '';
    _region.text = l.region ?? '';
    _lat.text = l.lat?.toString() ?? '';
    _lng.text = l.lng?.toString() ?? '';
    _radius.text = l.deliveryRadiusKm?.toString() ?? '';
    _prep.text = l.prepTimeMins?.toString() ?? '';
    // Shown in cedis because that is what an operator knows; converted back to
    // integer pesewas on save.
    _fee.text = l.deliveryFeePesewas == null ? '' : (l.deliveryFeePesewas! / 100).toStringAsFixed(2);
    _minOrder.text = l.minOrderPesewas == null ? '' : (l.minOrderPesewas! / 100).toStringAsFixed(2);
    _serviceAreas.text = l.serviceAreas.join(', ');
  }

  void _toast(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: error ? AppColors.danger : null,
    ));
  }

  int? _pesewas(TextEditingController c) {
    final v = Formatters.parseMoney(c.text);
    return v == null ? null : (v * 100).round();
  }

  Future<void> _save() async {
    final lat = double.tryParse(_lat.text.trim());
    final lng = double.tryParse(_lng.text.trim());
    if ((_lat.text.trim().isEmpty) != (_lng.text.trim().isEmpty)) {
      _toast('Give both a latitude and a longitude, or neither', error: true);
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(systemRepositoryProvider).saveMarketplace(
            widget.store.tenantId,
            area: _area.text.trim().isEmpty ? null : _area.text.trim(),
            city: _city.text.trim().isEmpty ? null : _city.text.trim(),
            region: _region.text.trim().isEmpty ? null : _region.text.trim(),
            lat: lat,
            lng: lng,
            deliveryRadiusKm: double.tryParse(_radius.text.trim()),
            prepTimeMins: int.tryParse(_prep.text.trim()),
            deliveryFeePesewas: _pesewas(_fee),
            minOrderPesewas: _pesewas(_minOrder),
            serviceAreas: _serviceAreas.text
                .split(',')
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .toList(),
          );
      ref.invalidate(marketplaceStoresProvider);
      ref.invalidate(marketplaceDetailProvider(widget.store.tenantId));
      _toast('Listing saved');
    } on ApiException catch (e) {
      _toast(e.message, error: true);
    } catch (e) {
      _toast('$e', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Hold a dish back, or put it back on. The whole list is sent every time —
  /// a shorter list IS the un-hide, which is why there is no second call.
  Future<void> _toggleItem(MarketplaceDetail detail, MarketplaceMenuItem item) async {
    final next = [...detail.listing.hiddenProductIds];
    next.contains(item.productId) ? next.remove(item.productId) : next.add(item.productId);
    await _saveHidden(detail, productIds: next);
  }

  Future<void> _toggleCategory(MarketplaceDetail detail, MarketplaceCategory cat) async {
    final next = [...detail.listing.hiddenCategoryIds];
    next.contains(cat.id) ? next.remove(cat.id) : next.add(cat.id);
    await _saveHidden(detail, categoryIds: next);
  }

  Future<void> _saveHidden(
    MarketplaceDetail detail, {
    List<String>? productIds,
    List<String>? categoryIds,
  }) async {
    setState(() => _saving = true);
    try {
      await ref.read(systemRepositoryProvider).saveMarketplace(
            widget.store.tenantId,
            hiddenProductIds: productIds,
            hiddenCategoryIds: categoryIds,
          );
      ref.invalidate(marketplaceStoresProvider);
      ref.invalidate(marketplaceDetailProvider(widget.store.tenantId));
    } on ApiException catch (e) {
      _toast(e.message, error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(marketplaceDetailProvider(widget.store.tenantId));

    return ConsolePage(
      title: widget.store.name,
      subtitle: 'What Asetena shows for this store, and which dishes it may offer.',
      actions: [
        TextButton.icon(
          onPressed: widget.onBack,
          icon: const Icon(Icons.arrow_back_rounded, size: 18),
          label: const Text('All stores'),
        ),
      ],
      child: AsyncValueView(
        value: async,
        onRetry: () =>
            ref.invalidate(marketplaceDetailProvider(widget.store.tenantId)),
        data: (detail) {
          _hydrate(detail.listing);
          final offered = detail.items.where((i) => !i.isHidden).length;
          final untagged = detail.items.where((i) => i.dishTags.isEmpty).length;
          final rows = _itemSearch.isEmpty
              ? detail.items
              : detail.items
                  .where((i) => i.name.toLowerCase().contains(_itemSearch))
                  .toList();

          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
            children: [
              if (!detail.listing.isDiscoverable)
                const _Notice(
                  icon: Icons.visibility_off_outlined,
                  text:
                      'This store is not on the marketplace, so none of the '
                      'settings below are in use yet. Publish it from the '
                      'Marketplace list when it is ready.',
                ),
              _SectionCard(
                title: 'Where it is',
                hint:
                    'Asetena ranks and filters restaurants by distance. Without '
                    'coordinates this store is offered to every customer, '
                    'including people it cannot deliver to.',
                children: [
                  _Field(label: 'Area (neighbourhood)', controller: _area, hint: 'Osu'),
                  _Field(label: 'City', controller: _city, hint: 'Accra'),
                  _Field(label: 'Region', controller: _region, hint: 'Greater Accra'),
                  _Field(label: 'Latitude', controller: _lat, hint: '5.5560'),
                  _Field(label: 'Longitude', controller: _lng, hint: '-0.1821'),
                  _Field(
                      label: 'Delivery radius (km)',
                      controller: _radius,
                      hint: 'Leave blank for the platform default'),
                  _Field(
                    label: 'Service areas',
                    controller: _serviceAreas,
                    hint: 'osu, labone — overrides distance where you know better',
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _SectionCard(
                title: 'What it charges',
                hint:
                    'The delivery fee here is what a WhatsApp customer is quoted, '
                    'and what the rider collects when the order does not match one '
                    'of the shop\'s own delivery zones.',
                children: [
                  _Field(label: 'Delivery fee (GH₵)', controller: _fee, hint: '20.00'),
                  _Field(label: 'Minimum order (GH₵)', controller: _minOrder, hint: '30.00'),
                  _Field(label: 'Prep time (minutes)', controller: _prep, hint: '35'),
                ],
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  onPressed: _saving ? null : _save,
                  icon: const Icon(Icons.save_rounded, size: 18),
                  label: Text(_saving ? 'Saving…' : 'Save listing'),
                ),
              ),
              const SizedBox(height: 24),
              Text('Menu on the marketplace', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text(
                '$offered of ${detail.items.length} dishes are offered on WhatsApp. '
                'Holding one back does not touch the shop\'s POS or its own '
                'storefront — only this marketplace loses it.',
                style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal600),
              ),
              if (untagged > 0) ...[
                const SizedBox(height: 8),
                _Notice(
                  icon: Icons.search_off_rounded,
                  text:
                      '$untagged ${untagged == 1 ? 'dish has' : 'dishes have'} no '
                      'searchable words, so a customer asking for them by name will '
                      'not find them. Renaming the item in the store\'s catalogue is '
                      'usually the fix.',
                ),
              ],
              if (detail.categories.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text('Sections',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final c in detail.categories)
                      FilterChip(
                        label: Text('${c.name} (${c.itemCount})'),
                        selected: !c.isHidden,
                        onSelected: _saving ? null : (_) => _toggleCategory(detail, c),
                        avatar: Icon(
                          c.isHidden ? Icons.visibility_off_rounded : Icons.check_rounded,
                          size: 16,
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 16),
              TextField(
                onChanged: (v) => setState(() => _itemSearch = v.trim().toLowerCase()),
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search_rounded, size: 20),
                  hintText: 'Search dishes…',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              if (rows.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Center(
                    child: Text(
                      detail.items.isEmpty
                          ? 'This store has nothing on its public menu, so it cannot '
                              'match a dish on WhatsApp no matter how close it is.'
                          : 'No dishes match that search.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal600),
                    ),
                  ),
                )
              else
                for (final item in rows)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _ItemRow(
                      item: item,
                      // A dish inside a hidden section is already off the
                      // marketplace; its own switch would be a lie.
                      lockedByCategory: item.categoryId != null &&
                          detail.listing.hiddenCategoryIds.contains(item.categoryId),
                      busy: _saving,
                      onToggle: () => _toggleItem(detail, item),
                    ),
                  ),
            ],
          );
        },
      ),
    );
  }
}

class _ItemRow extends StatelessWidget {
  const _ItemRow({
    required this.item,
    required this.lockedByCategory,
    required this.busy,
    required this.onToggle,
  });

  final MarketplaceMenuItem item;
  final bool lockedByCategory;
  final bool busy;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(item.name,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                          overflow: TextOverflow.ellipsis),
                    ),
                    const SizedBox(width: 8),
                    if (!item.isAvailable)
                      const StatusChip('Sold out', tone: StatusTone.warning),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    _cedis(item.pricePesewas),
                    if (item.categoryName != null) item.categoryName!,
                    if (item.dishTags.isNotEmpty)
                      item.dishTags.join(' · ')
                    else
                      'no searchable words',
                  ].join('  •  '),
                  style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal600),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (lockedByCategory)
            const Tooltip(
              message: 'Its whole section is held back',
              child: Icon(Icons.lock_outline_rounded,
                  size: 18, color: AppColors.charcoal700),
            )
          else
            Switch(
              value: !item.isHidden,
              onChanged: busy ? null : (_) => onToggle(),
            ),
        ],
      ),
    );
  }
}

// ===========================================================================
// Small shared bits.
// ===========================================================================

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.children,
    this.hint,
  });

  final String title;
  final String? hint;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          if (hint != null) ...[
            const SizedBox(height: 4),
            Text(hint!,
                style: const TextStyle(
                    fontSize: 12.5, color: AppColors.charcoal600)),
          ],
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, c) {
              final perRow = c.maxWidth >= 640 ? 2 : 1;
              const gap = 12.0;
              final w = (c.maxWidth - gap * (perRow - 1)) / perRow;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final child in children) SizedBox(width: w, child: child),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({required this.label, required this.controller, this.hint});

  final String label;
  final TextEditingController controller;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        isDense: true,
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.cream100,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: AppColors.charcoal700),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text,
                style: const TextStyle(
                    fontSize: 12.5, color: AppColors.charcoal600)),
          ),
        ],
      ),
    );
  }
}
