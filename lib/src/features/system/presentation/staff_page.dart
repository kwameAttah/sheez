import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../auth/application/auth_controller.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';

/// Console → Staff: GoFoodBase's own operators and their ATOMIC grants —
/// per console section, per action (read / edit / delete). Original operators
/// without a registry row have implicit full access; everyone created here is
/// enforced per request server-side and sees only their granted sections in
/// the sidebar.
///
/// ⚠ NEW CONSOLE FEATURE? Add its section here (kStaffSections), in
/// STAFF_SECTIONS + SECTION_ROUTES server-side, and in kConsoleSectionByPath
/// (nav_destinations.dart).
const kStaffSections = <(String, String)>[
  ('stores', 'Stores'),
  ('leads', 'Leads'),
  ('support', 'Support login'),
  ('audit', 'Audit log'),
  ('providers', 'Providers & API keys'),
  ('whatsapp', 'WhatsApp'),
  ('receipt', 'Receipt template'),
  ('media', 'Media library'),
  ('feature_flags', 'Feature flags'),
  ('marketplace', 'Marketplace'),
  ('subscription', 'Subscription'),
  ('payouts', 'Payouts'),
  ('branches', 'Branches'),
  ('custom_domain', 'Custom domain'),
  ('sms_wallet', 'SMS wallet'),
  ('devices', 'Devices'),
  ('staff', 'Staff'),
];

class StaffPage extends StatelessWidget {
  const StaffPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const ConsolePage(
      title: 'Staff',
      subtitle:
          'GoFoodBase operators and exactly what each may read, edit or delete.',
      child: _StaffTab(),
    );
  }
}

class _StaffTab extends ConsumerStatefulWidget {
  const _StaffTab();

  @override
  ConsumerState<_StaffTab> createState() => _StaffTabState();
}

class _StaffTabState extends ConsumerState<_StaffTab> {
  bool _busy = false;

