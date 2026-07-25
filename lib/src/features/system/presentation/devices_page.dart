import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';
import 'store_picker_list.dart';

// ===========================================================================
// DEVICES — our hardware, out with the stores.
//
// This section records ASSIGNMENTS, not an asset register: the register
// (procurement, purchase records, warranty) is managed elsewhere, so a row
// here answers one question — "which store has this unit, since when, and is
// it still out?". `Asset tag` is the seam back to the register.
//
// Two ways in, because operators arrive with two different questions:
//   "what does this store have?"  → pick a store (the master-detail below)
//   "who has serial X?"           → search, which queries the whole fleet
// ===========================================================================

/// Icon per device type — the list is scanned, not read.
IconData deviceIcon(String type) => switch (type) {
      'LAPTOP' => Icons.laptop_mac_rounded,
      'DESKTOP' => Icons.desktop_windows_rounded,
      'TABLET' => Icons.tablet_mac_rounded,
      'PHONE' => Icons.smartphone_rounded,
      'PRINTER' => Icons.print_rounded,
      'SCANNER' => Icons.qr_code_scanner_rounded,
      'MONITOR' => Icons.monitor_rounded,
      'CASH_DRAWER' => Icons.point_of_sale_rounded,
      'ROUTER' => Icons.router_rounded,
      _ => Icons.devices_other_rounded,
    };

/// Enough for "front, back, serial plate, signed note" without becoming an
/// album. Mirrors MAX_DEVICE_PHOTOS server-side.
const kMaxDevicePhotos = 8;

StatusTone _statusTone(String status) => switch (status) {
      'ASSIGNED' => StatusTone.success,
      'RETURNED' => StatusTone.neutral,
      'LOST' => StatusTone.danger,
      'DAMAGED' => StatusTone.warning,
      _ => StatusTone.neutral,
    };

class SystemDevicesPage extends ConsumerStatefulWidget {
  const SystemDevicesPage({super.key});

  @override
  ConsumerState<SystemDevicesPage> createState() => _SystemDevicesPageState();
}

class _SystemDevicesPageState extends ConsumerState<SystemDevicesPage> {
  SystemTenant? _selected;
  String _search = '';
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _onSearch(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350),
        () => mounted ? setState(() => _search = v.trim()) : null);
  }

  @override
  Widget build(BuildContext context) {
    final stats = ref.watch(systemStatsProvider).valueOrNull;

    return ConsolePage(
      title: 'Devices',
      subtitle: _selected == null
          ? 'Which store is holding which of our laptops, printers and other kit.'
          : 'Everything this store has been given, and what came back.',
      child: _selected == null
          ? Column(
              children: [
                if (stats != null)
                  ConsoleStatRow([
                    ConsoleStat(
                        label: 'Out with stores',
                        value: '${stats.devicesOut}',
                        accent: AppColors.brand600),
                    ConsoleStat(
                        label: 'Stores holding kit',
                        value: '${stats.storesHoldingDevices}/${stats.storeCount}',
                        accent: AppColors.info),
                    ConsoleStat(
                        label: 'Value out there',
                        value: Formatters.money(stats.devicesOutValue)),
                    ConsoleStat(
                        label: 'Returned / lost',
                        value:
                            '${stats.devicesReturned} / ${stats.devicesUnaccounted}',
                        accent: stats.devicesUnaccounted > 0
                            ? AppColors.danger
                            : AppColors.charcoal900),
                  ]),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                  child: TextField(
                    onChanged: _onSearch,
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search_rounded, size: 20),
                      hintText:
                          'Find a device by serial, asset tag, brand or store',
                      isDense: true,
                    ),
                  ),
                ),
                Expanded(
                  child: _search.isEmpty
                      // No search = the browse view: every store, with how
                      // much of our kit it is holding.
                      ? ConsoleStoreList(
                          onSelect: (t) => setState(() => _selected = t),
                          subtitle: (t) => t.devicesAssigned == 0
                              ? 'No devices assigned'
                              : '${t.devicesAssigned} '
                                  '${t.devicesAssigned == 1 ? 'device' : 'devices'} out'
                                  '${t.deviceCount > t.devicesAssigned ? ' · ${t.deviceCount - t.devicesAssigned} closed' : ''}',
                          trailing: (t) => t.devicesAssigned == 0
                              ? const Icon(Icons.chevron_right_rounded,
                                  color: AppColors.charcoal400)
                              : StatusChip('${t.devicesAssigned}',
                                  tone: StatusTone.brand,
                                  icon: Icons.devices_other_rounded),
                        )
                      : _FleetResults(
                          search: _search,
                          onOpenStore: (device) => setState(() => _selected =
                              _stubTenant(device)),
                        ),
                ),
              ],
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
              children: [
                ConsoleDetailHeader(
                  store: _selected!,
                  onBack: () => setState(() => _selected = null),
                  onRefresh: () =>
                      ref.invalidate(storeDevicesProvider(_selected!.id)),
                ),
                const SizedBox(height: 12),
                StoreDevicesSection(
                  tenantId: _selected!.id,
                  storeName: _selected!.name,
                ),
              ],
            ),
    );
  }

  /// A fleet-search hit carries only its store's id/name/slug, which is all
  /// the detail view needs to load and edit that store's devices.
  SystemTenant _stubTenant(TenantDevice d) => SystemTenant(
        id: d.tenantId,
        slug: d.tenantSlug ?? '',
        name: d.tenantName ?? 'Store',
        status: '',
        ownerEmail: '',
        userCount: 0,
        productCount: 0,
        branchCount: 0,
        billingConfigured: true,
        billingWarning: false,
        billingInGrace: false,
        billingBlocked: false,
      );
}

