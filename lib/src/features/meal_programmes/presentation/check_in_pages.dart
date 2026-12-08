
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_config.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../roles/data/roles_repository.dart';
import '../data/meal_checkin.dart';
import '../data/meal_programmes_models.dart';
import '../data/meal_programmes_repository.dart';
import 'meal_programmes_page.dart';

const _muted = TextStyle(fontSize: 13, color: AppColors.charcoal500);
const _h = TextStyle(fontSize: 16, fontWeight: FontWeight.w700);

/// Where the store chooses how people check in for a meal. The choice itself
/// is [CheckInMethodPicker], which Settings → Meal programmes shows too.
class CheckInSettingsPage extends ConsumerWidget {
  const CheckInSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perms = ref.watch(permissionsProvider);
    final method = ref.watch(checkInMethodProvider);
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Back to meal programmes',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => context.go('/meal-programmes'),
        ),
        title: const Text('How people check in'),
      ),
      body: SafeArea(
        child: !perms.can('meal_programmes.view')
            ? const EmptyState(icon: Icons.lock_outline_rounded, title: 'You do not have access to meal programmes')
            : AsyncValueView<CheckInMethod>(
                value: method,
                onRetry: () => ref.invalidate(checkInMethodProvider),
                data: (current) => Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: [CheckInMethodPicker(current: current)],
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}

/// The store's check-in method: one choice per store, what to do next for it,
/// and (for a terminal) the registered terminals. Shown on `/meal-check-in` and
/// in Settings → Meal programmes, so the two can never differ.
class CheckInMethodPicker extends ConsumerStatefulWidget {
  const CheckInMethodPicker({super.key, required this.current});
  final CheckInMethod current;
  @override
  ConsumerState<CheckInMethodPicker> createState() => _CheckInMethodPickerState();
}

class _CheckInMethodPickerState extends ConsumerState<CheckInMethodPicker> {
  bool _saving = false;

  Future<void> _choose(CheckInMethod m) async {
    setState(() => _saving = true);
    try {
      await ref.read(mealCheckInRepositoryProvider).setMethod(m);
      ref.invalidate(checkInMethodProvider);
    } catch (e) {
      if (mounted) mpShowError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canManage = ref.watch(permissionsProvider).can('meal_programmes.manage');
    final current = widget.current;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Choose one way for people to check in for a meal. Whatever you choose, staff can still '
          'find a name on the list, so nobody misses a meal over a lost card.',
          style: _muted,
        ),
        const SizedBox(height: 12),
        for (final m in CheckInMethod.values)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Material(
              color: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: m == current ? AppColors.brand700 : AppColors.cream100, width: m == current ? 2 : 1),
              ),
              child: InkWell(
                key: Key('checkin-${m.wire}'),
                borderRadius: BorderRadius.circular(14),
                onTap: !canManage || _saving || m == current ? null : () => _choose(m),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        m == current ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                        color: m == current ? AppColors.brand700 : AppColors.charcoal400,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(m.label, style: const TextStyle(fontWeight: FontWeight.w700)),
                            const SizedBox(height: 2),
                            Text(m.blurb, style: _muted),
                          ],
                        ),
                      ),
                      if (m == current) const StatusChip('In use', tone: StatusTone.success),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (!canManage) const Text('Only someone who manages meal programmes can change this.', style: _muted),
        const SizedBox(height: 8),
        _NextSteps(method: current),
        if (current == CheckInMethod.bioScanner) ...[
          const SizedBox(height: 12),
          const ScannerAppCard(),
        ],
        if (current == CheckInMethod.terminal && canManage) ...[
          const SizedBox(height: 12),
          const _Terminals(),
        ],
      ],
    );
  }
}

class _NextSteps extends StatelessWidget {
  const _NextSteps({required this.method});
  final CheckInMethod method;