  Future<void> _showPasswordDialog({
    required String name,
    required String email,
    required String tempPassword,
  }) {
    final credentials = 'GoFoodBase Console staff account\n'
        'Login: https://gofoodbasev2.web.app\n'
        'Email: $email\n'
        'Temporary password: $tempPassword\n'
        '(You will be asked to choose a new password on first login.)';
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text('Credentials for $name'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Copy these now — the password is shown ONLY this once. First '
              'login forces a change.',
              style: TextStyle(fontSize: 13, color: AppColors.charcoal600),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.cream100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(
                'Email: $email\nPassword: $tempPassword',
                style: const TextStyle(
                    fontFamily: 'monospace', fontSize: 13, height: 1.5),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('Copy credentials'),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: credentials));
                  ScaffoldMessenger.of(ctx).showSnackBar(
                      const SnackBar(content: Text('Credentials copied')));
                },
              ),
            ),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text("I've copied them"),
          ),
        ],
      ),
    );
  }

  Future<void> _addStaff() async {
    final result = await showStaffEditorSheet(context);
    if (result == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final created = await ref.read(systemRepositoryProvider).createStaff(
            name: result.name,
            email: result.email,
            superuser: result.superuser,
            grants: result.grants,
          );
      ref.invalidate(platformStaffProvider);
      if (mounted) {
        await _showPasswordDialog(
          name: created.staff.name,
          email: created.staff.email,
          tempPassword: created.tempPassword,
        );
      }
    } on ApiException catch (e) {
      _snackError(e.message);
    } catch (e) {
      _snackError('Could not create the staff account: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editStaff(PlatformStaff s) async {
    final result = await showStaffEditorSheet(context, existing: s);
    if (result == null || !mounted) return;
    setState(() => _busy = true);
    try {
      if (s.managed) {
        await ref.read(systemRepositoryProvider).updateStaff(
              s.uid,
              name: result.name,
              superuser: result.superuser,
              grants: result.grants,
            );
        _snackOk('${result.name} updated');
      } else {
        // Original operator → create their registry row; grants apply from
        // this moment on.
        await ref.read(systemRepositoryProvider).adoptStaff(
              s.uid,
              superuser: result.superuser,
              grants: result.grants,
              name: result.name,
            );
        _snackOk('${result.name} is now under managed access');
      }
      ref.invalidate(platformStaffProvider);
    } on ApiException catch (e) {
      _snackError(e.message);
    } catch (e) {
      _snackError('Update failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleActive(PlatformStaff s) async {
    final deactivating = s.isActive;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(deactivating
            ? 'Deactivate ${s.name}?'
            : 'Reactivate ${s.name}?'),
        content: Text(deactivating
            ? 'They are signed out immediately (tokens revoked, account '
                'disabled) and every console request is refused until '
                'reactivated.'
            : 'Their account is re-enabled with the same grants as before.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          FilledButton(
            style: deactivating
                ? FilledButton.styleFrom(backgroundColor: AppColors.danger)
                : null,
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(deactivating ? 'Deactivate' : 'Reactivate'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(systemRepositoryProvider)
          .updateStaff(s.uid, isActive: !deactivating);
      ref.invalidate(platformStaffProvider);
      _snackOk(deactivating ? '${s.name} deactivated' : '${s.name} reactivated');
    } on ApiException catch (e) {
      _snackError(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Keep the person, drop platform access.
  ///
  /// Two outcomes, decided by where the login lives — a platform account has no
  /// store to be handed back to, so it is switched off rather than demoted into
  /// the platform's own tenant. Say which one is about to happen: this is a
  /// destructive confirm, and it used to promise the store outcome for both.
  Future<void> _revokePlatform(PlatformStaff s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove platform access from ${s.name}?'),
        content: Text(s.homeIsPlatform
            ? '${s.email} stops being platform staff immediately (signed out now) '
                'and the login is switched off — a platform account has no store '
                'to fall back to. Their history stays exactly as it is, still '
                'attributed to them.'
            : '${s.email} stops being platform staff immediately (signed out now) '
                'and becomes a normal admin of ${s.homeTenantSlug ?? 'their store'}. '
                'The account and its store access stay intact.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Remove access'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(systemRepositoryProvider).revokePlatformAccess(s.uid);
      ref.invalidate(platformStaffProvider);
      _snackOk('${s.name} is no longer platform staff');
    } on ApiException catch (e) {
      _snackError(e.message);
    } catch (e) {
      _snackError('Could not remove access: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Delete outright — typed confirmation, because it cannot be undone.
  Future<void> _deleteAccount(PlatformStaff s) async {
    final controller = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('Delete ${s.name}?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Deletes the LOGIN ${s.email} — the Firebase account, its user '
                'record in ${s.homeTenantSlug ?? 'its store'}, and any console '
                'grants. It cannot be undone.',
                style: const TextStyle(
                    fontSize: 13, color: AppColors.charcoal600),
              ),
              const SizedBox(height: 8),
              const Text(
                'History is kept: audit trails, sales and sessions stay exactly '
                'as they are, still attributed to this person.',
                style: TextStyle(
                    fontSize: 12, color: AppColors.charcoal500),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Type DELETE to confirm',
                ),
                onChanged: (_) => setLocal(() {}),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
              onPressed: controller.text.trim().toUpperCase() == 'DELETE'
                  ? () => Navigator.of(ctx).pop(true)
                  : null,
              child: const Text('Delete account'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(systemRepositoryProvider).deleteStaffAccount(s.uid);
      ref.invalidate(platformStaffProvider);
      _snackOk('${s.name} deleted');
    } on ApiException catch (e) {
      _snackError(e.message);
    } catch (e) {
      _snackError('Delete failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resetPassword(PlatformStaff s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Reset ${s.name}\'s password?'),
        content: const Text(
            'A fresh temporary password is generated (shown once) and their '
            'next login forces a change.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Reset password')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final r =
          await ref.read(systemRepositoryProvider).resetStaffPassword(s.uid);
      if (mounted) {
        await _showPasswordDialog(
            name: r.name, email: r.email, tempPassword: r.tempPassword);
      }
    } on ApiException catch (e) {
      _snackError(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snackOk(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _snackError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message), backgroundColor: AppColors.danger));
  }

  @override
  Widget build(BuildContext context) {
    final staff = ref.watch(platformStaffProvider);
    final myUid =
        ref.watch(authControllerProvider).valueOrNull?.user?.id ?? '';

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'ORIGINAL accounts have implicit full access — tap one to '
                  'bring it under managed grants. Everyone you add is '
                  'enforced per grant, per request.',
                  style:
                      TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _busy ? null : _addStaff,
                icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                label: const Text('Add staff'),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh_rounded, size: 20),
                onPressed: () => ref.invalidate(platformStaffProvider),
              ),
            ],
          ),
        ),
        Expanded(
          child: AsyncValueView(
            value: staff,
            onRetry: () => ref.invalidate(platformStaffProvider),
            data: (list) => list.isEmpty
                ? const EmptyState(
                    title: 'No managed staff yet',
                    message:
                        'Add your first colleague — pick exactly which console '
                        'sections they can read, edit or delete.',
                    icon: Icons.admin_panel_settings_outlined,
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                    itemCount: list.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final s = list[i];
                      final isSelf = s.uid == myUid;
                      return ListTile(
                        contentPadding:
                            const EdgeInsets.symmetric(vertical: 4),
                        enabled: !_busy,
                        leading: CircleAvatar(
                          radius: 18,
                          backgroundColor: s.isActive
                              ? AppColors.cream100
                              : AppColors.danger.withValues(alpha: 0.1),
                          child: Text(
                            s.name.isEmpty
                                ? '?'
                                : s.name.characters.first.toUpperCase(),
                            style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: AppColors.charcoal700),
                          ),
                        ),
                        title: Row(
                          children: [
                            Flexible(
                              child: Text(s.name,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                            ),
                            const SizedBox(width: 8),
                            if (!s.managed)
                              const StatusChip('ORIGINAL · FULL ACCESS',
                                  tone: StatusTone.brand)
                            else if (s.superuser)
                              const StatusChip('SUPERUSER',
                                  tone: StatusTone.brand)
                            else
                              StatusChip(
                                  '${s.sectionCount} '
                                  '${s.sectionCount == 1 ? 'section' : 'sections'}',
                                  tone: StatusTone.neutral),
                            if (!s.isActive) ...[
                              const SizedBox(width: 6),
                              const StatusChip('DISABLED',
                                  tone: StatusTone.danger),
                            ],
                            if (isSelf) ...[
                              const SizedBox(width: 6),
                              const StatusChip('YOU', tone: StatusTone.info),
                            ],
                          ],
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            '${s.email}'
                            '${s.createdAt != null ? ' · added ${Formatters.date(s.createdAt!)}' : ''}'
                            '${s.createdBy != null ? ' by ${s.createdBy}' : ''}'
                            '${s.lastLoginAt != null ? ' · signed in ${Formatters.smartDate(s.lastLoginAt!)}' : ''}',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                        trailing: isSelf
                            ? Tooltip(
                                message: s.managed
                                    ? 'You cannot edit your own account — ask '
                                        'another staff admin.'
                                    : 'Your account — original, full access. '
                                        'Another admin can bring it under '
                                        'managed grants.',
                                child: const Icon(Icons.lock_outline_rounded,
                                    size: 18, color: AppColors.charcoal400),
                              )
                            : PopupMenuButton<String>(
                                tooltip: 'Staff actions',
                                enabled: !_busy,
                                icon: const Icon(Icons.more_vert_rounded,
                                    size: 20, color: AppColors.charcoal500),
                                onSelected: (a) => switch (a) {
                                  'edit' => _editStaff(s),
                                  'reset' => _resetPassword(s),
                                  'toggle' => _toggleActive(s),
                                  'revoke' => _revokePlatform(s),
                                  'delete' => _deleteAccount(s),
                                  _ => null,
                                },
                                itemBuilder: (_) => [
                                  PopupMenuItem(
                                    value: 'edit',
                                    child: ListTile(
                                      dense: true,
                                      contentPadding: EdgeInsets.zero,
                                      leading: const Icon(Icons.tune_rounded,
                                          size: 19),
                                      title: Text(s.managed
                                          ? 'Edit access…'
                                          : 'Manage access…'),
                                    ),
                                  ),
                                  if (s.managed) ...[
                                    const PopupMenuItem(
                                      value: 'reset',
                                      child: ListTile(
                                        dense: true,
                                        contentPadding: EdgeInsets.zero,
                                        leading: Icon(Icons.password_rounded,
                                            size: 19),
                                        title: Text('Reset password…'),
                                      ),
                                    ),
                                    PopupMenuItem(
                                      value: 'toggle',
                                      child: ListTile(
                                        dense: true,
                                        contentPadding: EdgeInsets.zero,
                                        leading: Icon(
                                          s.isActive
                                              ? Icons.pause_circle_outlined
                                              : Icons
                                                  .play_circle_outline_rounded,
                                          size: 19,
                                          color: s.isActive
                                              ? AppColors.danger
                                              : AppColors.success,
                                        ),
                                        title: Text(
                                          s.isActive
                                              ? 'Deactivate…'
                                              : 'Reactivate',
                                          style: TextStyle(
                                              color: s.isActive
                                                  ? AppColors.danger
                                                  : null),
                                        ),
                                      ),
                                    ),
                                  ],
                                  const PopupMenuDivider(),
                                  const PopupMenuItem(
                                    value: 'revoke',
                                    child: ListTile(
                                      dense: true,
                                      contentPadding: EdgeInsets.zero,
                                      leading: Icon(Icons.shield_outlined,
                                          size: 19, color: AppColors.danger),
                                      title: Text('Remove platform access…',
                                          style: TextStyle(
                                              color: AppColors.danger)),
                                    ),
                                  ),
                                  const PopupMenuItem(
                                    value: 'delete',
                                    child: ListTile(
                                      dense: true,
                                      contentPadding: EdgeInsets.zero,
                                      leading: Icon(
                                          Icons.delete_forever_rounded,
                                          size: 19,
                                          color: AppColors.danger),
                                      title: Text('Delete account…',
                                          style: TextStyle(
                                              color: AppColors.danger)),
                                    ),
                                  ),
                                ],
                              ),
                        onTap:
                            _busy || isSelf ? null : () => _editStaff(s),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────── the grants editor ───────────────────────

class StaffEditorResult {
  const StaffEditorResult({
    required this.name,
    required this.email,
    required this.superuser,
    required this.grants,
  });
  final String name;
  final String email;
  final bool superuser;
  final Map<String, Map<String, bool>> grants;
}

/// Create (existing == null) or edit a staff member's atomic grants.
Future<StaffEditorResult?> showStaffEditorSheet(
  BuildContext context, {
  PlatformStaff? existing,
}) {
  return showModalBottomSheet<StaffEditorResult>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _StaffEditorSheet(existing: existing),
  );
}

class _StaffEditorSheet extends StatefulWidget {
  const _StaffEditorSheet({this.existing});

  final PlatformStaff? existing;

  @override
  State<_StaffEditorSheet> createState() => _StaffEditorSheetState();
}

class _StaffEditorSheetState extends State<_StaffEditorSheet> {
  late final TextEditingController _name =
      TextEditingController(text: widget.existing?.name ?? '');
  late final TextEditingController _email =
      TextEditingController(text: widget.existing?.email ?? '');
  late bool _superuser = widget.existing?.superuser ?? false;
  late final Map<String, Map<String, bool>> _grants = {
    for (final (key, _) in kStaffSections)
      key: {
        'read': widget.existing?.grants[key]?['read'] ?? false,
        'edit': widget.existing?.grants[key]?['edit'] ?? false,
        'delete': widget.existing?.grants[key]?['delete'] ?? false,
      },
  };

  static final _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  bool get _isEdit => widget.existing != null;

  bool get _valid =>
      _name.text.trim().length >= 2 &&
      (_isEdit || _emailPattern.hasMatch(_email.text.trim()));

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    super.dispose();
  }

  void _set(String section, String action, bool value) {
    setState(() {
      _grants[section]![action] = value;
      // edit/delete without read is unusable — auto-grant read (atomic on the
      // wire; this is just editor convenience).
      if (value && action != 'read') _grants[section]!['read'] = true;
    });
  }

  void _submit() {
    Navigator.of(context).pop(StaffEditorResult(
      name: _name.text.trim(),
      email: _email.text.trim(),
      superuser: _superuser,
      grants: _grants,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.of(context).size.height * 0.92;
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 680, maxHeight: maxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 12, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _isEdit
                            ? 'Edit access — ${widget.existing!.name}'
                            : 'Add staff',
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.w700),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  shrinkWrap: true,
                  children: [
                    TextField(
                      controller: _name,
                      textCapitalization: TextCapitalization.words,
                      decoration:
                          const InputDecoration(labelText: 'Full name'),
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _email,
                      enabled: !_isEdit,
                      keyboardType: TextInputType.emailAddress,
                      decoration: InputDecoration(
                        labelText: 'Email (their login)',
                        helperText: _isEdit
                            ? 'Email cannot be changed'
                            : 'A temporary password is generated for you to '
                                'hand over; first login forces a change.',
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Superuser',
                          style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w600)),
                      subtitle: const Text(
                        'Full access to everything, including future sections. '
                        'Leave off to pick atomic grants below.',
                        style: TextStyle(fontSize: 12),
                      ),
                      value: _superuser,
                      onChanged: (v) => setState(() => _superuser = v),
                    ),
                    if (!_superuser) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: const [
                          Expanded(
                              child: Text('SECTION',
                                  style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.4,
                                      color: AppColors.charcoal400))),
                          SizedBox(
                              width: 64,
                              child: Text('READ',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.4,
                                      color: AppColors.charcoal400))),
                          SizedBox(
                              width: 64,
                              child: Text('EDIT',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.4,
                                      color: AppColors.charcoal400))),
                          SizedBox(
                              width: 64,
                              child: Text('DELETE',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.4,
                                      color: AppColors.charcoal400))),
                        ],
                      ),
                      const Divider(height: 12),
                      for (final (key, label) in kStaffSections)
                        Row(
                          children: [
                            Expanded(
                              child: Text(label,
                                  style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600)),
                            ),
                            for (final action in const [
                              'read',
                              'edit',
                              'delete'
                            ])
                              SizedBox(
                                width: 64,
                                child: Checkbox(
                                  value: _grants[key]![action] ?? false,
                                  onChanged: (v) =>
                                      _set(key, action, v ?? false),
                                ),
                              ),
                          ],
                        ),
                    ],
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                child: Row(
                  children: [
                    const Spacer(),
                    FilledButton(
                      onPressed: _valid ? _submit : null,
                      child: Text(_isEdit ? 'Save access' : 'Create staff'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