// ─────────────────────── fleet search results ───────────────────────

/// Flat, cross-store results for "who has serial X?". Each row names its
/// store; tapping opens that store's devices.
class _FleetResults extends ConsumerWidget {
  const _FleetResults({required this.search, required this.onOpenStore});

  final String search;
  final ValueChanged<TenantDevice> onOpenStore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final results = ref.watch(fleetDevicesProvider(search));
    return AsyncValueView<List<TenantDevice>>(
      value: results,
      onRetry: () => ref.invalidate(fleetDevicesProvider(search)),
      data: (list) => list.isEmpty
          ? const EmptyState(
              title: 'No devices match',
              message: 'Try a serial number, asset tag, brand or store name.',
              icon: Icons.devices_other_rounded,
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
              itemCount: list.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final d = list[i];
                return ListTile(
                  leading: Icon(deviceIcon(d.type),
                      size: 22, color: AppColors.charcoal600),
                  title: Row(
                    children: [
                      Flexible(
                        child: Text(
                          d.title.isEmpty ? d.typeLabel : d.title,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(width: 8),
                      StatusChip(d.statusLabel, tone: _statusTone(d.status)),
                    ],
                  ),
                  subtitle: Text(
                    [
                      d.tenantName ?? 'Unknown store',
                      d.typeLabel,
                      if (d.serialNumber != null) 'SN ${d.serialNumber}',
                      if (d.assetTag != null) 'Tag ${d.assetTag}',
                    ].join(' · '),
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded,
                      color: AppColors.charcoal400),
                  onTap: () => onOpenStore(d),
                );
              },
            ),
    );
  }
}

// ─────────────────────── per-store devices ───────────────────────

/// One store's device assignments, with the actions to record and close them.
///
/// Shrink-wrapped so it drops into any scrolling detail view — it is used both
/// by this section and by the Stores page's store-information view.
class StoreDevicesSection extends ConsumerWidget {
  const StoreDevicesSection({
    super.key,
    required this.tenantId,
    required this.storeName,
  });

