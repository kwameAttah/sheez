import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/enums.dart';
import '../../../models/user.dart';
import '../../auth/application/auth_controller.dart';
import '../../branches/data/branches_repository.dart';
import '../../roles/data/roles_repository.dart';
import '../data/users_repository.dart';

class UsersPage extends ConsumerWidget {
  const UsersPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final users = ref.watch(usersListProvider);
    final perms = ref.watch(permissionsProvider);
    return Scaffold(
      floatingActionButton: perms.can('users.create')
          ? FloatingActionButton.extended(
              onPressed: () => _edit(context, ref),
              icon: const Icon(Icons.person_add_alt_1_rounded),
              label: const Text('User'),
            )
          : null,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Text('Users', style: AppTypography.display(size: 26)),
          ),
          Expanded(
            child: AsyncValueView<List<User>>(
              value: users,
              onRetry: () => ref.invalidate(usersListProvider),
              isEmpty: (d) => d.isEmpty,
              empty: const EmptyState(
                title: 'No users',
                message: 'Invite staff and assign roles.',
                icon: Icons.group_outlined,
              ),
              data: (items) => ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 96),
                itemCount: items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, i) => _UserTile(
                  user: items[i],
                  canEdit: perms.can('users.edit'),
                  onTap: () => _edit(context, ref, existing: items[i]),
                  onReset: () => _resetPassword(context, ref, items[i]),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref,
      {User? existing}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _UserEditor(existing: existing),
    );
  }

  Future<void> _resetPassword(
      BuildContext context, WidgetRef ref, User user) async {
    final controller = TextEditingController();
    final password = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Reset ${user.name}\'s password'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: 'New password'),
          autofocus: true,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: const Text('Reset')),
        ],
      ),
    );
    if (password == null || password.length < 6) return;
    try {
      await ref.read(usersRepositoryProvider).resetPassword(user.id, password);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Password reset.')));
      }
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

class _UserTile extends ConsumerWidget {
  const _UserTile(
      {required this.user,
      required this.canEdit,
      required this.onTap,
      required this.onReset});
  final User user;
  final bool canEdit;
  final VoidCallback onTap;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mbActive = ref.watch(isMultiBranchActiveProvider);
    final branches = ref.watch(activeBranchesProvider);
    String branchLabel() {
      if (user.allBranches) return 'All branches';
      if (user.branchIds.isEmpty) return 'No branch';
      final byId = {for (final b in branches) b.id: b};
      return user.branchIds.map((id) => byId[id]?.code ?? id).join(', ');
    }

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.cream100),
      ),
      child: Material(
        color: Colors.transparent,
        child: ListTile(
        onTap: canEdit ? onTap : null,
        leading: CircleAvatar(
          backgroundColor: AppColors.brand50,
          child: Text(user.name.isNotEmpty ? user.name[0].toUpperCase() : '?',
              style: const TextStyle(
                  color: AppColors.brand700, fontWeight: FontWeight.w700)),
        ),
        title: Row(children: [
          Flexible(
            child: Text(user.name,
                style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          const SizedBox(width: 8),
          StatusChip(user.role.label,
              tone: user.isAdmin ? StatusTone.brand : StatusTone.neutral),
          if (!user.isActive) ...[
            const SizedBox(width: 6),
            const StatusChip('Inactive', tone: StatusTone.danger),
          ],
        ]),
        // Second line answers "is this account still in use?" — the question
        // behind most visits to this page (a leaver to deactivate, a login
        // nobody recognises). `lastLoginAt` was already on the API; it was
        // simply never drawn. "Never signed in" is deliberately distinct from
        // a stale date: it usually means an invite that was never accepted.
        isThreeLine: true,
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              mbActive ? '${user.email}  ·  ${branchLabel()}' : user.email,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 2),
            Text(
              user.lastLoginAt == null
                  ? 'Never signed in'
                  : 'Last login ${Formatters.smartDate(user.lastLoginAt!)}',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: user.lastLoginAt == null
                    ? AppColors.charcoal400
                    : AppColors.charcoal500,
              ),
            ),
          ],
        ),
        trailing: canEdit
            ? IconButton(
                icon: const Icon(Icons.lock_reset_rounded),
                tooltip: 'Reset password',
                onPressed: onReset,
              )
            : null,
      ),
      ),
    );
  }
}

class _UserEditor extends ConsumerStatefulWidget {
  const _UserEditor({this.existing});
  final User? existing;

  @override
  ConsumerState<_UserEditor> createState() => _UserEditorState();
}

