import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/store_settings.dart';
import '../../auth/application/auth_controller.dart';
import '../../branches/data/branches_repository.dart';
import '../data/settings_repository.dart';

/// Admin config for the public online-ordering page (`/order/:slug`):
///  - which customer fields the order form shows + which are required, and
///  - how an order is routed to a branch on multi-branch tenants (ask at
///    checkout vs per-branch links).
class OnlineOrderingSettingsPage extends ConsumerWidget {
  const OnlineOrderingSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(storeSettingsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Online ordering')),
      body: AsyncValueView<StoreSettings>(
        value: settings,
        onRetry: () => ref.invalidate(storeSettingsProvider),
        data: (s) => _Editor(settings: s),
      ),
    );
  }
}

const _fieldLabels = <String, String>{
  'name': 'Customer name',
  'phone': 'Phone number',
  'email': 'Email',
  'address': 'Delivery address',
  'notes': 'Order notes',
};

const _orderTypeLabels = <String, String>{
  'DELIVERY': 'Delivery',
  'PICKUP': 'Pickup',
  'DINE_IN': 'Dine-in',
};

class _Editor extends ConsumerStatefulWidget {
  const _Editor({required this.settings});
  final StoreSettings settings;

  @override
  ConsumerState<_Editor> createState() => _EditorState();
}

class _EditorState extends ConsumerState<_Editor> {
  late String _branchMode = widget.settings.publicOrderBranchMode;
  late final Map<String, PublicOrderFieldConfig> _fields = {
    for (final k in kPublicOrderFieldKeys)
      k: widget.settings.publicOrderFields[k] ?? kDefaultPublicOrderFields[k]!,
  };
  // Which fulfilment types the storefront offers. Seeded absent = on (legacy default).
  late final Map<String, bool> _orderTypes = {
    for (final k in kStorefrontOrderTypeKeys) k: widget.settings.offersOrderType(k),
  };
  bool _saving = false;

  void _setField(String key, {bool? enabled, bool? required}) {
    setState(() {
      var cfg = _fields[key]!.copyWith(enabled: enabled, required: required);
      // Hiding a field also drops its "required" flag — a hidden field can't be
      // required.
      if (cfg.enabled == false) cfg = cfg.copyWith(required: false);
      _fields[key] = cfg;
    });
  }