  final String tenantId;
  final String storeName;

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final saved = await showDeviceEditor(context, ref,
        tenantId: tenantId, storeName: storeName);
    if (saved == true) ref.invalidate(storeDevicesProvider(tenantId));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final devices = ref.watch(storeDevicesProvider(tenantId));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text('Our devices with this store',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            ),
            FilledButton.icon(
              onPressed: () => _add(context, ref),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Assign device'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        const Text(
          'Laptops, printers and other kit we have handed over. The device '
          'register itself is managed elsewhere — this records who is holding '
          'what, since when, and what has come back.',
          style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 12),
        AsyncValueView<List<TenantDevice>>(
          value: devices,
          onRetry: () => ref.invalidate(storeDevicesProvider(tenantId)),
          loading: const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: CircularProgressIndicator()),
          ),
          data: (list) {
            if (list.isEmpty) {
              return AppCard(
                child: Row(
                  children: [
                    const Icon(Icons.devices_other_rounded,
                        size: 22, color: AppColors.charcoal400),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text(
                        'No devices recorded for this store yet.',
                        style: TextStyle(
                            fontSize: 13, color: AppColors.charcoal600),
                      ),
                    ),
                    TextButton(
                      onPressed: () => _add(context, ref),
                      child: const Text('Assign one'),
                    ),
                  ],
                ),
              );
            }
            final out = list.where((d) => d.isOut).toList();
            final closed = list.where((d) => !d.isOut).toList();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (out.isNotEmpty)
                  AppCard(
                    padding: EdgeInsets.zero,
                    child: Column(
                      children: [
                        for (var i = 0; i < out.length; i++) ...[
                          if (i > 0) const Divider(height: 1),
                          _DeviceTile(
                              device: out[i],
                              tenantId: tenantId,
                              storeName: storeName),
                        ],
                      ],
                    ),
                  ),
                // Closed rows stay out of the way but never disappear — a
                // return is history, not a delete.
                if (closed.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Theme(
                    data: Theme.of(context)
                        .copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      tilePadding: const EdgeInsets.symmetric(horizontal: 4),
                      childrenPadding: EdgeInsets.zero,
                      title: Text(
                        'Closed — ${closed.length} '
                        '${closed.length == 1 ? 'device' : 'devices'} returned '
                        'or written off',
                        style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.charcoal600),
                      ),
                      children: [
                        AppCard(
                          padding: EdgeInsets.zero,
                          child: Column(
                            children: [
                              for (var i = 0; i < closed.length; i++) ...[
                                if (i > 0) const Divider(height: 1),
                                _DeviceTile(
                                    device: closed[i],
                                    tenantId: tenantId,
                                    storeName: storeName),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ],
    );
  }
}

class _DeviceTile extends ConsumerWidget {
  const _DeviceTile({
    required this.device,
    required this.tenantId,
    required this.storeName,
  });

  final TenantDevice device;
  final String tenantId;
  final String storeName;

  Future<void> _run(
    BuildContext context,
    WidgetRef ref,
    Future<void> Function() action,
    String done,
  ) async {
    try {
      await action();
      ref.invalidate(storeDevicesProvider(tenantId));
      ref.invalidate(systemStatsProvider);
      // The whole family: the Stores list's device chip is keyed by whatever
      // search text is active, not just the empty one.
      ref.invalidate(systemTenantsProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text(done)));
      }
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e.message), backgroundColor: AppColors.danger));
      }
    }
  }

  Future<void> _setStatus(
      BuildContext context, WidgetRef ref, String status) async {
    await _run(
      context,
      ref,
      () => ref
          .read(systemRepositoryProvider)
          .updateDevice(device.id, DeviceDraft.statusOnly(status)),
      status == 'ASSIGNED'
          ? '${device.typeLabel} is out with $storeName again'
          : '${device.typeLabel} marked ${TenantDevice.statusLabels[status]!.toLowerCase()}',
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this record?'),
        content: const Text(
          'Use this only for a row recorded in error. A device that came back '
          'should be marked returned instead, so the history survives.',
          style: TextStyle(fontSize: 13.5, color: AppColors.charcoal600),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete record'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await _run(
      context,
      ref,
      () => ref.read(systemRepositoryProvider).deleteDevice(device.id),
      'Device record deleted',
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final identity = [
      device.typeLabel,
      if (device.serialNumber != null && device.serialNumber!.isNotEmpty)
        'SN ${device.serialNumber}',
      if (device.assetTag != null && device.assetTag!.isNotEmpty)
        'Tag ${device.assetTag}',
      if (device.color != null && device.color!.isNotEmpty) device.color!,
    ].join(' · ');

    final assignment = [
      if (device.assignedAt != null)
        'Given ${Formatters.date(device.assignedAt!)}',
      if (device.returnedAt != null)
        '${device.status == 'RETURNED' ? 'Returned' : 'Closed'} '
            '${Formatters.date(device.returnedAt!)}',
      if (device.assignedToName != null && device.assignedToName!.isNotEmpty)
        'To ${device.assignedToName}',
      if (device.location != null && device.location!.isNotEmpty)
        device.location!,
      if (device.condition != null) 'Condition ${device.condition!.toLowerCase()}',
      if (device.amount != null && device.amount! > 0)
        Formatters.money(device.amount!),
    ].join('  ·  ');

    return ListTile(
      isThreeLine: true,
      leading: Icon(deviceIcon(device.type),
          size: 24,
          color: device.isOut ? AppColors.brand600 : AppColors.charcoal400),
      title: Row(
        children: [
          Flexible(
            child: Text(
              device.title.isEmpty ? device.typeLabel : device.title,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 8),
          StatusChip(device.statusLabel, tone: _statusTone(device.status)),
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 2),
          Text(identity,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 2),
          Text(assignment,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.mono(
                  size: 11, color: AppColors.charcoal500)),
          if (device.note != null && device.note!.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(device.note!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 11.5,
                    fontStyle: FontStyle.italic,
                    color: AppColors.charcoal500)),
          ],
          if (device.photoUrls.isNotEmpty)
            _EvidenceStrip(urls: device.photoUrls),
        ],
      ),
      trailing: PopupMenuButton<String>(
        tooltip: 'Device actions',
        icon: const Icon(Icons.more_vert_rounded,
            size: 20, color: AppColors.charcoal500),
        onSelected: (action) async {
          switch (action) {
            case 'edit':
              final saved = await showDeviceEditor(context, ref,
                  tenantId: tenantId, storeName: storeName, existing: device);
              if (saved == true) {
                ref.invalidate(storeDevicesProvider(tenantId));
                ref.invalidate(systemStatsProvider);
              }
            case 'delete':
              await _delete(context, ref);
            default:
              await _setStatus(context, ref, action);
          }
        },
        itemBuilder: (_) => [
          const PopupMenuItem(
            value: 'edit',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.edit_outlined, size: 19),
              title: Text('Edit details'),
            ),
          ),
          if (device.isOut) ...[
            const PopupMenuItem(
              value: 'RETURNED',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.assignment_return_outlined,
                    size: 19, color: AppColors.success),
                title: Text('Mark returned'),
              ),
            ),
            const PopupMenuItem(
              value: 'DAMAGED',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.build_circle_outlined, size: 19),
                title: Text('Mark damaged'),
              ),
            ),
            const PopupMenuItem(
              value: 'LOST',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.report_gmailerrorred_rounded,
                    size: 19, color: AppColors.danger),
                title: Text('Mark lost'),
              ),
            ),
          ] else
            const PopupMenuItem(
              value: 'ASSIGNED',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.redo_rounded,
                    size: 19, color: AppColors.brand600),
                title: Text('Assign again'),
              ),
            ),
          const PopupMenuItem(
            value: 'delete',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.delete_outline_rounded,
                  size: 19, color: AppColors.danger),
              title: Text('Delete record',
                  style: TextStyle(color: AppColors.danger)),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────── evidence viewer ───────────────────────

