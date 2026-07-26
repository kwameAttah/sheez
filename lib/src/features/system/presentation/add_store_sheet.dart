import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/status_chip.dart';
import '../application/acting_tenant_controller.dart';
import '../data/system_repository.dart';

/// The console's "Add store" wizard: create + fully provision a store in one
/// flow (details → owner → review → credentials). Reuses the same provisioning
/// service the retired portal called; the server generates the owner's temp
/// password (shown once, first login forces a change) and deliberately writes
/// NO billing line — the result step points staff at the Subscription tab.
///
/// The `initial*`/[leadId] arguments pre-fill the form from a lead ("Create
/// the store" on a lead). A lead that completed the application form supplies
/// the owner's email too, which is the one field that used to force staff to
/// go hunting — with it filled, creating the store is a straight confirm.
Future<void> showAddStoreSheet(
  BuildContext context, {
  String? initialName,
  String? initialOwnerName,
  String? initialOwnerEmail,
  String? initialPhone,
  String? leadId,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _AddStoreSheet(
      initialName: initialName,
      initialOwnerName: initialOwnerName,
      initialOwnerEmail: initialOwnerEmail,
      initialPhone: initialPhone,
      leadId: leadId,
    ),
  );
}

/// The one and only display of a store owner's temp password (also used by the
/// "Retry setup" action, which mints a fresh one). Never stored client-side.
Future<void> showTempPasswordDialog(
  BuildContext context, {
  required String storeName,
  required String ownerEmail,
  required String tempPassword,
}) {
  // gofoodbasev2.web.app is the LIVE Flutter app; the bare gofoodbase.web.app
  // default site still serves the retired React shell (its /api proxy is all
  // that's still used). Owners must be sent to the v2 host.
  final credentials = 'Store: $storeName\n'
      'Login: https://gofoodbasev2.web.app\n'
      'Email: $ownerEmail\n'
      'Temporary password: $tempPassword\n'
      '(You will be asked to choose a new password on first login.)';
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: Text('Owner credentials for $storeName'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Copy these now — the password is shown ONLY this once. The owner '
            'must change it on first login.',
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
              'Email: $ownerEmail\nPassword: $tempPassword',
              style: const TextStyle(
                  fontFamily: 'monospace', fontSize: 13, height: 1.5),
            ),
          ),
          const SizedBox(height: 8),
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

enum _Step { details, owner, review, result }

class _AddStoreSheet extends ConsumerStatefulWidget {
  const _AddStoreSheet({
    this.initialName,
    this.initialOwnerName,
    this.initialOwnerEmail,
    this.initialPhone,
    this.leadId,
  });

  final String? initialName;
  final String? initialOwnerName;
  final String? initialOwnerEmail;
  final String? initialPhone;
  final String? leadId;

  @override
  ConsumerState<_AddStoreSheet> createState() => _AddStoreSheetState();
}

class _AddStoreSheetState extends ConsumerState<_AddStoreSheet> {
  _Step _step = _Step.details;
  bool _busy = false;
  String? _error;

  late final TextEditingController _name =
      TextEditingController(text: widget.initialName ?? '');
  late final TextEditingController _slug =
      TextEditingController(text: _slugify(widget.initialName ?? ''));
  late final TextEditingController _ownerName =
      TextEditingController(text: widget.initialOwnerName ?? '');
  late final TextEditingController _ownerEmail =
      TextEditingController(text: widget.initialOwnerEmail ?? '');
  late final TextEditingController _ownerPhone =
      TextEditingController(text: widget.initialPhone ?? '');

  bool _slugEdited = false;

  SystemTenant? _created;
  String? _tempPassword;

  static final _slugPattern = RegExp(r'^[a-z0-9-]+$');
  static final _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  static String _slugify(String name) {
    final s = name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'-+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
    return s.length > 50 ? s.substring(0, 50) : s;
  }

  @override
  void dispose() {
    _name.dispose();
    _slug.dispose();
    _ownerName.dispose();
    _ownerEmail.dispose();
    _ownerPhone.dispose();
    super.dispose();
  }

  bool get _detailsValid =>
      _name.text.trim().length >= 2 &&
      _slug.text.trim().length >= 2 &&
      _slugPattern.hasMatch(_slug.text.trim());

  bool get _ownerValid =>
      _ownerName.text.trim().isNotEmpty &&
      _emailPattern.hasMatch(_ownerEmail.text.trim());

