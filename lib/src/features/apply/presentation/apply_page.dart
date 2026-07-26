import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../data/apply_repository.dart';
import '../data/lead_form_models.dart';
import 'application_field_input.dart';

const double _kMaxContent = 720;

/// The public store-application page at `/apply/:token` — the link we send a
/// shop so they can fill in everything we need to open their store, and then
/// come back to the same link to see how it is going.
///
/// No auth: the unguessable token addresses exactly one application. The page
/// is deliberately one column, goFoodBase-branded and readable on a phone —
/// most people open it from a WhatsApp message on a mid-range Android.
class ApplyPage extends ConsumerWidget {
  const ApplyPage({super.key, required this.token});

  final String token;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final app = ref.watch(applicationProvider(token));
    return Scaffold(
      backgroundColor: AppColors.cream100,
      body: SafeArea(
        child: Column(
          children: [
            const _BrandBar(),
            Expanded(
              child: app.when(
                loading: () => const Center(
                  child: SizedBox(
                    width: 26,
                    height: 26,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                ),
                error: (err, _) => _LinkProblem(
                  message: err is ApiException
                      ? err.message
                      : "We couldn't open this application right now. Check your "
                          'connection and try again.',
                  onRetry: () => ref.invalidate(applicationProvider(token)),
                ),
                data: (view) => _ApplyBody(token: token, view: view),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Slim branded header. "Sign in" is here because a good share of people who
/// open the link are existing owners looking for the app.
class _BrandBar extends StatelessWidget {
  const _BrandBar();

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.cream50,
        border: Border(bottom: BorderSide(color: Colors.black.withValues(alpha: 0.05))),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _kMaxContent),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Image.asset('assets/go-foodbase-logo.png', height: 28, fit: BoxFit.contain),
                TextButton(
                  onPressed: () => context.go('/login'),
                  child: const Text(
                    'Sign in',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.charcoal600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ApplyBody extends ConsumerStatefulWidget {
  const _ApplyBody({required this.token, required this.view});

  final String token;
  final ApplicationView view;

  @override
  ConsumerState<_ApplyBody> createState() => _ApplyBodyState();
}

class _ApplyBodyState extends ConsumerState<_ApplyBody> {
  late final Map<String, dynamic> _answers =
      Map<String, dynamic>.from(widget.view.answers);
  final Map<String, TextEditingController> _controllers = {};
  final Map<String, String> _errors = {};
  final _scrollController = ScrollController();

  bool _submitting = false;
  String? _submitError;

  /// Uploaded files, kept locally so the list updates the instant one lands
  /// instead of waiting on a refetch.
  late final List<LeadAttachment> _attachments = [...widget.view.attachments];

  /// Which FILE question is mid-upload (only one at a time — these are phone
  /// photos on Ghanaian mobile data, and parallel uploads just make each slower).
  String? _uploadingFieldId;

  /// Set on a successful send — the page flips to the thank-you view rather
  /// than silently re-rendering the same form.
  String? _successMessage;

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    _scrollController.dispose();
    super.dispose();
  }

  TextEditingController _controllerFor(LeadFormField f) => _controllers.putIfAbsent(
        f.id,
        () => TextEditingController(text: (_answers[f.id] ?? '').toString()),
      );

  bool get _readOnly => !widget.view.editable;

  /// Client-side mirror of the server's rules — the server re-validates, this
  /// just saves a round trip and points at the offending field.
  bool _validate() {
    final errors = <String, String>{};
    for (final f in widget.view.form.fields) {
      if (!f.required) continue;
      final v = _answers[f.id];
      // A required tickbox must actually be ticked (mirrors the server).
      if (f.type == 'CHECKBOX') {
        if (v != true) errors[f.id] = 'Please tick this to continue';
        continue;
      }
      // A required attachment is satisfied by a real upload, not by an answer.
      if (f.isFile) {
        if (_attachmentsFor(f.id).isEmpty) errors[f.id] = 'Please attach a file';
        continue;
      }
      final empty = v == null ||
          (v is String && v.trim().isEmpty) ||
          (v is List && v.isEmpty);
      if (empty) {
        errors[f.id] = f.type == 'SELECT' || f.type == 'MULTISELECT'
            ? 'Please choose an option'
            : 'Please fill this in';
        continue;
      }
      if (f.type == 'EMAIL' &&
          !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(v.toString().trim())) {
        errors[f.id] = 'That does not look like an email address';
      }
    }
    setState(() => _errors
      ..clear()
      ..addAll(errors));
    if (errors.isNotEmpty) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOut,
      );
    }
    return errors.isEmpty;
  }

  /// Pick and upload files for one FILE question. `withData` is required on
  /// web (there is no path to read from) and is what we post either way.
  Future<void> _pickFiles(LeadFormField field) async {
    FilePickerResult? picked;
    try {
      picked = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        withData: true,
        type: FileType.any,
      );
    } catch (_) {
      if (mounted) {
        setState(() =>
            _submitError = "Couldn't open your files. You can send them to us on WhatsApp instead.");
      }
      return;
    }
    if (picked == null || picked.files.isEmpty) return;

    setState(() {
      _uploadingFieldId = field.id;
      _submitError = null;
      _errors.remove(field.id);
    });

    final repo = ref.read(applyRepositoryProvider);
    for (final f in picked.files) {
      final bytes = f.bytes;
      if (bytes == null) continue;
      try {
        final saved = await repo.uploadAttachment(
          widget.token,
          fieldId: field.id,
          bytes: bytes,
          filename: f.name,
          // file_picker doesn't give a MIME type on every platform; the server
          // sniffs and gates on the real one either way.
          mimeType: _mimeFor(f.extension),
        );
        if (!mounted) return;
        setState(() => _attachments.add(saved));
      } on ApiException catch (e) {
        if (!mounted) return;
        // Report which file failed — "that file is larger than 15MB" is
        // useless when four were selected.
        setState(() => _submitError = '${f.name}: ${e.message}');
      } catch (_) {
        if (!mounted) return;
        setState(() => _submitError = "Couldn't upload ${f.name}. Please try again.");
      }
    }

    if (mounted) setState(() => _uploadingFieldId = null);
  }

  Future<void> _removeAttachment(LeadAttachment a) async {
    final previous = [..._attachments];
    setState(() => _attachments.removeWhere((x) => x.id == a.id));
    try {
      await ref.read(applyRepositoryProvider).removeAttachment(widget.token, a.id);
    } catch (_) {
      // Put it back rather than leaving the page claiming it is gone.
      if (mounted) {
        setState(() {
          _attachments
            ..clear()
            ..addAll(previous);
          _submitError = "Couldn't remove ${a.name}. Please try again.";
        });
      }
    }
  }

  List<LeadAttachment> _attachmentsFor(String fieldId) =>
      _attachments.where((a) => a.fieldId == fieldId).toList();

  /// file_picker reports an extension but not always a MIME type.
  static String? _mimeFor(String? ext) {
    switch ((ext ?? '').toLowerCase()) {
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      case 'gif':
        return 'image/gif';
      case 'heic':
        return 'image/heic';
      case 'pdf':
        return 'application/pdf';
      case 'doc':
        return 'application/msword';
      case 'docx':
        return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case 'xls':
        return 'application/vnd.ms-excel';
      case 'xlsx':
        return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      case 'csv':
        return 'text/csv';
      case 'txt':
        return 'text/plain';
      default:
        return null;
    }
  }

  Future<void> _submit() async {
    if (!_validate()) {
      setState(() => _submitError =
          'Some answers are missing — the highlighted questions need filling in.');
      return;
    }
    setState(() {
      _submitting = true;
      _submitError = null;
    });
    try {
      final result =
          await ref.read(applyRepositoryProvider).submit(widget.token, _answers);
      ref.invalidate(applicationProvider(widget.token));
      if (mounted) {
        setState(() => _successMessage = result.successMessage);
        _scrollController.animateTo(0,
            duration: const Duration(milliseconds: 260), curve: Curves.easeOut);
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _submitError = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _submitError =
            "We couldn't send that. Check your connection and try again.");
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    final justSent = _successMessage != null;

    return Scrollbar(
      controller: _scrollController,
      child: SingleChildScrollView(
        controller: _scrollController,
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 48),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _kMaxContent),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (justSent) ...[
                  _SentCard(message: _successMessage!),
                  const SizedBox(height: 14),
                ],
                // Progress is only honest once they have actually sent something.
                if (view.submitted || justSent || view.status.closed) ...[
                  _StatusCard(status: view.status, justSent: justSent),
                  const SizedBox(height: 14),
                ],
                if (justSent || (view.submitted && _readOnly))
                  _SummaryCard(
                    form: view.form,
                    answers: _answers,
                    attachments: _attachments,
                  )
                else
                  _formCard(view),
                const SizedBox(height: 16),
                _KeepLinkCard(submitted: view.submitted || justSent),
                const SizedBox(height: 22),
                const _Footer(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _formCard(ApplicationView view) {
    final form = view.form;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            form.title,
            style: AppTypography.display(size: 26, color: AppColors.charcoal950, height: 1.2),
          ),
          if (form.intro.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              form.intro,
              style: const TextStyle(
                  fontSize: 14.5, color: AppColors.charcoal600, height: 1.55),
            ),
          ],
          if (view.submitted && !_readOnly) ...[
            const SizedBox(height: 14),
            _Notice(
              icon: Icons.edit_note_rounded,
              tone: AppColors.brand500,
              text: 'You already sent this. Change anything below and send it '
                  'again — we will use your latest answers.',
            ),
          ],
          const SizedBox(height: 22),
          for (final section in form.sections) ...[
            _SectionHeader(title: section.title),
            const SizedBox(height: 14),
            for (final f in section.fields)
              Padding(
                padding: const EdgeInsets.only(bottom: 18),
                child: ApplicationFieldInput(
                  field: f,
                  value: _answers[f.id],
                  controller: _needsController(f) ? _controllerFor(f) : null,
                  enabled: !_readOnly && !_submitting,
                  errorText: _errors[f.id],
                  attachments: f.isFile ? _attachmentsFor(f.id) : const [],
                  uploading: _uploadingFieldId == f.id,
                  onPickFiles: f.isFile ? () => _pickFiles(f) : null,
                  onRemoveAttachment: f.isFile ? _removeAttachment : null,
                  onChanged: (v) => setState(() {
                    _answers[f.id] = v;
                    _errors.remove(f.id);
                  }),
                ),
              ),
            const SizedBox(height: 6),
          ],
          if (_submitError != null) ...[
            _Notice(
              icon: Icons.error_outline_rounded,
              tone: AppColors.danger,
              text: _submitError!,
            ),
            const SizedBox(height: 14),
          ],
          SizedBox(
            height: 52,
            width: double.infinity,
            child: FilledButton(
              onPressed: _submitting || _readOnly ? null : _submit,
              child: _submitting
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white),
                    )
                  : Text(view.submitted ? 'Send updated details' : 'Send my details'),
            ),
          ),
          const SizedBox(height: 10),
          const SizedBox(
            width: double.infinity,
            child: Text(
              'We only use these details to set up and support your shop.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: AppColors.charcoal400),
            ),
          ),
        ],
      ),
    );
  }

  static bool _needsController(LeadFormField f) =>
      f.type == 'TEXT' ||
      f.type == 'TEXTAREA' ||
      f.type == 'EMAIL' ||
      f.type == 'PHONE' ||
      f.type == 'NUMBER';
}

// ---------------------------------------------------------------------------
// Pieces
// ---------------------------------------------------------------------------

class _Card extends StatelessWidget {
  const _Card({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: AppColors.cream50,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.cream300.withValues(alpha: 0.7)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: child,
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          title.toUpperCase(),
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.9,
            color: AppColors.brand600,
          ),
        ),
        const SizedBox(width: 10),
        const Expanded(child: Divider(height: 1, color: AppColors.cream300)),
      ],
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.tone, required this.text});

  final IconData icon;
  final Color tone;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 17, color: tone),
          const SizedBox(width: 9),
          Expanded(
            child: Text(text,
                style: TextStyle(fontSize: 13, color: tone, height: 1.45)),
          ),
        ],
      ),
    );
  }
}