/// Full-size evidence, swipeable when there is more than one shot.
Future<void> showDevicePhotos(
  BuildContext context,
  List<String> urls, {
  int initialIndex = 0,
}) {
  if (urls.isEmpty) return Future.value();
  return showDialog<void>(
    context: context,
    builder: (ctx) => _PhotoViewer(
      urls: urls,
      initialIndex: initialIndex < 0 ? 0 : initialIndex,
    ),
  );
}

class _PhotoViewer extends StatefulWidget {
  const _PhotoViewer({required this.urls, required this.initialIndex});
  final List<String> urls;
  final int initialIndex;

  @override
  State<_PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<_PhotoViewer> {
  late final PageController _controller =
      PageController(initialPage: widget.initialIndex);
  late int _index = widget.initialIndex;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.black87,
      insetPadding: const EdgeInsets.all(24),
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(
            width: 900,
            height: 620,
            child: PageView.builder(
              controller: _controller,
              itemCount: widget.urls.length,
              onPageChanged: (i) => setState(() => _index = i),
              itemBuilder: (_, i) => InteractiveViewer(
                maxScale: 4,
                child: Image.network(widget.urls[i],
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => const Center(
                          child: Text('This photo could not be loaded',
                              style: TextStyle(color: Colors.white70)),
                        )),
              ),
            ),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: IconButton(
              icon: const Icon(Icons.close_rounded, color: Colors.white),
              onPressed: () => Navigator.of(context).pop(),
            ),
          ),
          if (widget.urls.length > 1)
            Positioned(
              bottom: 12,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text('${_index + 1} / ${widget.urls.length}',
                    style: AppTypography.mono(size: 12, color: Colors.white)),
              ),
            ),
        ],
      ),
    );
  }
}

