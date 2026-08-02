import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../models/enums.dart';
import '../data/roles_repository.dart';

class RolesPage extends ConsumerStatefulWidget {
  const RolesPage({super.key});

  @override
  ConsumerState<RolesPage> createState() => _RolesPageState();
}

class _RolesPageState extends ConsumerState<RolesPage> {
  // ADMIN is omitted — it always has every permission. SYSTEM_ADMIN is shown
  // read-only (it also has everything and can't be edited). OWNER is editable.
  static const _roles = [
    UserRole.systemAdmin,
    UserRole.owner,
    UserRole.manager,
    UserRole.cashier,
    UserRole.driver,
    UserRole.kitchen,
  ];
  // Roles whose permissions are fixed (always all) and not editable here.
  static const _fixedRoles = {UserRole.systemAdmin};
  UserRole _role = UserRole.manager;

  Set<String>? _selected;
  String _loadedFor = '';
  bool _saving = false;

  @override
  Widget build(BuildContext context) {
    final groups = ref.watch(permissionGroupsProvider);
    final rolePerms = ref.watch(rolePermissionsProvider(_role.wire));

    // Sync local editable copy when the role's permissions load.
    rolePerms.whenData((perms) {
      if (_loadedFor != _role.wire) {
        _selected = {...perms};
        _loadedFor = _role.wire;
      }
    });

    return Scaffold(
      floatingActionButton: (_selected == null || _fixedRoles.contains(_role))
          ? null
          : FloatingActionButton.extended(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.2, color: Colors.white))
                  : const Icon(Icons.save_rounded),
              label: const Text('Save'),
            ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
            child: Text('Roles & permissions',
                style: AppTypography.display(size: 26)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final r in _roles)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(r.label),
                        selected: _role == r,
                        onSelected: (_) => setState(() {
                          _role = r;
                          _loadedFor = '';
                          _selected = null;
                        }),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: AsyncValueView<List<PermissionGroup>>(
              value: groups,
              onRetry: () => ref.invalidate(permissionGroupsProvider),
              data: (list) {
                if (_selected == null) {
                  return const SkeletonList();
                }
                return ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 96),
                  children: [
                    if (_fixedRoles.contains(_role))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          '${_role.label} always has every permission — shown for '
                          'reference and can\'t be edited.',
                          style: const TextStyle(
                              fontSize: 12.5, color: AppColors.charcoal500),
                        ),
                      ),
                    for (final g in list) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(g.group.toUpperCase(),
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
                            for (var i = 0; i < g.permissions.length; i++) ...[
                              if (i > 0) const Divider(height: 1),
                              SwitchListTile(
                                title: Text(g.permissions[i].name),
                                subtitle: g.permissions[i].description != null
                                    ? Text(g.permissions[i].description!)
                                    : null,
                                value:
                                    _selected!.contains(g.permissions[i].key),
                                activeThumbColor: AppColors.brand500,
                                onChanged: _fixedRoles.contains(_role)
                                    ? null
                                    : (v) => setState(() {
                                          if (v) {
                                            _selected!.add(g.permissions[i].key);
                                          } else {
                                            _selected!
                                                .remove(g.permissions[i].key);
                                          }
                                        }),
                              ),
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
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    if (_selected == null) return;
    setState(() => _saving = true);
    try {
      await ref
          .read(rolesRepositoryProvider)
          .setRolePermissions(_role.wire, _selected!);
      // Re-sync from the server instead of keeping the local set: the server
      // strips keys this caller isn't allowed to touch, so the page has to show
      // what was actually persisted. Clearing _loadedFor is what lets the
      // reloaded list overwrite _selected — without it the page kept showing
      // the edit until you navigated away, which is why a failed save looked
      // like it had worked.
      _loadedFor = '';
      ref.invalidate(rolePermissionsProvider(_role.wire));
      // An OWNER may edit their own role here, so their nav gating can change.
      ref.invalidate(myPermissionsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${_role.label} permissions saved.')));
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}
