import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/status_chip.dart';
import '../../apply/data/lead_form_models.dart';
import '../../apply/presentation/application_field_input.dart';
import '../data/system_repository.dart';
import 'add_store_sheet.dart';

/// One lead, end to end: share its application link, read what the shop sent,
/// leave them an update they can actually see, and turn it into a store.
///
/// The sheet is the whole workflow — the list row is just a summary — so the
/// answers, the link and the convert action are never more than one tap apart.
Future<void> showLeadDetailSheet(BuildContext context, SignupLead lead) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _LeadDetailSheet(leadId: lead.id, initial: lead),
  );
}

class _LeadDetailSheet extends ConsumerStatefulWidget {
  const _LeadDetailSheet({required this.leadId, required this.initial});

  final String leadId;
  final SignupLead initial;

  @override
  ConsumerState<_LeadDetailSheet> createState() => _LeadDetailSheetState();
}

class _LeadDetailSheetState extends ConsumerState<_LeadDetailSheet> {
  late SignupLead _lead = widget.initial;
  late final TextEditingController _publicNote =
      TextEditingController(text: widget.initial.publicNote ?? '');
  late final TextEditingController _notes =
      TextEditingController(text: widget.initial.notes ?? '');

  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // The list row carries a summary; pull the full record (answers included)
    // as soon as the sheet opens.
    _refresh();
  }

  @override
  void dispose() {
    _publicNote.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final fresh = await ref.read(systemRepositoryProvider).lead(widget.leadId);
      if (!mounted) return;
      setState(() {
        _lead = fresh;
        if (_publicNote.text.isEmpty) _publicNote.text = fresh.publicNote ?? '';
        if (_notes.text.isEmpty) _notes.text = fresh.notes ?? '';
      });
    } catch (_) {
      // The summary we were handed is enough to work with — stay quiet.
    }
  }

  String? get _url => _lead.token == null || _lead.token!.isEmpty
      ? null
      : AppConfig.applyUrl(_lead.token!);

  Future<T?> _run<T>(Future<T> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await action();
      ref.invalidate(signupLeadsProvider);
      return result;
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    return null;
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _setStatus(String status) async {
    final updated = await _run(() =>
        ref.read(systemRepositoryProvider).updateLead(_lead.id, status: status));
    if (updated != null && mounted) {
      setState(() => _lead = updated);
      _toast('Marked ${status.toLowerCase()}');
    }
  }

  Future<void> _saveNotes() async {
    final updated = await _run(() => ref.read(systemRepositoryProvider).updateLead(
          _lead.id,
          notes: _notes.text.trim(),
          publicNote: _publicNote.text.trim(),
        ));
    if (updated != null && mounted) {
      setState(() => _lead = updated);
      _toast(_publicNote.text.trim().isEmpty
          ? 'Notes saved'
          : 'Saved — the shop sees your update on their link');
    }
  }

  Future<void> _issueLink({bool rotate = false}) async {
    final updated = await _run(() =>
        ref.read(systemRepositoryProvider).issueLeadLink(_lead.id, rotate: rotate));
    if (updated != null && mounted) {
      setState(() => _lead = updated);
      _toast(rotate ? 'New link created — the old one no longer works' : 'Link ready');
    }
  }

  Future<void> _setLinkActive(bool active) async {
    final updated = await _run(() => ref
        .read(systemRepositoryProvider)
        .updateLead(_lead.id, tokenRevoked: !active));
    if (updated != null && mounted) {
      setState(() => _lead = updated);
      _toast(active ? 'Link turned back on' : 'Link turned off');
    }
  }

  /// Open the Add-store wizard pre-filled from the mapped answers, so a
  /// completed application becomes a store without retyping anything.
  Future<void> _convert(LeadForm? form) async {
    final mapped = _mappedAnswers(form, _lead);
    if (!mounted) return;
    Navigator.of(context).pop();
    await showAddStoreSheet(
      context,
      initialName: mapped['storeName'] ?? _lead.title,
      initialOwnerName: mapped['ownerName'] ?? _lead.name,
      initialOwnerEmail: mapped['ownerEmail'] ?? _lead.email,
      initialPhone: mapped['ownerPhone'] ?? _lead.phone,
      leadId: _lead.id,
    );
  }

  @override
  Widget build(BuildContext context) {
    final formAsync = ref.watch(leadFormProvider);
    final form = formAsync.valueOrNull;
    final maxHeight = MediaQuery.of(context).size.height * 0.92;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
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
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                  children: [
                    _progressStrip(),
                    const SizedBox(height: 16),
                    _linkSection(),
                    const SizedBox(height: 20),
                    _attachmentsSection(form),
                    const SizedBox(height: 20),
                    _answersSection(form),
                    const SizedBox(height: 20),
                    _updateSection(),
                    const SizedBox(height: 20),
                    _notesSection(),
                  ],
                ),
              ),
              _bottomBar(form),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header() => Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 10, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          _lead.title,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 19, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 8),
                      StatusChip(_lead.status, tone: leadStatusTone(_lead.status)),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    [
                      if (_lead.name.isNotEmpty) _lead.name,
                      if (_lead.phone.isNotEmpty) _lead.phone,
                      if ((_lead.email ?? '').isNotEmpty) _lead.email!,
                    ].join(' · '),
                    style: const TextStyle(
                        fontSize: 12.5, color: AppColors.charcoal500),
                  ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.close_rounded),
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
            ),
          ],
        ),
      );

  Widget _errorBanner(String message) => Container(
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 6),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.danger.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            const Icon(Icons.error_outline_rounded, size: 18, color: AppColors.danger),
            const SizedBox(width: 8),
            Expanded(
              child: Text(message,
                  style: const TextStyle(fontSize: 12.5, color: AppColors.danger)),
            ),
          ],
        ),
      );

  /// Three facts staff actually chase: did they open it, did they send it,
  /// when did it arrive.
  Widget _progressStrip() {
    final items = <({IconData icon, String label, String value, bool good})>[
      (
        icon: Icons.visibility_outlined,
        label: 'Opened link',
        value: _lead.openedAt == null ? 'Never' : Formatters.smartDate(_lead.openedAt!),
        good: _lead.openedAt != null,
      ),
      (
        icon: Icons.assignment_turned_in_outlined,
        label: 'Form',
        value: _lead.submitted
            ? Formatters.smartDate(_lead.submittedAt ?? _lead.createdAt ?? DateTime.now())
            : 'Not sent',
        good: _lead.submitted,
      ),
      (
        icon: Icons.schedule_rounded,
        label: 'Lead created',
        value: _lead.createdAt == null ? '—' : Formatters.smartDate(_lead.createdAt!),
        good: true,
      ),
    ];
    return Row(
      children: [
        for (final it in items)
          Expanded(
            child: Container(
              margin: const EdgeInsets.only(right: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.cream100,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(it.icon,
                          size: 13,
                          color: it.good ? AppColors.sage500 : AppColors.charcoal400),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          it.label.toUpperCase(),
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.5,
                            color: AppColors.charcoal400,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    it.value,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _linkSection() {
    final url = _url;
    final off = _lead.tokenRevoked;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionLabel(
          'Application link',
          trailing: url == null
              ? null
              : Text(
                  off ? 'TURNED OFF' : 'ACTIVE',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                    color: off ? AppColors.danger : AppColors.sage500,
                  ),
                ),
        ),
        const SizedBox(height: 8),
        if (url == null) ...[
          const Text(
            'This lead has no application link yet — create one to let the shop '
            'fill in their own details.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500, height: 1.45),
          ),
          const SizedBox(height: 10),
          FilledButton.tonalIcon(
            onPressed: _busy ? null : () => _issueLink(),
            icon: const Icon(Icons.link_rounded, size: 17),
            label: const Text('Create application link'),
          ),
        ] else ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: AppColors.cream100,
              borderRadius: BorderRadius.circular(10),
            ),
            child: SelectableText(
              url,
              style: const TextStyle(
                  fontFamily: 'monospace', fontSize: 12, height: 1.4),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 4,
            runSpacing: 2,
            children: [
              TextButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: url));
                  _toast('Link copied');
                },
                icon: const Icon(Icons.copy_rounded, size: 15),
                label: const Text('Copy link'),
              ),
              TextButton.icon(
                onPressed: () {
                  final who = _lead.name.trim().split(' ').first;
                  Clipboard.setData(ClipboardData(
                    text: 'Hi${who.isEmpty ? '' : ' $who'}, this is goFoodBase. '
                        'Please fill in your shop\'s details here so we can set '
                        'you up — it takes about 3 minutes:\n$url',
                  ));
                  _toast('Message copied — paste it into WhatsApp');
                },
                icon: const Icon(Icons.chat_bubble_outline_rounded, size: 15),
                label: const Text('Copy WhatsApp message'),
              ),
              TextButton.icon(
                onPressed: _busy ? null : () => _setLinkActive(off),
                icon: Icon(off ? Icons.play_arrow_rounded : Icons.block_rounded,
                    size: 15),
                label: Text(off ? 'Turn link on' : 'Turn link off'),
              ),
              TextButton.icon(
                onPressed: _busy ? null : () => _issueLink(rotate: true),
                icon: const Icon(Icons.autorenew_rounded, size: 15),
                label: const Text('New link'),
              ),
            ],
          ),
        ],
      ],
    );
  }

  /// The menu the shop sent. Kept ABOVE the answers because it is the thing
  /// the onboarding team opens first — a legible menu photo is most of the
  /// setup work, and everything else is context around it.
  Widget _attachmentsSection(LeadForm? form) {
    final files = _lead.attachments;
    if (files.isEmpty) {
      // Only worth a placeholder once they've actually sent the form —
      // otherwise it's noise on a lead that hasn't started.
      if (!_lead.submitted) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SectionLabel('Menu & files'),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: AppColors.cream100,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Text(
              'They sent the form without attaching a menu. Ask them for a photo '
              'of the menu board — the link stays open, so they can add it and '
              'send again.',
              style: TextStyle(
                  fontSize: 12.5, color: AppColors.charcoal500, height: 1.45),
            ),
          ),
        ],
      );
    }

    // Group by question so multiple FILE questions stay distinguishable.
    final labelFor = <String, String>{
      for (final f in form?.fields ?? const <LeadFormField>[]) f.id: f.label,
    };
    final byField = <String, List<LeadAttachment>>{};
    for (final a in files) {
      byField.putIfAbsent(a.fieldId, () => []).add(a);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionLabel(
          'Menu & files',
          trailing: Text(
            '${files.length} file${files.length == 1 ? '' : 's'}',
            style: const TextStyle(fontSize: 11, color: AppColors.charcoal400),
          ),
        ),
        const SizedBox(height: 8),
        for (final entry in byField.entries) ...[
          if (byField.length > 1)
            Padding(
              padding: const EdgeInsets.only(bottom: 5, top: 2),
              child: Text(
                labelFor[entry.key] ?? entry.key,
                style: const TextStyle(fontSize: 11.5, color: AppColors.charcoal500),
              ),
            ),
          for (final a in entry.value)
            Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: _AttachmentTile(attachment: a, onOpenFailed: _toast),
            ),
        ],
      ],
    );
  }

  Widget _answersSection(LeadForm? form) {
    final answers = _lead.answers ?? const <String, dynamic>{};
    if (answers.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SectionLabel('Their answers'),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.cream100,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              _lead.openedAt == null
                  ? 'Nothing yet — the shop has not opened the link. Send it to '
                      'them and it lands here the moment they submit.'
                  : 'The shop opened the link but has not sent the form yet. A '
                      'nudge on WhatsApp usually does it.',
              style: const TextStyle(
                  fontSize: 12.5, color: AppColors.charcoal500, height: 1.45),
            ),
          ),
        ],
      );
    }

    // Render in form order, then anything left over (a field that has since
    // been deleted from the form) so no answer is ever silently lost.
    final rendered = <String>{};
    final sections = <Widget>[];
    if (form != null) {
      for (final section in form.sections) {
        final rows = <Widget>[];
        for (final f in section.fields) {
          final v = formatAnswer(f, answers[f.id]);
          if (v == null) continue;
          rendered.add(f.id);
          rows.add(_answerRow(f.label, v, mapped: f.mapsTo != null));
        }
        if (rows.isEmpty) continue;
        sections
          ..add(Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 6),
            child: Text(
              section.title.toUpperCase(),
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.6,
                color: AppColors.brand600,
              ),
            ),
          ))
          ..addAll(rows);
      }
    }
    final leftovers = answers.entries.where((e) => !rendered.contains(e.key)).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionLabel(
          'Their answers',
          trailing: _lead.submittedAt == null
              ? null
              : Text(
                  'sent ${Formatters.smartDate(_lead.submittedAt!)}',
                  style: const TextStyle(fontSize: 11, color: AppColors.charcoal400),
                ),
        ),
        ...sections,
        if (leftovers.isNotEmpty) ...[
          const Padding(
            padding: EdgeInsets.only(top: 10, bottom: 6),
            child: Text(
              'OTHER ANSWERS',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.6,
                color: AppColors.charcoal400,
              ),
            ),
          ),
          for (final e in leftovers)
            _answerRow(e.key, _plainValue(e.value), mapped: false),
        ],
      ],
    );
  }

  Widget _answerRow(String label, String value, {required bool mapped}) => Padding(
        padding: const EdgeInsets.only(bottom: 9),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 150,
              child: Row(
                children: [
                  if (mapped)
                    const Padding(
                      padding: EdgeInsets.only(right: 4, top: 1),
                      child: Tooltip(
                        message: 'Used to create the store',
                        child: Icon(Icons.storefront_rounded,
                            size: 12, color: AppColors.brand500),
                      ),
                    ),
                  Expanded(
                    child: Text(
                      label,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.charcoal500, height: 1.35),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SelectableText(
                value,
                style: const TextStyle(
                    fontSize: 13.5, fontWeight: FontWeight.w600, height: 1.35),
              ),
            ),
          ],
        ),
      );

  /// The one field on this sheet the applicant can read.
  Widget _updateSection() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SectionLabel('Update for the shop'),
          const SizedBox(height: 4),
          const Text(
            'Shown on their application link, under the status. Keep it '
            'customer-safe — they will read it word for word.',
            style: TextStyle(fontSize: 12, color: AppColors.charcoal500, height: 1.4),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _publicNote,
            maxLines: 2,
            maxLength: 600,
            enabled: !_busy,
            decoration: const InputDecoration(
              hintText: 'e.g. We tried calling on Tuesday — send us your menu '
                  'photos and we will finish your setup.',
              isDense: true,
              counterText: '',
            ),
          ),
        ],
      );

  Widget _notesSection() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _SectionLabel('Internal notes'),
          const SizedBox(height: 4),
          const Text(
            'Only platform staff see this.',
            style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _notes,
            maxLines: 3,
            maxLength: 2000,
            enabled: !_busy,
            decoration: const InputDecoration(
              hintText: 'What was agreed, what is blocking, who is chasing it…',
              isDense: true,
              counterText: '',
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: _busy ? null : _saveNotes,
              icon: const Icon(Icons.save_outlined, size: 16),
              label: const Text('Save notes'),
            ),
          ),
        ],
      );

  Widget _bottomBar(LeadForm? form) {
    final converted = _lead.isConverted;
    final closed = _lead.status == 'CLOSED' || _lead.status == 'DISMISSED';
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.cream200)),
      ),
      child: Row(
        children: [
          if (!converted)
            PopupMenuButton<String>(
              enabled: !_busy,
              tooltip: 'Change status',
              onSelected: _setStatus,
              itemBuilder: (_) => [
                if (_lead.status != 'CONTACTED')
                  const PopupMenuItem(value: 'CONTACTED', child: Text('Mark contacted')),
                if (_lead.status != 'NEW')
                  const PopupMenuItem(value: 'NEW', child: Text('Move back to new')),
                if (!closed)
                  const PopupMenuItem(value: 'CLOSED', child: Text('Close lead')),
              ],
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Status', style: TextStyle(fontWeight: FontWeight.w600)),
                    Icon(Icons.arrow_drop_down_rounded, size: 20),
                  ],
                ),
              ),
            ),
          const Spacer(),
          if (converted)
            const Row(
              children: [
                Icon(Icons.check_circle_rounded, size: 18, color: AppColors.success),
                SizedBox(width: 6),
                Text('Store created',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
              ],
            )
          else
            FilledButton.icon(
              onPressed: _busy ? null : () => _convert(form),
              icon: const Icon(Icons.add_business_rounded, size: 18),
              label: const Text('Create the store'),
            ),
        ],
      ),
    );
  }
}

