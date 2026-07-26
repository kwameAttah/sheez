import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/setup_status.dart';
import '../application/acting_tenant_controller.dart';
import '../data/system_repository.dart';
import 'add_store_sheet.dart';
import 'agent_access_card.dart';
import 'console_scaffold.dart';
import 'devices_page.dart';
import 'product_images_sheet.dart';

/// The console's home: every store on the platform with its billing state —
/// the cross-tenant subscription overview (chips derive from the SAME pure
/// state function as enforcement, so they can never disagree).
///
///  - tap a row → the store's full record (contact, billing, size, money, and
///    the devices of ours it is holding)
///  - "Manage store" → console pick; the per-store sections light up
///  - "Log in as" → full support session inside their app (Support login page)
class StoresTab extends ConsumerStatefulWidget {
  const StoresTab({super.key});

  @override
  ConsumerState<StoresTab> createState() => _StoresTabState();
}

class _StoresTabState extends ConsumerState<StoresTab> {
  String _search = '';
  Timer? _debounce;
  bool _busy = false;

  /// The store whose record is open. Null = the list.
  SystemTenant? _selected;

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _onSearch(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) setState(() => _search = value.trim());
    });
  }

  StatusTone _toneFor(SystemTenant t) => switch (t.billingStateLabel) {
        'Blocked' => StatusTone.danger,
        'In grace' => StatusTone.warning,
        'Renewal due' => StatusTone.warning,
        'Active' => StatusTone.success,
        _ => StatusTone.neutral,
      };

  Future<void> _runAction(
    SystemTenant t,
    Future<void> Function() action,
    String doneMessage,
  ) async {
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(systemTenantsProvider);
      ref.invalidate(systemStatsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text(doneMessage)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('$e'), backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Suspension locks the store's staff out, so it wants a reason on record.
  Future<void> _suspend(SystemTenant t) async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Suspend ${t.name}?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Staff of this store will no longer be able to sign in, and its '
              'app is blocked until it is reactivated. The reason is stored on '
              'the store and in the platform audit.',
              style: TextStyle(fontSize: 13, color: AppColors.charcoal600),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              maxLength: 300,
              decoration: const InputDecoration(
                labelText: 'Reason',
                hintText: 'e.g. Repeated chargebacks — pending review',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('Suspend store'),
          ),
        ],
      ),
    );
    if (reason == null || !mounted) return;
    if (reason.length < 3) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('A short reason is required to suspend a store'),
          backgroundColor: AppColors.danger));
      return;
    }
    await _runAction(
      t,
      () => ref.read(systemRepositoryProvider).suspendTenant(t.id, reason),
      '${t.name} suspended',
    );
  }

  Future<void> _confirmAnd(
    SystemTenant t, {
    required String title,
    required String message,
    required String confirmLabel,
    required Future<void> Function() action,
    required String doneMessage,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message,
            style:
                const TextStyle(fontSize: 13.5, color: AppColors.charcoal600)),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _runAction(t, action, doneMessage);
  }

  Future<void> _manage(SystemTenant t) async {
    setState(() => _busy = true);
    try {
      await ref
          .read(actingTenantControllerProvider.notifier)
          .start(t, mode: 'CONSOLE');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
            SnackBar(content: Text('Now managing ${t.name}')));
      // Land the operator on the store's Subscription editor — the most
      // common reason to drill into a store from this list.
      context.go('/system/subscription');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Could not select store: $e'),
            backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// A failed provisioning leaves the store in PENDING_SETUP; retry finishes
  /// the job and mints a FRESH owner temp password (shown once).
  Future<void> _retrySetup(SystemTenant t) async {
    setState(() => _busy = true);
    try {
      final result =
          await ref.read(systemRepositoryProvider).reprovisionTenant(t.id);
      ref.invalidate(systemTenantsProvider);
      ref.invalidate(systemStatsProvider);
      if (mounted) {
        await showTempPasswordDialog(
          context,
          storeName: t.name,
          ownerEmail: t.ownerEmail,
          tempPassword: result.tempPassword,
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Retry failed: $e'),
            backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The lifecycle menu, shared by the list rows and the open record.
  List<PopupMenuEntry<String>> _actionItems(SystemTenant t,
          {bool includeManage = true}) =>
      [
        if (includeManage)
          const PopupMenuItem(
            value: 'manage',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.tune_rounded, size: 19),
              title: Text('Manage store'),
            ),
          ),
        if (t.status == 'PENDING_SETUP')
          const PopupMenuItem(
            value: 'retry-setup',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.build_circle_outlined, size: 19),
              title: Text('Retry setup'),
            ),
          ),
        if (t.status == 'TRIAL')
          const PopupMenuItem(
            value: 'activate',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.verified_outlined, size: 19),
              title: Text('End trial (activate)'),
            ),
          ),
        if (t.status == 'ACTIVE' || t.status == 'TRIAL')
          const PopupMenuItem(
            value: 'suspend',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.pause_circle_outlined,
                  size: 19, color: AppColors.danger),
              title: Text('Suspend…',
                  style: TextStyle(color: AppColors.danger)),
            ),
          ),
        if (t.status == 'SUSPENDED')
          const PopupMenuItem(
            value: 'reactivate',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.play_circle_outline_rounded,
                  size: 19, color: AppColors.success),
              title: Text('Reactivate'),
            ),
          ),
      ];

  void _onAction(SystemTenant t, String action) => switch (action) {
        'manage' => _manage(t),
        'retry-setup' => _retrySetup(t),
        'suspend' => _suspend(t),
        'reactivate' => _confirmAnd(
            t,
            title: 'Reactivate ${t.name}?',
            message: 'Staff can sign in again and the store\'s app comes back '
                'immediately.',
            confirmLabel: 'Reactivate',
            action: () =>
                ref.read(systemRepositoryProvider).reactivateTenant(t.id),
            doneMessage: '${t.name} reactivated',
          ),
        'activate' => _confirmAnd(
            t,
            title: 'End trial for ${t.name}?',
            message: 'The store\'s status becomes ACTIVE and the trial marker '
                'is cleared. Billing dates are managed on the Subscription '
                'page.',
            confirmLabel: 'End trial',
            action: () =>
                ref.read(systemRepositoryProvider).activateTenant(t.id),
            doneMessage: '${t.name} is now ACTIVE',
          ),
        _ => null,
      };

  @override
  Widget build(BuildContext context) {
    final acting = ref.watch(actingTenantControllerProvider).valueOrNull;
    final results = ref.watch(systemTenantsProvider(_search));
    final stats = ref.watch(systemStatsProvider).valueOrNull;

    if (_selected != null) {
      // Re-read the open store from the (invalidated-on-action) list, so the
      // record reflects a suspend/activate without a manual refresh.
      var fresh = _selected!;
      for (final t in results.valueOrNull?.tenants ?? const <SystemTenant>[]) {
        if (t.id == fresh.id) {
          fresh = t;
          break;
        }
      }
      return _StoreRecord(
        store: fresh,
        isCurrent: acting?.tenantId == fresh.id,
        busy: _busy,
        tone: _toneFor(fresh),
        onBack: () => setState(() => _selected = null),
        onManage: () => _manage(fresh),
        onRefresh: () {
          ref.invalidate(systemTenantsProvider(_search));
          ref.invalidate(storeDevicesProvider(fresh.id));
          ref.invalidate(tenantSetupProvider(fresh.id));
          ref.invalidate(agentKeysProvider(fresh.id));
        },
        actionItems: _actionItems(fresh, includeManage: false),
        onAction: (a) => _onAction(fresh, a),
      );
    }

    return Column(
      children: [
        if (stats != null)
          ConsoleStatRow([
            ConsoleStat(
                label: 'Stores',
                value: '${stats.storeCount}',
                accent: AppColors.brand600),
            ConsoleStat(
                label: 'On subscription',
                value: '${stats.onSubscription}',
                accent: AppColors.success),
            ConsoleStat(
                label: 'On trial',
                value: '${stats.onTrial}',
                accent: AppColors.info),
            ConsoleStat(
                label: 'Needs attention',
                value: '${stats.needsAttention}',
                accent: stats.needsAttention > 0
                    ? AppColors.danger
                    : AppColors.charcoal900),
          ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  onChanged: _onSearch,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search_rounded, size: 20),
                    hintText: 'Search stores by name, slug or owner email',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _busy ? null : () => showAddStoreSheet(context),
                icon: const Icon(Icons.add_business_rounded, size: 18),
                label: const Text('Add store'),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh_rounded, size: 20),
                onPressed: () {
                  ref.invalidate(systemTenantsProvider);
                  ref.invalidate(systemStatsProvider);
                },
              ),
            ],
          ),
        ),
        Expanded(
          child: AsyncValueView(
            value: results,
            onRetry: () => ref.invalidate(systemTenantsProvider(_search)),
            data: (page) => page.tenants.isEmpty
                ? const EmptyState(
                    title: 'No stores match',
                    message: 'Try a different search.',
                    icon: Icons.storefront_outlined,
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                    itemCount: page.tenants.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final t = page.tenants[i];
                      final isCurrent = acting?.tenantId == t.id;
                      final expiry = t.billingExpiresAt;
                      final identityBits = [
                        t.slug,
                        t.ownerEmail,
                        if (t.phone != null && t.phone!.isNotEmpty) t.phone!,
                        if (t.billingMode != null && expiry != null)
                          '${t.billingMode == 'TRIAL' ? 'Trial ends' : 'Subscription ends'} '
                              '${Formatters.date(expiry)}'
                              '${t.billingDaysLeft != null ? ' (${t.billingDaysLeft}d)' : ''}'
                        else if (!t.billingConfigured)
                          'No billing line set',
                      ];
                      final statBits = [
                        '${t.userCount} ${t.userCount == 1 ? 'user' : 'users'}',
                        '${t.productCount} ${t.productCount == 1 ? 'product' : 'products'}',
                        '${t.branchCount} ${t.branchCount == 1 ? 'branch' : 'branches'}',
                        'media ${t.mediaImages}/${t.mediaMaxImages} · '
                            '${_prettyBytes(t.mediaBytes)}/${_prettyBytes(t.mediaMaxBytes)}',
                        t.lastActivityAt != null
                            ? 'Last active ${Formatters.smartDate(t.lastActivityAt!)}'
                            : 'Never active',
                      ];
                      return ListTile(
                        dense: false,
                        isThreeLine: true,
                        contentPadding:
                            const EdgeInsets.symmetric(vertical: 4),
                        enabled: !_busy,
                        selected: isCurrent,
                        leading: CircleAvatar(
                          radius: 18,
                          backgroundColor: AppColors.cream100,
                          child: Text(
                            t.name.isEmpty
                                ? '?'
                                : t.name.characters.first.toUpperCase(),
                            style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: AppColors.charcoal700),
                          ),
                        ),
                        title: Row(
                          children: [
                            Flexible(
                              child: Text(t.name,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                            ),
                            const SizedBox(width: 8),
                            StatusChip(t.billingStateLabel,
                                tone: _toneFor(t)),
                            if (t.status != 'ACTIVE') ...[
                              const SizedBox(width: 6),
                              StatusChip(t.status,
                                  tone: t.status == 'TRIAL'
                                      ? StatusTone.info
                                      : StatusTone.danger),
                            ],
                            // Our hardware, at a glance: which stores are
                            // holding kit we lent them.
                            if (t.devicesAssigned > 0) ...[
                              const SizedBox(width: 6),
                              StatusChip('${t.devicesAssigned}',
                                  tone: StatusTone.brand,
                                  icon: Icons.devices_other_rounded),
                            ],
                            // Uploads are about to start failing for this store.
                            if (t.mediaNearLimit) ...[
                              const SizedBox(width: 6),
                              const StatusChip('MEDIA FULL',
                                  tone: StatusTone.warning,
                                  icon: Icons.photo_library_outlined),
                            ],
                            if (isCurrent) ...[
                              const SizedBox(width: 6),
                              const StatusChip('MANAGING',
                                  tone: StatusTone.brand),
                            ],
                          ],
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 2),
                            Text(
                              identityBits.join(' · '),
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              statBits.join('  ·  '),
                              overflow: TextOverflow.ellipsis,
                              style: AppTypography.mono(
                                  size: 11, color: AppColors.charcoal500),
                            ),
                          ],
                        ),
                        // Lifecycle actions (support login lives on its own
                        // page — Console → Support login).
                        trailing: PopupMenuButton<String>(
                          tooltip: 'Store actions',
                          enabled: !_busy,
                          icon: const Icon(Icons.more_vert_rounded,
                              size: 20, color: AppColors.charcoal500),
                          onSelected: (action) => _onAction(t, action),
                          itemBuilder: (_) => _actionItems(t),
                        ),
                        // Opening the record is read-first — picking the store
                        // to manage stays an explicit action, so a stray tap
                        // can no longer retarget the console.
                        onTap: _busy ? null : () => setState(() => _selected = t),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────── one store's record ───────────────────────

/// Everything the platform knows about one store, on one screen: who to call,
/// what they pay, how big they are, what money is in flight — and which of our
/// devices they are holding.
class _StoreRecord extends StatelessWidget {
  const _StoreRecord({
    required this.store,
    required this.isCurrent,
    required this.busy,
    required this.tone,
    required this.onBack,
    required this.onManage,
    required this.onRefresh,
    required this.actionItems,
    required this.onAction,
  });

  final SystemTenant store;
  final bool isCurrent;
  final bool busy;
  final StatusTone tone;
  final VoidCallback onBack;
  final VoidCallback onManage;
  final VoidCallback onRefresh;
  final List<PopupMenuEntry<String>> actionItems;
  final ValueChanged<String> onAction;

  @override
  Widget build(BuildContext context) {
    final expiry = store.billingExpiresAt;

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
      children: [
        Row(
          children: [
            TextButton.icon(
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: const Text('All stores'),
              style: TextButton.styleFrom(
                  foregroundColor: AppColors.charcoal600,
                  padding: const EdgeInsets.symmetric(horizontal: 8)),
            ),
            const Spacer(),
            IconButton(
              tooltip: 'Refresh',
              icon: const Icon(Icons.refresh_rounded, size: 20),
              onPressed: onRefresh,
            ),
            if (actionItems.isNotEmpty)
              PopupMenuButton<String>(
                tooltip: 'Store actions',
                enabled: !busy,
                icon: const Icon(Icons.more_vert_rounded,
                    size: 20, color: AppColors.charcoal500),
                onSelected: onAction,
                itemBuilder: (_) => actionItems,
              ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              radius: 22,
              backgroundColor: AppColors.brand600,
              child: Text(
                store.name.isEmpty
                    ? '?'
                    : store.name.characters.first.toUpperCase(),
                style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 18),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(store.name, style: AppTypography.display(size: 24)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      StatusChip(store.billingStateLabel, tone: tone),
                      if (store.status.isNotEmpty)
                        StatusChip(store.status,
                            tone: switch (store.status) {
                              'ACTIVE' => StatusTone.neutral,
                              'TRIAL' => StatusTone.info,
                              _ => StatusTone.danger,
                            }),
                      if (isCurrent)
                        const StatusChip('MANAGING', tone: StatusTone.brand),
                      if (store.devicesAssigned > 0)
                        StatusChip(
                            '${store.devicesAssigned} '
                            '${store.devicesAssigned == 1 ? 'device' : 'devices'}',
                            tone: StatusTone.brand,
                            icon: Icons.devices_other_rounded),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            FilledButton.icon(
              onPressed: busy || isCurrent ? null : onManage,
              icon: const Icon(Icons.tune_rounded, size: 18),
              label: Text(isCurrent ? 'Managing' : 'Manage store'),
            ),
          ],
        ),
        const SizedBox(height: 18),

        // ── Onboarding progress — what still stands between this store and
        //    trading (the same checklist the BYA agent works against) ──
        _SetupCard(
            tenantId: store.id, storeName: store.name, onSetBilling: onManage),
        const SizedBox(height: 16),

        // ── Who they are, and how to reach them ──
        _RecordCard(
          title: 'Store information',
          rows: [
            _Row('Store name', store.name),
            _Row('Slug', store.slug, mono: true),
            _Row('Owner email', store.ownerEmail.isEmpty ? null : store.ownerEmail),
            _Row('Phone', store.phone),
            _Row('Location', store.locationLine),
            _Row('Plan', store.planName),
            _Row('Signed up',
                store.createdAt == null ? null : Formatters.date(store.createdAt!)),
            _Row(
                'Last active',
                store.lastActivityAt == null
                    ? 'Never active'
                    : Formatters.smartDate(store.lastActivityAt!)),
            if (store.suspendedAt != null)
              _Row('Suspended on', Formatters.date(store.suspendedAt!),
                  danger: true),
          ],
        ),
        const SizedBox(height: 16),

        // ── What they pay ──
        _RecordCard(
          title: 'Billing',
          rows: [
            _Row('State', store.billingStateLabel),
            _Row('Mode', store.billingMode ?? 'Not set'),
            _Row(
                store.billingMode == 'TRIAL' ? 'Trial ends' : 'Period ends',
                expiry == null
                    ? 'No billing line set'
                    : '${Formatters.date(expiry)}'
                        '${store.billingDaysLeft != null ? '  (${store.billingDaysLeft}d left)' : ''}'),
            _Row(
                'Monthly price',
                store.billingMonthlyPrice == null
                    ? null
                    : Formatters.money(store.billingMonthlyPrice!)),
            _Row('Minimum term',
                store.billingMinMonths == null ? null : '${store.billingMinMonths} months'),
            _Row(
                'Renewal amount',
                store.billingRenewalAmount == null
                    ? null
                    : Formatters.money(store.billingRenewalAmount!)),
          ],
        ),
        const SizedBox(height: 16),

        // ── How big they are ──
        _RecordCard(
          title: 'Size & activity',
          rows: [
            _Row(
                'Users',
                store.activeUserCount == store.userCount
                    ? '${store.userCount}'
                    : '${store.userCount}  (${store.activeUserCount} active)'),
            _Row('Products', '${store.productCount}'),
            _Row('Branches', '${store.branchCount}'),
          ],
        ),
        const SizedBox(height: 16),

        // ── What they may store, and what they've used ──
        _MediaQuotaCard(store: store),
        const SizedBox(height: 16),

        // ── Money in flight ──
        _RecordCard(
          title: 'Money',
          rows: [
            _Row('Payout pending', Formatters.money(store.payoutPending)),
            _Row('Paid out to date', Formatters.money(store.payoutLifetimePaid)),
            _Row('SMS wallet balance', Formatters.money(store.smsWalletBalance)),
            _Row('SMS spent', Formatters.money(store.smsWalletSpent)),
            _Row('Messages sent', '${store.smsMessages}'),
          ],
        ),
        const SizedBox(height: 16),

        // ── BYA: mint agent keys + bootstrap prompt for AI onboarding ──
        AgentAccessCard(
            tenantId: store.id, storeName: store.name, slug: store.slug),
        const SizedBox(height: 22),

        // ── Our hardware, out with this store ──
        StoreDevicesSection(tenantId: store.id, storeName: store.name),
      ],
    );
  }
}

/// How much media this store holds against the limits we set it. Uploads are
/// refused server-side once either bar is full, so this is also the place to
/// give a store more room.
class _MediaQuotaCard extends ConsumerStatefulWidget {
  const _MediaQuotaCard({required this.store});

  final SystemTenant store;

  @override
  ConsumerState<_MediaQuotaCard> createState() => _MediaQuotaCardState();
}

class _MediaQuotaCardState extends ConsumerState<_MediaQuotaCard> {
  bool _busy = false;

  Future<void> _edit() async {
    final s = widget.store;
    final images = TextEditingController(text: '${s.mediaMaxImages}');
    final gb = TextEditingController(
        text: (s.mediaMaxBytes / (1024 * 1024 * 1024)).toStringAsFixed(1));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Media limits — ${s.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Currently holding ${s.mediaImages} images '
              '(${_prettyBytes(s.mediaBytes)}). Uploads are refused once either '
              'limit is reached.',
              style: const TextStyle(
                  fontSize: 13, color: AppColors.charcoal600),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: images,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Maximum images',
                helperText: 'Default 50',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: gb,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Maximum storage (GB)',
                helperText: 'Default 2.0',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Save limits')),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    final maxImages = int.tryParse(images.text.trim());
    final maxGb = double.tryParse(gb.text.trim());
    if (maxImages == null || maxGb == null || maxImages < 0 || maxGb < 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Enter a whole number of images and a storage size in GB'),
          backgroundColor: AppColors.danger));
      return;
    }

    setState(() => _busy = true);
    try {
      await ref.read(systemRepositoryProvider).updateMediaQuota(
            s.id,
            maxImages: maxImages,
            maxBytes: (maxGb * 1024 * 1024 * 1024).round(),
          );
      ref.invalidate(systemTenantsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(
              content: Text(
                  'Limits updated — $maxImages images, ${maxGb.toStringAsFixed(1)} GB')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Could not update limits: $e'),
            backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _bar(String label, String value, double fraction) {
    final full = fraction >= 0.9;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(label.toUpperCase(),
                    style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                        color: AppColors.charcoal400)),
              ),
              Text(value,
                  style: AppTypography.mono(
                      size: 12,
                      color: full ? AppColors.danger : AppColors.charcoal700)),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: fraction.clamp(0.0, 1.0),
              minHeight: 6,
              backgroundColor: AppColors.cream100,
              color: full ? AppColors.danger : AppColors.brand600,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.store;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('Media & storage',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              if (s.mediaNearLimit) ...[
                const SizedBox(width: 8),
                const StatusChip('NEARLY FULL', tone: StatusTone.warning),
              ],
              const Spacer(),
              TextButton.icon(
                onPressed: _busy ? null : _edit,
                icon: const Icon(Icons.tune_rounded, size: 17),
                label: const Text('Edit limits'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _bar('Images', '${s.mediaImages} of ${s.mediaMaxImages}',
              s.mediaImageUsage),
          _bar(
              'Storage',
              '${_prettyBytes(s.mediaBytes)} of ${_prettyBytes(s.mediaMaxBytes)}',
              s.mediaByteUsage),
          const Text(
            'The store cannot upload past either limit. Photos you assign from '
            'the platform library are copied in on their behalf and are not '
            'blocked by it.',
            style: TextStyle(fontSize: 11.5, color: AppColors.charcoal500),
          ),
        ],
      ),
    );
  }
}

/// The store's onboarding checklist — server-computed, so this card, the
/// owner's dashboard card and the agent manifest can never disagree.
///
/// LIVE MODE: while a non-expired BYA agent key exists for the store, the card
/// polls every 10s (checklist + key stamps) and shows an AGENT ACTIVE chip, so
/// staff can watch the agent seed the catalog from the console — counts climb
/// on the categories/products rows as it works. Idle records don't poll.
class _SetupCard extends ConsumerStatefulWidget {
  const _SetupCard({
    required this.tenantId,
    required this.storeName,
    required this.onSetBilling,
  });

  final String tenantId;
  final String storeName;

  /// Jumps to the Subscription editor (the billing-line item's action).
  final VoidCallback onSetBilling;

  @override
  ConsumerState<_SetupCard> createState() => _SetupCardState();
}

class _SetupCardState extends ConsumerState<_SetupCard> {
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _poll = Timer.periodic(const Duration(seconds: 10), (_) {
      if (!mounted) return;
      final keys = ref.read(agentKeysProvider(widget.tenantId)).valueOrNull;
      final active = keys?.any((k) => !k.expired) ?? false;
      if (active) {
        ref.invalidate(tenantSetupProvider(widget.tenantId));
        ref.invalidate(agentKeysProvider(widget.tenantId));
      }
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tenantId = widget.tenantId;
    final setup = ref.watch(tenantSetupProvider(tenantId));
    final hasActiveAgent =
        (ref.watch(agentKeysProvider(tenantId)).valueOrNull ?? const [])
            .any((k) => !k.expired);

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('Setup',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              if (hasActiveAgent) ...[
                const SizedBox(width: 8),
                const StatusChip('AGENT ACTIVE', tone: StatusTone.brand),
                const SizedBox(width: 6),
                const Text('auto-refreshing',
                    style: TextStyle(
                        fontSize: 11, color: AppColors.charcoal400)),
              ],
              const Spacer(),
              IconButton(
                tooltip: 'Refresh setup',
                icon: const Icon(Icons.refresh_rounded, size: 18),
                onPressed: () => ref.invalidate(tenantSetupProvider(tenantId)),
              ),
            ],
          ),
          AsyncValueView(
            value: setup,
            onRetry: () => ref.invalidate(tenantSetupProvider(tenantId)),
            data: (s) {
              final items = [...s.items]..sort((a, b) =>
                  (b.isRequired ? 1 : 0).compareTo(a.isRequired ? 1 : 0));
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: s.requiredTotal == 0
                                ? 0
                                : s.requiredDone / s.requiredTotal,
                            minHeight: 6,
                            backgroundColor: AppColors.cream100,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        '${s.requiredDone}/${s.requiredTotal} required done',
                        style: AppTypography.mono(
                            size: 11, color: AppColors.charcoal500),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  for (final item in items) _itemRow(context, s, item),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  /// One checklist row. The catalog rows ("Products added", "Product photos")
  /// are tappable once products exist — they open the photo-assignment sheet
  /// backed by the platform image library.
  Widget _itemRow(BuildContext context, SetupStatus s, SetupItem item) {
    final isCatalogRow =
        item.key == 'products' || item.key == 'product_photos';
    final tappable = isCatalogRow && s.productCount > 0;

    Future<void> openPhotos() async {
      await showProductImagesSheet(context,
          tenantId: widget.tenantId, storeName: widget.storeName);
      ref.invalidate(tenantSetupProvider(widget.tenantId));
    }

    return InkWell(
      onTap: tappable ? openPhotos : null,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              item.done
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 18,
              color: item.done ? AppColors.success : AppColors.charcoal400,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          item.label,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: item.done
                                ? AppColors.charcoal500
                                : AppColors.charcoal900,
                          ),
                        ),
                      ),
                      // Live seeding progress while an agent (or anyone)
                      // fills the catalog — and photo coverage.
                      if (item.key == 'products' && s.productCount > 0) ...[
                        const SizedBox(width: 6),
                        Text('× ${s.productCount}',
                            style: AppTypography.mono(
                                size: 11.5, color: AppColors.charcoal500)),
                      ] else if (item.key == 'categories' &&
                          s.categoryCount > 0) ...[
                        const SizedBox(width: 6),
                        Text('× ${s.categoryCount}',
                            style: AppTypography.mono(
                                size: 11.5, color: AppColors.charcoal500)),
                      ] else if (item.key == 'product_photos' &&
                          s.productsWithoutImage > 0) ...[
                        const SizedBox(width: 6),
                        Text('× ${s.productsWithoutImage} missing',
                            style: AppTypography.mono(
                                size: 11.5, color: AppColors.warning)),
                      ],
                      if (!item.done && item.isRequired) ...[
                        const SizedBox(width: 6),
                        const StatusChip('Required', tone: StatusTone.warning),
                      ],
                    ],
                  ),
                  if (!item.done && item.hint.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        item.hint,
                        style: const TextStyle(
                            fontSize: 11.5, color: AppColors.charcoal500),
                      ),
                    ),
                ],
              ),
            ),
            if (item.key == 'billing_line' && !item.done)
              TextButton(
                onPressed: widget.onSetBilling,
                child: const Text('Set billing'),
              ),
            if (tappable)
              const Padding(
                padding: EdgeInsets.only(top: 1),
                child: Icon(Icons.chevron_right_rounded,
                    size: 18, color: AppColors.charcoal400),
              ),
          ],
        ),
      ),
    );
  }
}