  @override
  Widget build(BuildContext context) {
    final text = switch (method) {
      CheckInMethod.list => 'Nothing else to set up.',
      CheckInMethod.photo =>
        "Next: open a programme, tap a person, and add their photo. Someone with no photo is still served by name. "
            "Only take a child's photo with the school's and the parent's agreement.",
      CheckInMethod.qr =>
        'Next: open a programme and press "QR codes" to print one for each person. A lost code can be replaced; the old one stops working.',
      CheckInMethod.card =>
        'Next: open a programme, tap a person, and enter the number on their card. Plug a card reader into the tablet: it types the number for you.',
      CheckInMethod.terminal =>
        'Next: register the terminal below, then on each person enter the number the terminal knows them by. '
            'Fingerprints and faces stay on the terminal. This app never receives or stores them. '
            'Get written agreement from the school and parents before enrolling children on a terminal.',
      CheckInMethod.bioScanner =>
        'Next: open the scanner app on a phone and sign in with a staff account from this store. Choose a programme there, '
            'enroll each person by capturing their face, then use Validate at the serving point. '
            'Face data is kept with this store so any signed-in phone can recognise the person, also with no connection. '
            'Get written agreement from the school and parents before enrolling children.',
    };
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [const Text('What to do next', style: _h), const SizedBox(height: 4), Text(text)],
      ),
    );
  }
}

/// Where staff get the SheezScan Android app, and how to install it. The app
/// is not on Google Play, so the phone has to be told to allow the install.
class ScannerAppCard extends StatelessWidget {
  const ScannerAppCard({super.key});

  static const _steps = [
    'On the Android phone, open this page and press "Download SheezScan". '
        'Or press "Copy link" here and send the link to the phone.',
    'Open the downloaded file, "sheezscan.apk". If the phone says it cannot install '
        'apps from this source, press Settings, allow it, then go back.',
    'Press Install. If Play Protect asks, choose "Install anyway".',
    'Open SheezScan and sign in with a staff account from this store.',
  ];

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Get the SheezScan app', style: _h),
          const SizedBox(height: 4),
          const Text(
            'SheezScan is the scanner app for Android phones. It is installed from this page, not from Google Play. '
            'There is no iPhone version yet.',
            style: _muted,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                key: const Key('scanner-app-download'),
                onPressed: () => launchUrl(Uri.parse(AppConfig.scannerApkUrl), mode: LaunchMode.externalApplication),
                icon: const Icon(Icons.download_rounded),
                label: const Text('Download SheezScan'),
              ),
              OutlinedButton.icon(
                key: const Key('scanner-app-copy-link'),
                onPressed: () async {
                  await Clipboard.setData(const ClipboardData(text: AppConfig.scannerApkUrl));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Link copied')));
                  }
                },
                icon: const Icon(Icons.link_rounded),
                label: const Text('Copy link'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          const Text('To install it', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          for (var i = 0; i < _steps.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(width: 22, child: Text('${i + 1}.', style: const TextStyle(fontWeight: FontWeight.w700))),
                  Expanded(child: Text(_steps[i])),
                ],
              ),
            ),
          const Text(
            'To update the app later, download it again and install it over the old one.',
            style: _muted,
          ),
        ],
      ),
    );
  }
}