  Future<void> _create() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await ref.read(systemRepositoryProvider).createTenant(
            name: _name.text.trim(),
            slug: _slug.text.trim(),
            ownerName: _ownerName.text.trim(),
            ownerEmail: _ownerEmail.text.trim(),
            ownerPhone: _ownerPhone.text.trim().isEmpty
                ? null
                : _ownerPhone.text.trim(),
            leadId: widget.leadId,
          );
      ref.invalidate(systemTenantsProvider);
      ref.invalidate(systemStatsProvider);
      if (widget.leadId != null) ref.invalidate(signupLeadsProvider);
      setState(() {
        _created = result.tenant;
        _tempPassword = result.tempPassword;
        _step = _Step.result;
      });
    } on ApiException catch (e) {
      setState(() {
        _error = e.message;
        final lower = e.message.toLowerCase();
        // Bounce back to the step that owns the conflicting field.
        if (lower.contains('slug')) {
          _step = _Step.details;
        } else if (lower.contains('email')) {
          _step = _Step.owner;
        }
      });
    } catch (_) {
      setState(() => _error =
          'Something went wrong while creating the store. If it now shows as '
          'PENDING_SETUP in the list, use "Retry setup" on its row.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Result-step shortcut: pick the new store as the console's managed store
  /// and land on its Subscription tab — where the billing line gets set.
  Future<void> _manageAndGoToSubscription() async {
    final t = _created;
    if (t == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(actingTenantControllerProvider.notifier)
          .start(t, mode: 'CONSOLE');
      if (!mounted) return;
      final router = GoRouter.of(context);
      Navigator.of(context).pop();
      router.go('/system/subscription');
      return;
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error =
          'Could not select the store — open its record and use "Manage store".');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final viewInsets = MediaQuery.of(context).viewInsets.bottom;
    final maxHeight = MediaQuery.of(context).size.height * 0.92;
    return Padding(
      padding: EdgeInsets.only(bottom: viewInsets),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 720, maxHeight: maxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _header(),
              if (_error != null) _errorBanner(_error!),
              Flexible(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  transitionBuilder: (child, anim) =>
                      FadeTransition(opacity: anim, child: child),
                  child: KeyedSubtree(
                    key: ValueKey(_step),
                    child: _body(),
                  ),
                ),
              ),
              _bottomBar(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header() {
    final (title, subtitle) = switch (_step) {
      _Step.details => ('Add store', 'Step 1 of 3 · The store itself'),
      _Step.owner => ('Add store', 'Step 2 of 3 · The owner\'s account'),
      _Step.review => ('Add store', 'Step 3 of 3 · Review & create'),
      _Step.result => ('Store created', 'Hand over the credentials, then finish setup'),
    };
    final canGoBack =
        !_busy && (_step == _Step.owner || _step == _Step.review);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
      child: Row(
        children: [
          if (canGoBack)
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded),
              onPressed: () => setState(() => _step =
                  _step == _Step.review ? _Step.owner : _Step.details),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(subtitle,
                    style: const TextStyle(
                        fontSize: 12.5, color: AppColors.charcoal500)),
              ],
            ),
          ),
          if (_step != _Step.result)
            IconButton(
              icon: const Icon(Icons.close_rounded),
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
            ),
        ],
      ),
    );
  }

  Widget _errorBanner(String message) => Container(
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.danger.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            const Icon(Icons.error_outline_rounded,
                size: 18, color: AppColors.danger),
            const SizedBox(width: 8),
            Expanded(
              child: Text(message,
                  style:
                      const TextStyle(fontSize: 12.5, color: AppColors.danger)),
            ),
          ],
        ),
      );

  Widget _body() => switch (_step) {
        _Step.details => _detailsStep(),
        _Step.owner => _ownerStep(),
        _Step.review => _reviewStep(),
        _Step.result => _resultStep(),
      };

  Widget _detailsStep() => ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
        shrinkWrap: true,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              labelText: 'Store name',
              hintText: 'e.g. Mama Aku\'s Kitchen',
            ),
            onChanged: (v) => setState(() {
              if (!_slugEdited) _slug.text = _slugify(v);
            }),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _slug,
            decoration: InputDecoration(
              labelText: 'Slug',
              hintText: 'mama-akus-kitchen',
              helperText:
                  'Lowercase letters, numbers and hyphens. The storefront lives at '
                  'gofoodbase.web.app/order/${_slug.text.isEmpty ? '<slug>' : _slug.text}',
              errorText: _slug.text.isNotEmpty && !_detailsValid
                  ? 'Lowercase letters, numbers and hyphens only (min 2 chars)'
                  : null,
            ),
            onChanged: (v) => setState(() {
              _slugEdited = v.isNotEmpty;
              if (v.isEmpty) _slug.text = _slugify(_name.text);
            }),
          ),
        ],
      );

  Widget _ownerStep() => ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
        shrinkWrap: true,
        children: [
          const Text(
            'This person gets the store\'s ADMIN account. The server generates '
            'a temporary password — you\'ll see it exactly once on the next '
            'screen, and their first login forces a change.',
            style: TextStyle(fontSize: 13, color: AppColors.charcoal600),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _ownerName,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Owner name'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _ownerEmail,
            keyboardType: TextInputType.emailAddress,
            decoration: InputDecoration(
              labelText: 'Owner email (their login)',
              errorText: _ownerEmail.text.isNotEmpty &&
                      !_emailPattern.hasMatch(_ownerEmail.text.trim())
                  ? 'Enter a valid email address'
                  : null,
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _ownerPhone,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: 'Owner phone (optional)',
              hintText: 'e.g. 0241234567',
            ),
          ),
        ],
      );

  Widget _reviewStep() {
    Widget row(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 120,
                child: Text(label.toUpperCase(),
                    style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                        color: AppColors.charcoal400)),
              ),
              Expanded(
                child: Text(value,
                    style: const TextStyle(
                        fontSize: 13.5, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        );

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
      shrinkWrap: true,
      children: [
        row('Store', _name.text.trim()),
        row('Slug', _slug.text.trim()),
        row('Owner', _ownerName.text.trim()),
        row('Email', _ownerEmail.text.trim()),
        if (_ownerPhone.text.trim().isNotEmpty)
          row('Phone', _ownerPhone.text.trim()),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.cream100,
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Text(
            'What happens: the owner\'s account, Ghana tax rates, customer '
            'tiers and default settings are provisioned, and the store starts '
            'on TRIAL status. No billing line is set — the store shows as '
            '"Unconfigured" until you save its Subscription tab (the next '
            'screen links straight there).',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal600),
          ),
        ),
      ],
    );
  }

  Widget _resultStep() {
    final t = _created;
    final password = _tempPassword ?? '';
    if (t == null) return const SizedBox.shrink();

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
      shrinkWrap: true,
      children: [
        Row(
          children: [
            const Icon(Icons.check_circle_rounded,
                color: AppColors.success, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text('${t.name} is live on a trial',
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w700)),
            ),
            const StatusChip('TRIAL', tone: StatusTone.info),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.cream100,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'OWNER CREDENTIALS — SHOWN ONLY ONCE',
                style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                    color: AppColors.charcoal400),
              ),
              const SizedBox(height: 6),
              SelectableText(
                'Email: ${t.ownerEmail}\nPassword: $password',
                style: const TextStyle(
                    fontFamily: 'monospace', fontSize: 13, height: 1.5),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('Copy credentials'),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(
                        text: 'Store: ${t.name}\n'
                            'Login: https://gofoodbasev2.web.app\n'
                            'Email: ${t.ownerEmail}\n'
                            'Temporary password: $password\n'
                            '(You will be asked to choose a new password on first login.)'));
                    ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Credentials copied')));
                  },
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _NextStep(
          number: '1',
          title: 'Send the owner their login',
          body:
              'WhatsApp or tell them the email + temporary password above. First '
              'login forces a password change.',
        ),
        _NextStep(
          number: '2',
          title: 'Set the billing line',
          body:
              'The store reads "Unconfigured" until its trial/subscription dates '
              'are saved on the Subscription tab.',
          action: TextButton(
            onPressed: _busy ? null : _manageAndGoToSubscription,
            child: const Text('Open Subscription →'),
          ),
        ),
        _NextStep(
          number: '3',
          title: 'Onboard with AI',
          body:
              'Open the store\'s record on the Stores page and mint an agent key '
              'under "Onboard with AI" — your AI agent seeds the menu, photos and '
              'settings for you.',
        ),
      ],
    );
  }

  Widget _bottomBar() {
    final (label, onPressed) = switch (_step) {
      _Step.details => (
          'Continue',
          _detailsValid ? () => setState(() => _step = _Step.owner) : null
        ),
      _Step.owner => (
          'Continue',
          _ownerValid ? () => setState(() => _step = _Step.review) : null
        ),
      _Step.review => ('Create store', _busy ? null : _create),
      _Step.result => ('Done', () => Navigator.of(context).pop()),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      child: Row(
        children: [
          const Spacer(),
          FilledButton(
            onPressed: onPressed,
            child: _busy && _step == _Step.review
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
                  )
                : Text(label),
          ),
        ],
      ),
    );
  }
}

/// A numbered next-step row on the result screen.
class _NextStep extends StatelessWidget {
  const _NextStep({
    required this.number,
    required this.title,
    required this.body,
    this.action,
  });

  final String number;
  final String title;
  final String body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 12,
            backgroundColor: AppColors.brand600,
            child: Text(number,
                style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Colors.white)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 13.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(body,
                    style: const TextStyle(
                        fontSize: 12.5, color: AppColors.charcoal600)),
                if (action != null) action!,
              ],
            ),
          ),
        ],
      ),
    );
  }
}