/// The big thank-you shown immediately after a successful send.
class _SentCard extends StatelessWidget {
  const _SentCard({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return _Card(
      child: Column(
        children: [
          Container(
            width: 58,
            height: 58,
            decoration: const BoxDecoration(color: AppColors.sage100, shape: BoxShape.circle),
            child: const Icon(Icons.check_rounded, color: AppColors.sage600, size: 30),
          ),
          const SizedBox(height: 16),
          Text(
            'Got it — thank you!',
            style: AppTypography.display(size: 24, color: AppColors.charcoal950),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(
                fontSize: 14.5, color: AppColors.charcoal600, height: 1.55),
          ),
        ],
      ),
    );
  }
}

/// Where the application stands + the four milestones. This is what makes the
/// link worth keeping: staff move the lead along in the console and the shop
/// sees it here without anyone having to send an update.
class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.status, required this.justSent});

  final LeadPublicStatus status;
  final bool justSent;

  Color get _tone => switch (status.stage) {
        'APPROVED' => AppColors.sage500,
        'CLOSED' => AppColors.charcoal400,
        'IN_REVIEW' => AppColors.warning,
        _ => AppColors.brand500,
      };

  @override
  Widget build(BuildContext context) {
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: _tone.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(30),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(color: _tone, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 7),
                    Text(
                      status.label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: _tone,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            status.message,
            style: const TextStyle(
                fontSize: 14, color: AppColors.charcoal600, height: 1.55),
          ),
          if (status.publicNote != null && status.publicNote!.trim().isNotEmpty) ...[
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(13),
              decoration: BoxDecoration(
                color: AppColors.cream200.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(12),
                border: const Border(
                    left: BorderSide(color: AppColors.brand400, width: 3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'A NOTE FROM OUR TEAM',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.7,
                      color: AppColors.charcoal400,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    status.publicNote!,
                    style: const TextStyle(
                        fontSize: 13.5, color: AppColors.charcoal700, height: 1.5),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 18),
          for (var i = 0; i < status.steps.length; i++)
            _StepRow(
              step: status.steps[i],
              isLast: i == status.steps.length - 1,
              tone: _tone,
            ),
        ],
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({required this.step, required this.isLast, required this.tone});

  final LeadStatusStep step;
  final bool isLast;
  final Color tone;

  @override
  Widget build(BuildContext context) {
    final done = step.done;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: done ? tone : Colors.transparent,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: done ? tone : AppColors.cream400,
                    width: 1.6,
                  ),
                ),
                child: done
                    ? const Icon(Icons.check_rounded, size: 13, color: Colors.white)
                    : null,
              ),
              if (!isLast)
                Expanded(
                  child: Container(
                    width: 1.6,
                    margin: const EdgeInsets.symmetric(vertical: 2),
                    color: done ? tone.withValues(alpha: 0.35) : AppColors.cream300,
                  ),
                ),
            ],
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 0 : 16, top: 1),
              child: Text(
                step.title,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: done ? FontWeight.w600 : FontWeight.w500,
                  color: done ? AppColors.charcoal900 : AppColors.charcoal400,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Read-only recap of what was sent (after submitting, or once the store is
/// created and the form locks).
class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.form,
    required this.answers,
    required this.attachments,
  });

  final LeadForm form;
  final Map<String, dynamic> answers;
  final List<LeadAttachment> attachments;

  List<LeadAttachment> _filesFor(String fieldId) =>
      attachments.where((a) => a.fieldId == fieldId).toList();

  /// A field is worth showing if it has an answer or an attachment.
  bool _hasContent(LeadFormField f) => f.isFile
      ? _filesFor(f.id).isNotEmpty
      : formatAnswer(f, answers[f.id]) != null;

  @override
  Widget build(BuildContext context) {
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'What you sent us',
            style: AppTypography.display(size: 20, color: AppColors.charcoal950),
          ),
          const SizedBox(height: 16),
          for (final section in form.sections) ...[
            if (section.fields.any(_hasContent)) ...[
              _SectionHeader(title: section.title),
              const SizedBox(height: 10),
              for (final f in section.fields)
                if (_hasContent(f))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          f.label,
                          style: const TextStyle(
                              fontSize: 12, color: AppColors.charcoal400),
                        ),
                        const SizedBox(height: 2),
                        if (f.isFile)
                          for (final a in _filesFor(f.id))
                            Padding(
                              padding: const EdgeInsets.only(top: 3),
                              child: Row(
                                children: [
                                  Icon(attachmentIcon(a),
                                      size: 15, color: AppColors.sage500),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      a.name,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 14, fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    a.readableSize,
                                    style: const TextStyle(
                                        fontSize: 11.5, color: AppColors.charcoal400),
                                  ),
                                ],
                              ),
                            )
                        else
                          Text(
                            formatAnswer(f, answers[f.id])!,
                            style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                                height: 1.4),
                          ),
                      ],
                    ),
                  ),
              const SizedBox(height: 8),
            ],
          ],
        ],
      ),
    );
  }
}