class _Terminals extends ConsumerWidget {
  const _Terminals();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(checkInDevicesProvider);
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(child: Text('Terminals', style: _h)),
              TextButton.icon(
                key: const Key('checkin-add-terminal'),
                onPressed: () async {
                  final added = await showDialog<CheckInDevice>(context: context, builder: (_) => const _AddTerminalDialog());
                  ref.invalidate(checkInDevicesProvider);
                  if (added?.key != null && context.mounted) {
                    await showDialog<void>(context: context, builder: (_) => _TerminalKeyDialog(device: added!));
                  }
                },
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add'),
              ),
            ],
          ),
          list.when(
            loading: () => const LinearProgressIndicator(),
            error: (e, _) => Text(mpErrorText(e), style: _muted),
            data: (devices) {
              final live = devices.where((d) => d.active).toList();
              if (live.isEmpty) return const Text('No terminal registered yet.', style: _muted);
              return Column(
                children: [
                  for (final d in live)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(d.name),
                      subtitle: Text(
                        '${d.programmeName} · ${d.lastSeenAt == null ? 'never heard from' : 'last heard from ${TimeOfDay.fromDateTime(d.lastSeenAt!).format(context)}'}',
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: TextButton(
                        onPressed: () async {
                          try {
                            await ref.read(mealCheckInRepositoryProvider).removeDevice(d.id);
                            ref.invalidate(checkInDevicesProvider);
                          } catch (e) {
                            if (context.mounted) mpShowError(context, e);
                          }
                        },
                        child: const Text('Switch off'),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _AddTerminalDialog extends ConsumerStatefulWidget {
  const _AddTerminalDialog();
  @override
  ConsumerState<_AddTerminalDialog> createState() => _AddTerminalDialogState();
}

class _AddTerminalDialogState extends ConsumerState<_AddTerminalDialog> {
  final _name = TextEditingController();
  String? _programmeId;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final institutions = ref.watch(mpInstitutionsProvider).valueOrNull ?? const <MpInstitution>[];
    final programmes = [for (final i in institutions) for (final p in i.programmes) (id: p.id, label: '${i.name} · ${p.name}')];
    return AlertDialog(
      title: const Text('Add a terminal'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(key: const Key('terminal-name'), controller: _name, decoration: const InputDecoration(labelText: 'Name', hintText: 'Canteen door')),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: _programmeId,
              decoration: const InputDecoration(labelText: 'Programme it serves'),
              items: [for (final p in programmes) DropdownMenuItem(value: p.id, child: Text(p.label, overflow: TextOverflow.ellipsis))],
              onChanged: (v) => setState(() => _programmeId = v),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('terminal-save'),
          onPressed: _busy || _programmeId == null || _name.text.trim().isEmpty
              ? null
              : () async {
                  setState(() => _busy = true);
                  try {
                    final d = await ref.read(mealCheckInRepositoryProvider).addDevice(name: _name.text.trim(), programmeId: _programmeId!);
                    if (context.mounted) Navigator.pop(context, d);
                  } catch (e) {
                    if (context.mounted) {
                      setState(() => _busy = false);
                      mpShowError(context, e);
                    }
                  }
                },
          child: const Text('Add'),
        ),
      ],
    );
  }
}

class _TerminalKeyDialog extends StatelessWidget {
  const _TerminalKeyDialog({required this.device});
  final CheckInDevice device;

  @override
  Widget build(BuildContext context) {
    final url = '${Uri.base.origin}/api/meal-terminal/${device.key}';
    return AlertDialog(
      title: Text('${device.name} is registered'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Give this address to whoever sets up the terminal. It is shown once: copy it now.'),
            const SizedBox(height: 8),
            SelectableText(url, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
            const SizedBox(height: 8),
            const Text('The terminal sends the number of the person it recognised to this address. Anyone holding it can record meals, so keep it private.', style: _muted),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: url));
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Address copied')));
          },
          child: const Text('Copy'),
        ),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
      ],
    );
  }
}

/// A person's card, terminal number and photo.
class MemberCheckInDialog extends ConsumerStatefulWidget {
  const MemberCheckInDialog({super.key, required this.member});
  final MpMember member;
  @override
  ConsumerState<MemberCheckInDialog> createState() => _MemberCheckInDialogState();
}

class _MemberCheckInDialogState extends ConsumerState<MemberCheckInDialog> {
  final _card = TextEditingController();
  final _terminal = TextEditingController();
  bool _loaded = false;
  bool _busy = false;

  @override
  void dispose() {
    _card.dispose();
    _terminal.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, {bool close = false}) async {
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(memberIdentityProvider(widget.member.id));
      ref.invalidate(memberPhotoProvider(widget.member.id));
      if (close && mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) mpShowError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickPhoto() async {
    final picked = await FilePicker.platform.pickFiles(type: FileType.image, withData: true);
    final file = picked?.files.single;
    final Uint8List? bytes = file?.bytes;
    if (file == null || bytes == null) return;
    final ext = (file.extension ?? 'jpg').toLowerCase();
    final mime = ext == 'png' ? 'image/png' : (ext == 'webp' ? 'image/webp' : 'image/jpeg');
    await _run(() => ref.read(mealCheckInRepositoryProvider).setPhoto(widget.member.id, bytes: bytes, filename: file.name, mimeType: mime));
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.read(mealCheckInRepositoryProvider);
    final identity = ref.watch(memberIdentityProvider(widget.member.id));
    final id = identity.valueOrNull;
    if (id != null && !_loaded) {
      _loaded = true;
      _card.text = id.cardNumber ?? '';
      _terminal.text = id.terminalUserId ?? '';
    }
    return AlertDialog(
      title: Text('How ${widget.member.name} checks in'),
      content: SizedBox(
        width: 400,
        child: id == null
            ? SizedBox(height: 80, child: Center(child: identity.hasError ? Text(mpErrorText(identity.error!)) : const CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        MemberAvatar(memberId: widget.member.id, hasPhoto: id.hasPhoto, name: widget.member.name, size: 64),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Wrap(
                            spacing: 4,
                            children: [
                              TextButton(key: const Key('member-photo-add'), onPressed: _busy ? null : _pickPhoto, child: Text(id.hasPhoto ? 'Change photo' : 'Add photo')),
                              if (id.hasPhoto) TextButton(onPressed: _busy ? null : () => _run(() => repo.removePhoto(widget.member.id)), child: const Text('Remove')),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const Key('member-card'),
                      controller: _card,
                      decoration: const InputDecoration(labelText: 'Card number', helperText: 'Type it, or click here and tap the card on the reader'),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      key: const Key('member-terminal'),
                      controller: _terminal,
                      decoration: const InputDecoration(labelText: 'Number on the terminal', helperText: 'The user number the fingerprint or face terminal gave them'),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            id.hasFace ? 'Face enrolled with the scanner app' : 'Face not enrolled. Enroll it in the scanner app.',
                            key: const Key('member-face'),
                            style: _muted,
                          ),
                        ),
                        if (id.hasFace)
                          TextButton(
                            key: const Key('member-face-remove'),
                            onPressed: _busy ? null : () => _run(() => repo.removeFace(widget.member.id)),
                            child: const Text('Remove'),
                          ),
                      ],
                    ),
                    if (id.checkInCode != null) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(child: Text('QR code ${id.checkInCode}', style: _muted)),
                          TextButton(onPressed: _busy ? null : () => _run(() => repo.replaceQr(widget.member.id)), child: const Text('Replace')),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Close')),
        FilledButton(
          key: const Key('member-checkin-save'),
          onPressed: _busy || id == null
              ? null
              : () => _run(() => repo.setIdentity(widget.member.id, cardNumber: _card.text.trim(), terminalUserId: _terminal.text.trim()), close: true),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// A person's photo, or their initial when there is none or it has not loaded.
class MemberAvatar extends ConsumerWidget {
  const MemberAvatar({super.key, required this.memberId, required this.hasPhoto, required this.name, this.size = 40});
  final String memberId;
  final bool hasPhoto;
  final String name;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bytes = hasPhoto ? ref.watch(memberPhotoProvider(memberId)).valueOrNull : null;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size / 5),
      child: Container(
        width: size,
        height: size,
        color: AppColors.cream100,
        alignment: Alignment.center,
        child: bytes != null && bytes.isNotEmpty
            ? Image.memory(bytes, width: size, height: size, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, __, ___) => _initial())
            : _initial(),
      ),
    );
  }

  Widget _initial() => Text(
        name.isEmpty ? '?' : name.characters.first.toUpperCase(),
        style: TextStyle(fontSize: size * 0.42, fontWeight: FontWeight.w700, color: AppColors.charcoal500),
      );
}

