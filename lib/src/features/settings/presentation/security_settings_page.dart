import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/store_settings.dart';
import '../../auth/application/auth_controller.dart';
import 'settings_fields.dart';
import 'settings_shell.dart';

/// Settings → Security & data (admins) / App updates (everyone else).
class SecuritySettingsPage extends ConsumerWidget {
  const SecuritySettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isAdmin =
        ref.watch(authControllerProvider).valueOrNull?.user?.isAdmin ?? false;
    return SettingsAreaPage(
      title: isAdmin ? 'Security & data' : 'App updates',
      builder: (s, discard) => _SecurityForm(settings: s, onDiscard: discard),
    );
  }
}

class _SecurityForm extends ConsumerStatefulWidget {
  const _SecurityForm({required this.settings, required this.onDiscard});
  final StoreSettings settings;
  final VoidCallback onDiscard;

  @override
  ConsumerState<_SecurityForm> createState() => _SecurityFormState();
}

class _SecurityFormState extends ConsumerState<_SecurityForm>
    with SettingsAreaFormState {
  late final _passwordExpiryDays = TextEditingController(
    text: widget.settings.passwordExpiryDays.toString(),
  );

  bool get _isAdmin =>
      ref.read(authControllerProvider).valueOrNull?.user?.isAdmin ?? false;

  @override
  void initState() {
    super.initState();
    _passwordExpiryDays.addListener(changed);
    captureBaseline();
  }

  @override
  void dispose() {
    _passwordExpiryDays.dispose();
    super.dispose();
  }

  // The password rule is admin-only; anyone else has nothing to save here.
  @override
  Map<String, Object?> buildPatch() => {
    if (_isAdmin)
      'passwordExpiryDays': int.tryParse(_passwordExpiryDays.text.trim()) ?? 0,
  };

  @override
  Widget build(BuildContext context) {
    final isAdmin =
        ref.watch(authControllerProvider).valueOrNull?.user?.isAdmin ?? false;
    return SettingsAreaBody(
      intro: isAdmin
          ? 'Who can get in and what they did, your test data, and the app '
                'version you are running.'
          : 'The app version you are running.',
      dirty: dirty,
      saving: saving,
      justSaved: justSaved,
      onSave: isAdmin ? save : null,
      onDiscard: widget.onDiscard,
      children: [
        if (isAdmin) ...[
          SettingsSection(
            title: 'Passwords',
            children: [
              SettingsTextField(
                label: 'Force password reset every N days (0 = never)',
                controller: _passwordExpiryDays,
                keyboard: TextInputType.number,
                helper:
                    'When set, every user must choose a new password once '
                    'theirs is older than this, confirmed with their current '
                    'password. Applies to all users, including admins.',
              ),
            ],
          ),
          const SettingsSection(
            title: 'Activity and data',
            children: [
              SettingsLinkTile(
                icon: Icons.history_rounded,
                title: 'Audit log',
                subtitle: 'Logins, page views and every action',
                path: '/settings/audit',
              ),
              SettingsLinkTile(
                icon: Icons.cleaning_services_rounded,
                title: 'Data management',
                subtitle: 'Archive or restore test data',
                path: '/settings/data-management',
                danger: true,
              ),
            ],
          ),
        ],
        const SettingsSection(
          title: 'App updates',
          children: [AppUpdatesTile()],
        ),
      ],
    );
  }
}