/// The link is the applicant's only way back. Say so, and make it one tap to
/// keep — most people are reading this inside a WhatsApp browser.
class _KeepLinkCard extends StatelessWidget {
  const _KeepLinkCard({required this.submitted});

  final bool submitted;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: AppColors.cream200.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          const Icon(Icons.bookmark_outline_rounded, size: 19, color: AppColors.charcoal500),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              submitted
                  ? 'Keep this link — come back any time to check progress or '
                      'update your answers.'
                  : 'Keep this link — you can close the page and come back to '
                      'finish later.',
              style: const TextStyle(
                  fontSize: 13, color: AppColors.charcoal600, height: 1.45),
            ),
          ),
          const SizedBox(width: 8),
          TextButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: Uri.base.toString()));
              ScaffoldMessenger.of(context)
                ..clearSnackBars()
                ..showSnackBar(const SnackBar(content: Text('Link copied')));
            },
            icon: const Icon(Icons.copy_rounded, size: 15),
            label: const Text('Copy'),
          ),
        ],
      ),
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          'goFoodBase',
          style: AppTypography.display(size: 16, color: AppColors.charcoal400),
        ),
        const SizedBox(height: 4),
        const Text(
          'Point of sale, inventory and online ordering for food businesses.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: AppColors.charcoal400),
        ),
      ],
    );
  }
}

/// A dead, revoked or mistyped link. Says what to do next instead of dumping
/// an error code on someone who has never seen our product.
class _LinkProblem extends StatelessWidget {
  const _LinkProblem({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: _Card(
            child: Column(
              children: [
                Container(
                  width: 54,
                  height: 54,
                  decoration: BoxDecoration(
                    color: AppColors.cream200,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.link_off_rounded,
                      color: AppColors.charcoal500, size: 26),
                ),
                const SizedBox(height: 16),
                Text(
                  "This link isn't working",
                  style: AppTypography.display(size: 21, color: AppColors.charcoal950),
                ),
                const SizedBox(height: 8),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 14, color: AppColors.charcoal600, height: 1.55),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Ask whoever sent it to you for a fresh link.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13.5, color: AppColors.charcoal500),
                ),
                const SizedBox(height: 20),
                OutlinedButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded, size: 17),
                  label: const Text('Try again'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