/// One attached file: an image gets a thumbnail (you can read a menu board
/// straight off it), anything else gets its type icon. Tapping opens it.
class _AttachmentTile extends StatelessWidget {
  const _AttachmentTile({required this.attachment, required this.onOpenFailed});

  final LeadAttachment attachment;
  final ValueChanged<String> onOpenFailed;

  Future<void> _open() async {
    final uri = Uri.tryParse(attachment.url);
    if (uri == null) {
      onOpenFailed("That file's link is broken.");
      return;
    }
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok) onOpenFailed("Couldn't open that file.");
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.cream100,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _open,
        child: Padding(
          padding: const EdgeInsets.all(9),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 46,
                  height: 46,
                  child: attachment.isImage
                      ? Image.network(
                          attachment.url,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => _iconBox(),
                        )
                      : _iconBox(),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      attachment.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 13.5, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        attachment.readableSize,
                        if (attachment.uploadedAt != null)
                          Formatters.smartDate(attachment.uploadedAt!),
                      ].join(' · '),
                      style: const TextStyle(
                          fontSize: 11.5, color: AppColors.charcoal400),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.open_in_new_rounded,
                  size: 16, color: AppColors.charcoal400),
              const SizedBox(width: 4),
            ],
          ),
        ),
      ),
    );
  }

  Widget _iconBox() => Container(
        color: AppColors.cream200,
        child: Icon(attachmentIcon(attachment), size: 21, color: AppColors.charcoal500),
      );
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text, {this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          text.toUpperCase(),
          style: const TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.6,
            color: AppColors.charcoal500,
          ),
        ),
        const SizedBox(width: 10),
        const Expanded(child: Divider(height: 1, color: AppColors.cream200)),
        if (trailing != null) ...[const SizedBox(width: 10), trailing!],
      ],
    );
  }
}