/// A strip of evidence thumbnails under a device row. Shows the first few and
/// rolls the rest into a "+N" tile; either opens the full-size viewer.
class _EvidenceStrip extends StatelessWidget {
  const _EvidenceStrip({required this.urls});

  final List<String> urls;

  /// Beyond this the row competes with the text it sits under.
  static const max = 4;

  @override
  Widget build(BuildContext context) {
    final shown = urls.take(max).toList();
    final extra = urls.length - shown.length;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          for (var i = 0; i < shown.length; i++)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: InkWell(
                onTap: () => showDevicePhotos(context, urls, initialIndex: i),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.network(shown[i],
                      width: 38,
                      height: 38,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(
                            width: 38,
                            height: 38,
                            color: AppColors.cream200,
                            child: const Icon(Icons.broken_image_outlined,
                                size: 14, color: AppColors.charcoal400),
                          )),
                ),
              ),
            ),
          if (extra > 0)
            InkWell(
              onTap: () =>
                  showDevicePhotos(context, urls, initialIndex: max),
              child: Container(
                width: 38,
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.cream100,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: AppColors.cream400),
                ),
                child: Text('+$extra',
                    style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.charcoal600)),
              ),
            ),
        ],
      ),
    );
  }
}

// ─────────────────────── editor ───────────────────────

/// Add or edit one assignment. Returns true when something was saved.
Future<bool?> showDeviceEditor(
  BuildContext context,
  WidgetRef ref, {
  required String tenantId,
  required String storeName,
  TenantDevice? existing,
}) =>
    showDialog<bool>(
      context: context,
      builder: (_) => _DeviceEditorDialog(
        tenantId: tenantId,
        storeName: storeName,
        existing: existing,
      ),
    );

class _DeviceEditorDialog extends ConsumerStatefulWidget {
  const _DeviceEditorDialog({
    required this.tenantId,
    required this.storeName,
    this.existing,
  });

  final String tenantId;
  final String storeName;
  final TenantDevice? existing;

  @override
  ConsumerState<_DeviceEditorDialog> createState() =>
      _DeviceEditorDialogState();
}

class _DeviceEditorDialogState extends ConsumerState<_DeviceEditorDialog> {
  late String _type = widget.existing?.type ?? 'LAPTOP';
  late String? _condition = widget.existing?.condition;
  late DateTime _assignedAt = widget.existing?.assignedAt ?? DateTime.now();