class _UserEditorState extends ConsumerState<_UserEditor> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _email = TextEditingController(text: widget.existing?.email ?? '');
  late final _phone = TextEditingController(text: widget.existing?.phone ?? '');
  final _password = TextEditingController();
  late UserRole _role = widget.existing?.role ?? UserRole.cashier;
  late bool _isActive = widget.existing?.isActive ?? true;
  late bool _allBranches = widget.existing?.allBranches ?? false;
  late List<String> _branchIds =
      List<String>.from(widget.existing?.branchIds ?? const <String>[]);
  bool _saving = false;
  String? _error;

  bool get _isNew => widget.existing == null;

  @override
  void dispose() {
    for (final c in [_name, _email, _phone, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty ||
        (_isNew && (_email.text.trim().isEmpty || _password.text.length < 6))) {
      setState(() => _error =
          'Name, email and a password (6+ chars) are required for new users.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final repo = ref.read(usersRepositoryProvider);
    // Only send branch assignment when multi-branch is active; otherwise the
    // server keeps its defaults (single-location tenants unaffected).
    final multiBranch = ref.read(isMultiBranchActiveProvider);
    final branchIds = multiBranch ? _branchIds : null;
    final allBranches = multiBranch ? _allBranches : null;
    try {
      if (_isNew) {
        await repo.create(
          name: _name.text.trim(),
          email: _email.text.trim(),
          password: _password.text,
          role: _role,
          phone: _phone.text.trim(),
          branchIds: branchIds,
          allBranches: allBranches,
        );
      } else {
        await repo.update(widget.existing!.id,
            name: _name.text.trim(),
            role: _role,
            phone: _phone.text.trim(),
            isActive: _isActive,
            branchIds: branchIds,
            allBranches: allBranches);
      }
      ref.invalidate(usersListProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _deactivate() async {
    final user = widget.existing!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Deactivate ${user.name}?'),
        content: const Text(
            'They will no longer be able to log in. You can reactivate them '
            'later by switching "Active" back on.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Deactivate')),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(usersRepositoryProvider).delete(user.id);
      ref.invalidate(usersListProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_isNew ? 'New user' : 'Edit user',
                style: AppTypography.display(size: 22)),
            const SizedBox(height: 16),
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
              const SizedBox(height: 12),
            ],
            TextField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name')),
            const SizedBox(height: 14),
            TextField(
                controller: _email,
                enabled: _isNew,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email')),
            const SizedBox(height: 14),
            if (_isNew) ...[
              TextField(
                  controller: _password,
                  obscureText: true,
                  decoration:
                      const InputDecoration(labelText: 'Temporary password')),
              const SizedBox(height: 14),
            ],
            TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                decoration:
                    const InputDecoration(labelText: 'Phone (optional)')),
            const SizedBox(height: 14),
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Role'),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<UserRole>(
                  isExpanded: true,
                  value: _role,
                  items: [
                    // System Admin is the platform-staff role — only an
                    // existing System Admin may assign it (server-enforced
                    // too). Still listed when viewing a user who already
                    // holds it, so the dropdown's value stays valid.
                    for (final r in UserRole.values)
                      if (r != UserRole.systemAdmin ||
                          _role == UserRole.systemAdmin ||
                          ref
                                  .watch(authControllerProvider)
                                  .valueOrNull
                                  ?.user
                                  ?.role ==
                              UserRole.systemAdmin)
                        DropdownMenuItem(value: r, child: Text(r.label)),
                  ],
                  onChanged: (v) => setState(() => _role = v ?? _role),
                ),
              ),
            ),
            if (!_isNew)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Active'),
                value: _isActive,
                activeThumbColor: AppColors.brand500,
                onChanged: (v) => setState(() => _isActive = v),
              ),
            if (ref.watch(isMultiBranchActiveProvider)) ...[
              const SizedBox(height: 8),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text('Branch access',
                    style: TextStyle(fontWeight: FontWeight.w600)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('All branches (full access)'),
                value: _allBranches,
                activeThumbColor: AppColors.brand500,
                onChanged: (v) => setState(() {
                  _allBranches = v;
                  if (v) _branchIds = [];
                }),
              ),
              if (!_allBranches)
                for (final b in ref.watch(activeBranchesProvider))
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    dense: true,
                    title: Text('${b.name}  (${b.code})'),
                    value: _branchIds.contains(b.id),
                    onChanged: (checked) => setState(() {
                      if (checked == true) {
                        if (!_branchIds.contains(b.id)) {
                          _branchIds = [..._branchIds, b.id];
                        }
                      } else {
                        _branchIds =
                            _branchIds.where((id) => id != b.id).toList();
                      }
                    }),
                  ),
            ],
            const SizedBox(height: 18),
            SizedBox(
              height: 50,
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: _saving
                    ? const SizedBox(
                        height: 22,
                        width: 22,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.4, color: Colors.white))
                    : const Text('Save'),
              ),
            ),
            if (!_isNew &&
                ref.watch(permissionsProvider).can('users.delete') &&
                widget.existing!.id !=
                    ref.watch(authControllerProvider).valueOrNull?.user?.id) ...[
              const SizedBox(height: 8),
              TextButton(
                onPressed: _saving ? null : _deactivate,
                child: const Text('Deactivate account',
                    style: TextStyle(color: AppColors.danger)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