/// Colour for a lead's status chip. Shared by the list and this sheet.
StatusTone leadStatusTone(String status) => switch (status) {
      'NEW' => StatusTone.info,
      'CONTACTED' => StatusTone.warning,
      'CONVERTED' => StatusTone.success,
      _ => StatusTone.neutral,
    };

String _plainValue(dynamic v) {
  if (v is List) return v.map((e) => e.toString()).join(', ');
  if (v is bool) return v ? 'Yes' : 'No';
  return v?.toString() ?? '';
}

/// Pull the store-creation values out of a lead, preferring its submitted
/// answers and falling back to the four fields the landing popup collects.
Map<String, String> mappedAnswersFor(LeadForm? form, SignupLead lead) =>
    _mappedAnswers(form, lead);

Map<String, String> _mappedAnswers(LeadForm? form, SignupLead lead) {
  final out = <String, String>{};
  final answers = lead.answers;
  if (form != null && answers != null) {
    for (final f in form.fields) {
      if (f.mapsTo == null) continue;
      final v = answers[f.id];
      if (v == null) continue;
      final s = v.toString().trim();
      if (s.isEmpty) continue;
      out[f.mapsTo!] = s;
    }
  }
  out.putIfAbsent('storeName', () => lead.company);
  out.putIfAbsent('ownerName', () => lead.name);
  if ((lead.email ?? '').isNotEmpty) out.putIfAbsent('ownerEmail', () => lead.email!);
  if (lead.phone.isNotEmpty) out.putIfAbsent('ownerPhone', () => lead.phone);
  out.removeWhere((_, v) => v.trim().isEmpty);
  return out;
}