  late final _brand = TextEditingController(text: widget.existing?.brand ?? '');
  late final _model = TextEditingController(text: widget.existing?.model ?? '');
  late final _serial =
      TextEditingController(text: widget.existing?.serialNumber ?? '');
  late final _assetTag =
      TextEditingController(text: widget.existing?.assetTag ?? '');
  late final _color = TextEditingController(text: widget.existing?.color ?? '');
  late final _receiver =
      TextEditingController(text: widget.existing?.assignedToName ?? '');
  late final _receiverPhone =
      TextEditingController(text: widget.existing?.assignedToPhone ?? '');
  late final _location =
      TextEditingController(text: widget.existing?.location ?? '');
  late final _amount = TextEditingController(
      text: widget.existing?.amount == null
          ? ''
          : widget.existing!.amount!.toStringAsFixed(2));
  late final _note = TextEditingController(text: widget.existing?.note ?? '');

  /// Evidence photos already uploaded (URLs). Edited in place; the full list
  /// is sent on save, so removing one here removes it from the record.
  late final List<String> _photos = [...?widget.existing?.photoUrls];

  bool _saving = false;
  int _uploading = 0;

  bool get _isEdit => widget.existing != null;

  @override
  void dispose() {
    _brand.dispose();
    _model.dispose();
    _serial.dispose();
    _assetTag.dispose();
    _color.dispose();
    _receiver.dispose();
    _receiverPhone.dispose();
    _location.dispose();
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  String? _text(TextEditingController c) {
    final v = c.text.trim();
    // On edit an empty box means "clear it"; on create it means "not set".
    return _isEdit ? v : (v.isEmpty ? null : v);
  }

  void _snack(String message, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message),
        backgroundColor: danger ? AppColors.danger : null));
  }

  /// Pick and upload evidence photos. `pickMultiImage` is images-only by
  /// construction, and the server rejects any other type at the boundary —
  /// so a PDF can never end up standing in for a photo of the handover.
  Future<void> _addPhotos() async {
    final room = kMaxDevicePhotos - _photos.length;
    if (room <= 0) {
      _snack('A device can carry at most $kMaxDevicePhotos photos');
      return;
    }
    final List<XFile> picked;
    try {
      picked = await ImagePicker()
          .pickMultiImage(imageQuality: 75, maxWidth: 1800);
    } catch (e) {
      _snack('Could not open the photo picker: $e', danger: true);
      return;
    }
    if (picked.isEmpty) return;

    final take = picked.take(room).toList();
    if (picked.length > room) {
      _snack('Only $room more ${room == 1 ? 'photo fits' : 'photos fit'} — '
          'the rest were skipped');
    }

    setState(() => _uploading += take.length);
    final repo = ref.read(systemRepositoryProvider);
    for (final file in take) {
      try {
        final bytes = await file.readAsBytes();
        final url = await repo.uploadDevicePhoto(
          bytes,
          file.name,
          mimeType: file.mimeType,
          tenantId: widget.tenantId,
        );
        if (!mounted) return;
        setState(() {
          _photos.add(url);
          _uploading--;
        });
      } on ApiException catch (e) {
        if (!mounted) return;
        setState(() => _uploading--);
        _snack('${file.name}: ${e.detailedMessage}', danger: true);
      } catch (e) {
        if (!mounted) return;
        setState(() => _uploading--);
        _snack('${file.name}: $e', danger: true);
      }
    }
  }

  Future<void> _save() async {
    final brand = _brand.text.trim();
    if (brand.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Brand is required — e.g. HP, Epson, Samsung'),
          backgroundColor: AppColors.danger));
      return;
    }
    final amountText = _amount.text.trim();
    final amount = amountText.isEmpty ? null : double.tryParse(amountText);
    if (amountText.isNotEmpty && (amount == null || amount < 0)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Enter a valid value, or leave it blank'),
          backgroundColor: AppColors.danger));
      return;
    }
    if (_uploading > 0) {
      _snack('Still uploading — give the photos a moment');
      return;
    }

    final draft = DeviceDraft(
      type: _type,
      brand: brand,
      model: _text(_model),
      serialNumber: _text(_serial),
      assetTag: _text(_assetTag),
      color: _text(_color),
      condition: _condition,
      assignedAt: _assignedAt,
      assignedToName: _text(_receiver),
      assignedToPhone: _text(_receiverPhone),
      location: _text(_location),
      amount: amount,
      sendAmount: _isEdit, // an emptied box clears the value
      note: _text(_note),
      photoUrls: _photos, // full list — a removal here is a removal there
    );

    setState(() => _saving = true);
    try {
      final repo = ref.read(systemRepositoryProvider);
      if (_isEdit) {
        await repo.updateDevice(widget.existing!.id, draft);
      } else {
        await repo.assignDevice(widget.tenantId, draft);
      }
      ref.invalidate(storeDevicesProvider(widget.tenantId));
      ref.invalidate(systemStatsProvider);
      // The whole family: the Stores list's device chip is keyed by whatever
      // search text is active, not just the empty one.
      ref.invalidate(systemTenantsProvider);
      if (mounted) Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e.detailedMessage),
            backgroundColor: AppColors.danger));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_isEdit ? 'Edit device' : 'Assign device to ${widget.storeName}'),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'One row per physical unit — two printers means two rows, so '
                'each serial keeps its own return date.',
                style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: _labelled(
                      'Device type',
                      DropdownButtonFormField<String>(
                        initialValue: _type,
                        isExpanded: true,
                        decoration: _dense(),
                        items: [
                          for (final e in TenantDevice.typeLabels.entries)
                            DropdownMenuItem(
                                value: e.key,
                                child: Row(
                                  children: [
                                    Icon(deviceIcon(e.key),
                                        size: 16,
                                        color: AppColors.charcoal500),
                                    const SizedBox(width: 8),
                                    Flexible(
                                        child: Text(e.value,
                                            overflow: TextOverflow.ellipsis)),
                                  ],
                                )),
                        ],
                        onChanged: (v) => setState(() => _type = v ?? _type),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _labelled(
                      'Condition when given',
                      DropdownButtonFormField<String?>(
                        initialValue: _condition,
                        isExpanded: true,
                        decoration: _dense(),
                        items: const [
                          DropdownMenuItem(value: null, child: Text('—')),
                          DropdownMenuItem(value: 'NEW', child: Text('New')),
                          DropdownMenuItem(value: 'GOOD', child: Text('Good')),
                          DropdownMenuItem(value: 'FAIR', child: Text('Fair')),
                          DropdownMenuItem(value: 'POOR', child: Text('Poor')),
                        ],
                        onChanged: (v) => setState(() => _condition = v),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                      child: _field(_brand, 'Brand', hint: 'HP, Epson, Samsung')),
                  const SizedBox(width: 12),
                  Expanded(
                      child: _field(_model, 'Model',
                          hint: 'EliteBook 840, TM-T20')),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                      child: _field(_serial, 'Serial number',
                          hint: 'as printed on the unit', mono: true)),
                  const SizedBox(width: 12),
                  Expanded(
                      child: _field(_assetTag, 'Asset tag',
                          hint: 'id in the device register', mono: true)),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(child: _field(_color, 'Colour', hint: 'silver')),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _labelled(
                      'Given on',
                      InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () async {
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: _assignedAt,
                            firstDate: DateTime(2020),
                            lastDate: DateTime.now()
                                .add(const Duration(days: 365)),
                          );
                          if (picked != null) {
                            setState(() => _assignedAt = picked);
                          }
                        },
                        child: InputDecorator(
                          decoration: _dense(),
                          child: Row(
                            children: [
                              const Icon(Icons.event_rounded,
                                  size: 16, color: AppColors.charcoal500),
                              const SizedBox(width: 8),
                              Text(Formatters.date(_assignedAt),
                                  style: const TextStyle(fontSize: 13.5)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                      child: _field(_receiver, 'Received by',
                          hint: 'who signed for it')),
                  const SizedBox(width: 12),
                  Expanded(
                      child: _field(_receiverPhone, 'Their phone',
                          hint: '0244123456')),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                      child: _field(_location, 'Where it sits',
                          hint: 'Osu branch — front counter')),
                  const SizedBox(width: 12),
                  Expanded(
                      child: _field(_amount, 'Value (GH₵)',
                          hint: '0.00', mono: true)),
                ],
              ),
              const SizedBox(height: 12),
              _field(_note, 'Note', hint: 'anything worth remembering',
                  maxLines: 2),
              const SizedBox(height: 16),
              _photosSection(),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed:
                _saving ? null : () => Navigator.of(context).pop(false),
            child: const Text('Cancel')),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  height: 16,
                  width: 16,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : Text(_isEdit ? 'Save changes' : 'Record assignment'),
        ),
      ],
    );
  }

  /// Handover evidence: what the unit looked like when it left us. Thumbnails
  /// with a remove button, an "add" tile, and one busy tile per upload still
  /// in flight.
  Widget _photosSection() {
    final full = _photos.length + _uploading >= kMaxDevicePhotos;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text('Evidence photos',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.charcoal700)),
            ),
            Text('${_photos.length}/$kMaxDevicePhotos',
                style: AppTypography.mono(
                    size: 11, color: AppColors.charcoal400)),
          ],
        ),
        const SizedBox(height: 2),
        const Text(
          'Photos of the unit as handed over — serial plate, condition, the '
          'signed note. Images only, and the store can neither see nor delete '
          'them.',
          style: TextStyle(fontSize: 11.5, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final url in _photos) _thumb(url),
            for (var i = 0; i < _uploading; i++) _busyTile(),
            if (!full) _addTile(),
          ],
        ),
      ],
    );
  }

  Widget _thumb(String url) => SizedBox(
        width: 84,
        height: 84,
        child: Stack(
          children: [
            Positioned.fill(
              child: InkWell(
                onTap: () => showDevicePhotos(context, _photos,
                    initialIndex: _photos.indexOf(url)),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.network(url,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(
                            color: AppColors.cream200,
                            child: const Icon(Icons.broken_image_outlined,
                                size: 20, color: AppColors.charcoal400),
                          )),
                ),
              ),
            ),
            Positioned(
              top: 2,
              right: 2,
              child: Material(
                color: Colors.black54,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => setState(() => _photos.remove(url)),
                  child: const Padding(
                    padding: EdgeInsets.all(3),
                    child: Icon(Icons.close_rounded,
                        size: 14, color: Colors.white),
                  ),
                ),
              ),
            ),
          ],
        ),
      );

  Widget _busyTile() => Container(
        width: 84,
        height: 84,
        decoration: BoxDecoration(
          color: AppColors.cream100,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.cream400),
        ),
        child: const Center(
          child: SizedBox(
              height: 18,
              width: 18,
              child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      );

  Widget _addTile() => InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: _addPhotos,
        child: Container(
          width: 84,
          height: 84,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.cream400),
          ),
          child: const Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.add_a_photo_outlined,
                  size: 20, color: AppColors.charcoal500),
              SizedBox(height: 4),
              Text('Add photos',
                  style:
                      TextStyle(fontSize: 10.5, color: AppColors.charcoal500)),
            ],
          ),
        ),
      );

  InputDecoration _dense() => InputDecoration(
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      );

  Widget _labelled(String label, Widget child) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.charcoal700)),
          const SizedBox(height: 6),
          child,
        ],
      );

  Widget _field(
    TextEditingController c,
    String label, {
    String? hint,
    bool mono = false,
    int maxLines = 1,
  }) =>
      _labelled(
        label,
        TextField(
          controller: c,
          maxLines: maxLines,
          style: mono ? AppTypography.mono(size: 13) : null,
          decoration: _dense().copyWith(hintText: hint),
        ),
      );
}