/// Bytes for humans — used by the store list line and the media card.
String _prettyBytes(int bytes) {
  const gb = 1024 * 1024 * 1024;
  const mb = 1024 * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(1)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '$bytes B';
}

/// One label/value pair in a record card. A null [value] renders as "—" so a
/// blank field is visibly blank rather than silently missing.
class _Row {
  const _Row(this.label, this.value, {this.mono = false, this.danger = false});
  final String label;
  final String? value;
  final bool mono;
  final bool danger;
}

class _RecordCard extends StatelessWidget {
  const _RecordCard({required this.title, required this.rows});

  final String title;
  final List<_Row> rows;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, c) {
              // Two columns on a wide console, one on a narrow window.
              final perRow = c.maxWidth >= 620 ? 2 : 1;
              const gap = 20.0;
              final w = (c.maxWidth - gap * (perRow - 1)) / perRow;
              return Wrap(
                spacing: gap,
                runSpacing: 12,
                children: [
                  for (final r in rows) SizedBox(width: w, child: _cell(r)),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _cell(_Row r) {
    final value = (r.value == null || r.value!.trim().isEmpty) ? '—' : r.value!;
    final empty = value == '—';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(r.label.toUpperCase(),
            style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.4,
                color: AppColors.charcoal400)),
        const SizedBox(height: 3),
        SelectableText(
          value,
          maxLines: 2,
          style: r.mono
              ? AppTypography.mono(size: 13)
              : TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: empty
                      ? AppColors.charcoal400
                      : (r.danger ? AppColors.danger : AppColors.charcoal900),
                ),
        ),
      ],
    );
  }
}
