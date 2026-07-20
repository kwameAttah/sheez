import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/skeletons.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';
import 'store_picker_list.dart';

/// This store's resolved feature flags, targeted with a per-request
/// x-acting-tenant header so any store's flags load without changing the global
/// "managing" store. Keyed by tenant id.
final _storeFlagsProvider =
    FutureProvider.autoDispose.family<List<ManagedFeatureFlag>, String>(
  (ref, id) => ref.watch(systemRepositoryProvider).listFeatureFlags(forTenant: id),
);

/// Feature flags — a self-contained master-detail: list every store, pick one,
/// and toggle its modules. Replaces the store-picker-gated single page.
class FeatureFlagsPage extends StatefulWidget {
  const FeatureFlagsPage({super.key});

  @override
  State<FeatureFlagsPage> createState() => _FeatureFlagsPageState();
}

class _FeatureFlagsPageState extends State<FeatureFlagsPage> {
  SystemTenant? _selected;

  @override
  Widget build(BuildContext context) {
    return ConsolePage(
      title: 'Feature flags',
      subtitle: _selected == null
          ? 'Pick a store to turn its modules on or off.'
          : 'Turn modules on or off for the selected store.',
      child: _selected == null
          ? ConsoleStoreList(onSelect: (t) => setState(() => _selected = t))
          : _FlagsDetail(
              store: _selected!,
              onBack: () => setState(() => _selected = null),
            ),
    );
  }
}

class _FlagsDetail extends ConsumerStatefulWidget {
  const _FlagsDetail({required this.store, required this.onBack});
  final SystemTenant store;
  final VoidCallback onBack;

  @override
  ConsumerState<_FlagsDetail> createState() => _FlagsDetailState();
}

class _FlagsDetailState extends ConsumerState<_FlagsDetail> {
  /// Optimistic values for switches whose PATCH succeeded (or is in flight).
  final Map<String, bool> _pending = {};

  /// Feature ids with a PATCH in flight; their switch is disabled meanwhile.
  final Set<String> _busy = {};

  String get _tenantId => widget.store.id;

  Future<void> _toggle(ManagedFeatureFlag flag, bool enabled) async {
    setState(() {
      _pending[flag.id] = enabled;
      _busy.add(flag.id);
    });
    try {
      await ref.read(systemRepositoryProvider).toggleFeatureFlag(
            featureId: flag.id,
            enabled: enabled,
            forTenant: _tenantId,
          );
      // Refresh from the server so the override badge + value are authoritative.
      ref.invalidate(_storeFlagsProvider(_tenantId));
    } catch (e) {
      // Roll back the optimistic value on failure.
      setState(() => _pending.remove(flag.id));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Could not update ${flag.name}: $e'),
            backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _busy.remove(flag.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final flags = ref.watch(_storeFlagsProvider(_tenantId));
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
      children: [
        ConsoleDetailHeader(
          store: widget.store,
          onBack: widget.onBack,
          onRefresh: () => ref.invalidate(_storeFlagsProvider(_tenantId)),
        ),
        const SizedBox(height: 8),
        const Text(
          'What this store can see and use. Toggling a module off hides it from '
          'every user of this tenant (owners included) and takes effect in the '
          'app within a minute.',
          style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
        ),
        AsyncValueView<List<ManagedFeatureFlag>>(
          value: flags,
          onRetry: () => ref.invalidate(_storeFlagsProvider(_tenantId)),
          loading: const Padding(
            padding: EdgeInsets.only(top: 16),
            child: SkeletonList(),
          ),
          data: (list) {
            final groups = <String, List<ManagedFeatureFlag>>{};
            for (final f in list) {
              groups.putIfAbsent(f.group, () => []).add(f);
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final entry in groups.entries) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 16, bottom: 8),
                    child: Text(entry.key.toUpperCase(),
                        style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppColors.charcoal500,
                            letterSpacing: 0.5)),
                  ),
                  AppCard(
                    padding: EdgeInsets.zero,
                    child: Material(
                      color: Colors.transparent,
                      child: Column(
                        children: [
                          for (var i = 0; i < entry.value.length; i++) ...[
                            if (i > 0) const Divider(height: 1),
                            _tile(entry.value[i]),
                          ],
                        ],
                      ),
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

  Widget _tile(ManagedFeatureFlag flag) {
    final value = _pending[flag.id] ?? flag.enabled;
    return SwitchListTile(
      title: Row(
        children: [
          Flexible(child: Text(flag.name)),
          const SizedBox(width: 8),
          if (flag.hasOverride)
            const _Badge(label: 'override', color: AppColors.brand700)
          else
            _Badge(
                label: flag.isDefault ? 'default on' : 'default off',
                color: AppColors.charcoal500),
        ],
      ),
      subtitle: flag.description == null
          ? null
          : Text(flag.description!, style: const TextStyle(fontSize: 12)),
      value: value,
      activeThumbColor: AppColors.brand500,
      onChanged: _busy.contains(flag.id) ? null : (v) => _toggle(flag, v),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.color});
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(label,
          style: TextStyle(
              fontSize: 10.5, fontWeight: FontWeight.w700, color: color)),
    );
  }
}