  Future<void> _save() async {
    // At least one order type must stay on — otherwise the storefront can place no order.
    // Mirror the server guard so the admin gets an instant message instead of a 400.
    if (!_orderTypes.values.any((v) => v)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Keep at least one order type on — delivery, pickup, or dine-in.'),
          backgroundColor: AppColors.danger,
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(settingsRepositoryProvider).update({
        'publicOrderBranchMode': _branchMode,
        'publicOrderFields': {
          for (final e in _fields.entries) e.key: e.value.toJson(),
        },
        'storefrontOrderTypes': _orderTypes,
      });
      ref.invalidate(storeSettingsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Online ordering settings saved')),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message), backgroundColor: AppColors.danger),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final multiBranch = ref.watch(isMultiBranchActiveProvider);
    final branches = ref.watch(activeBranchesProvider);
    final slug = ref.watch(authControllerProvider).valueOrNull?.tenant?.slug ?? '';

    return Stack(
      children: [
        ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
          children: [
            // ── Order types offered ────────────────────────────────────────
            Text('Order types offered', style: AppTypography.display(size: 18)),
            const SizedBox(height: 4),
            const Text(
              'Choose how customers can order. Turn off any you don\'t offer — it '
              'disappears from the storefront checkout. At least one must stay on.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            AppCard(
              child: Column(
                children: [
                  for (final k in kStorefrontOrderTypeKeys)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(_orderTypeLabels[k] ?? k),
                      value: _orderTypes[k] ?? true,
                      activeThumbColor: AppColors.brand500,
                      onChanged: (v) => setState(() => _orderTypes[k] = v),
                    ),
                ],
              ),
            ),
            if (!_orderTypes.values.any((v) => v))
              const Padding(
                padding: EdgeInsets.only(top: 8, left: 4),
                child: Text(
                  'Keep at least one order type on.',
                  style: TextStyle(fontSize: 12, color: AppColors.danger),
                ),
              ),
            const SizedBox(height: 24),

            // ── Order form fields ──────────────────────────────────────────
            Text('Order form', style: AppTypography.display(size: 18)),
            const SizedBox(height: 4),
            const Text(
              'Choose which details customers fill in when placing an order, '
              'and whether each is required.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            for (final key in kPublicOrderFieldKeys) _fieldCard(key),
            const SizedBox(height: 8),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                'Tip: order-status updates are sent by SMS, so collecting a phone '
                'number is recommended. There are no email notifications yet.',
                style: TextStyle(fontSize: 12, color: AppColors.charcoal400),
              ),
            ),
            const SizedBox(height: 24),

            // ── Branch routing ─────────────────────────────────────────────
            Text('Branch routing', style: AppTypography.display(size: 18)),
            const SizedBox(height: 4),
            Text(
              multiBranch
                  ? 'Decide how online orders are sent to one of your branches.'
                  : 'Applies once you run more than one branch. With a single '
                      'location, all orders go to it automatically.',
              style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            AppCard(
              child: Column(
                children: [
                  RadioListTile<String>(
                    contentPadding: EdgeInsets.zero,
                    value: 'PICKER',
                    groupValue: _branchMode,
                    activeColor: AppColors.brand600,
                    onChanged: (v) => setState(() => _branchMode = v!),
                    title: const Text('Ask at checkout'),
                    subtitle: const Text(
                      'Customers pick a location from a dropdown before ordering.',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                  RadioListTile<String>(
                    contentPadding: EdgeInsets.zero,
                    value: 'PER_LINK',
                    groupValue: _branchMode,
                    activeColor: AppColors.brand600,
                    onChanged: (v) => setState(() => _branchMode = v!),
                    title: const Text('Per-branch links'),
                    subtitle: const Text(
                      'Share a dedicated link per branch. Opening the plain link '
                      'still shows the picker.',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),

            // Per-branch links (handy reference, esp. in per-link mode).
            if (multiBranch && branches.length > 1 && slug.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text('Per-branch links', style: AppTypography.display(size: 15)),
              const SizedBox(height: 8),
              for (final b in branches)
                _linkCard(b.name,
                    '${AppConfig.publicOrderUrl(slug, customHost: widget.settings.customDomainHost)}/${b.code}'),
            ],
          ],
        ),

        // Save bar.
        Positioned(
          left: 16,
          right: 16,
          bottom: 16,
          child: SizedBox(
            height: 50,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Text('Save changes'),
            ),
          ),
        ),
      ],
    );
  }

  Widget _fieldCard(String key) {
    final cfg = _fields[key]!;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(_fieldLabels[key] ?? key,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                _miniToggle(
                  label: 'Show',
                  value: cfg.enabled,
                  onChanged: (v) => _setField(key, enabled: v),
                ),
                const SizedBox(width: 16),
                _miniToggle(
                  label: 'Required',
                  value: cfg.required,
                  onChanged:
                      cfg.enabled ? (v) => _setField(key, required: v) : null,
                ),
              ],
            ),
            if (key == 'address')
              const Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text(
                    'Delivery orders always require an address while this field is shown.',
                    style: TextStyle(fontSize: 11.5, color: AppColors.charcoal400),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _miniToggle({
    required String label,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label,
            style: TextStyle(
                fontSize: 11,
                color: onChanged == null
                    ? AppColors.charcoal300
                    : AppColors.charcoal500)),
        Switch(
          value: value,
          activeThumbColor: AppColors.brand500,
          onChanged: onChanged,
        ),
      ],
    );
  }

  Widget _linkCard(String name, String url) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () async {
          await Clipboard.setData(ClipboardData(text: url));
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('$name link copied')),
            );
          }
        },
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: AppColors.cream100,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.cream300),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name,
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 13)),
              const SizedBox(height: 2),
              Row(
                children: [
                  Expanded(
                    child: Text(url,
                        style: AppTypography.mono(size: 12),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                  ),
                  const SizedBox(width: 10),
                  const Icon(Icons.copy_rounded,
                      size: 16, color: AppColors.charcoal500),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
