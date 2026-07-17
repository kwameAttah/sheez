import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../auth/application/auth_controller.dart';
import '../../media/data/media_repository.dart';
import '../data/system_repository.dart';

/// System console → Receipt: the global subscription-receipt template. Platform
/// staff upload a logo, set the business name + header/footer notes, choose
/// which fields show, and configure the platform email sender that delivers the
/// PDF (customer + an admin copy). Colours are fixed to the hirobase brand — the
/// admin controls content, not colour. A "Send sample" button previews the live
/// template by emailing a sample receipt.
class ReceiptTemplateView extends ConsumerStatefulWidget {
  const ReceiptTemplateView({super.key});

  @override
  ConsumerState<ReceiptTemplateView> createState() => _ReceiptTemplateViewState();
}

class _ReceiptTemplateViewState extends ConsumerState<ReceiptTemplateView> {
  final _fromName = TextEditingController();
  final _fromEmail = TextEditingController();
  final _apiKey = TextEditingController();
  final _adminEmail = TextEditingController();
  final _businessName = TextEditingController();
  final _headerNote = TextEditingController();
  final _footerNote = TextEditingController();
  final _testEmail = TextEditingController();

  String? _logoUrl;
  bool _showLogo = true;
  bool _showStoreName = true;
  bool _showPlan = true;
  bool _showPeriod = true;
  bool _showReference = true;
  bool _showFooter = true;

  bool _seeded = false;
  bool _uploading = false;
  bool _saving = false;
  bool _testing = false;

  @override
  void dispose() {
    _fromName.dispose();
    _fromEmail.dispose();
    _apiKey.dispose();
    _adminEmail.dispose();
    _businessName.dispose();
    _headerNote.dispose();
    _footerNote.dispose();
    _testEmail.dispose();
    super.dispose();
  }

  void _seed(ReceiptTemplate t) {
    if (_seeded) return;
    _seeded = true;
    _fromName.text = t.fromName;
    _fromEmail.text = t.fromEmail ?? '';
    _adminEmail.text = t.adminEmail ?? '';
    _businessName.text = t.businessName;
    _headerNote.text = t.headerNote ?? '';
    _footerNote.text = t.footerNote ?? '';
    _logoUrl = t.logoUrl;
    _showLogo = t.showLogo;
    _showStoreName = t.showStoreName;
    _showPlan = t.showPlan;
    _showPeriod = t.showPeriod;
    _showReference = t.showReference;
    _showFooter = t.showFooter;
    _testEmail.text =
        ref.read(authControllerProvider).valueOrNull?.user?.email ?? '';
  }

  void _snack(String msg, {bool danger = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: danger ? AppColors.danger : null,
    ));
  }

  Future<void> _pickLogo() async {
    try {
      final file = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        imageQuality: 90,
        maxWidth: 1200,
      );
      if (file == null) return;
      setState(() => _uploading = true);
      final bytes = await file.readAsBytes();
      final media = await ref.read(mediaRepositoryProvider).upload(
            bytes,
            file.name,
            mimeType: file.mimeType,
            folder: 'receipt-logos',
            alt: 'Subscription receipt logo',
          );
      if (mounted) setState(() => _logoUrl = media.url);
    } on ApiException catch (e) {
      _snack(e.message, danger: true);
    } catch (_) {
      _snack('Could not upload the logo.', danger: true);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _save() async {
    final fromEmail = _fromEmail.text.trim();
    final adminEmail = _adminEmail.text.trim();
    if (fromEmail.isNotEmpty && !fromEmail.contains('@')) {
      _snack('Enter a valid "From" email.', danger: true);
      return;
    }
    if (adminEmail.isNotEmpty && !adminEmail.contains('@')) {
      _snack('Enter a valid admin email.', danger: true);
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(systemRepositoryProvider).updateReceiptTemplate(
            // Only send the key when the admin typed one (blank = keep existing).
            resendApiKey: _apiKey.text.trim().isEmpty ? null : _apiKey.text.trim(),
            fromEmail: fromEmail,
            fromName: _fromName.text.trim(),
            adminEmail: adminEmail,
            logoUrl: _logoUrl ?? '',
            businessName: _businessName.text.trim(),
            headerNote: _headerNote.text.trim(),
            footerNote: _footerNote.text.trim(),
            showLogo: _showLogo,
            showStoreName: _showStoreName,
            showPlan: _showPlan,
            showPeriod: _showPeriod,
            showReference: _showReference,
            showFooter: _showFooter,
          );
      _apiKey.clear();
      ref.invalidate(receiptTemplateProvider);
      _snack('Receipt template saved.');
    } on ApiException catch (e) {
      _snack(e.message, danger: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _sendTest() async {
    final to = _testEmail.text.trim();
    if (to.isEmpty || !to.contains('@')) {
      _snack('Enter an email to send the sample to.', danger: true);
      return;
    }
    setState(() => _testing = true);
    try {
      final res = await ref.read(systemRepositoryProvider).testReceipt(to);
      _snack(res.message, danger: !res.ok);
    } on ApiException catch (e) {
      _snack(e.message, danger: true);
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final template = ref.watch(receiptTemplateProvider);
    return AsyncValueView<ReceiptTemplate>(
      value: template,
      onRetry: () => ref.invalidate(receiptTemplateProvider),
      data: (t) {
        _seed(t);
        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
          children: [
            _senderCard(t),
            const SizedBox(height: 12),
            _brandingCard(),
            const SizedBox(height: 12),
            _fieldsCard(),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: _saving
                    ? const SizedBox(
                        height: 16,
                        width: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Text('Save template'),
              ),
            ),
            const SizedBox(height: 12),
            _previewCard(t),
          ],
        );
      },
    );
  }

  Widget _senderCard(ReceiptTemplate t) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('Email sender', style: AppTypography.display(size: 16)),
              const Spacer(),
              StatusChip(
                t.canSend ? 'Ready' : 'Not configured',
                tone: t.canSend ? StatusTone.success : StatusTone.neutral,
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'The platform Resend account that delivers every subscription '
            'receipt. The "From" address must be a Resend-verified sender.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 14),
          _field(_fromName, 'From name', hint: 'e.g. hirobase'),
          const SizedBox(height: 12),
          _field(_fromEmail, 'From email',
              hint: 'receipts@hirobase.com',
              keyboardType: TextInputType.emailAddress),
          const SizedBox(height: 12),
          _field(
            _apiKey,
            'Resend API key',
            hint: t.hasResendKey ? 'Saved — leave blank to keep' : 're_…',
            obscure: true,
            mono: true,
          ),
          const SizedBox(height: 12),
          _field(_adminEmail, 'Admin copy email',
              hint: 'copies go here (hirobase inbox)',
              keyboardType: TextInputType.emailAddress),
        ],
      ),
    );
  }

  Widget _brandingCard() {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Branding & content', style: AppTypography.display(size: 16)),
          const SizedBox(height: 4),
          const Text(
            'Logo and wording on the receipt. Colours are fixed to the hirobase '
            'brand.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 14),
          const Text('Logo',
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.charcoal700)),
          const SizedBox(height: 6),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _uploading ? null : _pickLogo,
                icon: _uploading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.image_outlined, size: 18),
                label: Text(_logoUrl == null ? 'Upload logo' : 'Replace'),
              ),
              if (_logoUrl != null) ...[
                const SizedBox(width: 10),
                IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () => setState(() => _logoUrl = null),
                ),
              ],
            ],
          ),
          if (_logoUrl != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.cream100,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Image.network(
                _logoUrl!,
                height: 54,
                fit: BoxFit.contain,
                alignment: Alignment.centerLeft,
                errorBuilder: (_, __, ___) => const Text('Logo preview failed'),
              ),
            ),
          ],
          const SizedBox(height: 14),
          _field(_businessName, 'Business name',
              hint: 'shown when no logo is set'),
          const SizedBox(height: 12),
          _field(_headerNote, 'Header note (optional)',
              hint: 'a tagline under the logo', maxLines: 2),
          const SizedBox(height: 12),
          _field(_footerNote, 'Footer note (optional)',
              hint: 'e.g. Thank you — support@hirobase.com', maxLines: 2),
        ],
      ),
    );
  }

  Widget _fieldsCard() {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Fields to show', style: AppTypography.display(size: 16)),
          const SizedBox(height: 4),
          _toggle('Logo', _showLogo, (v) => setState(() => _showLogo = v)),
          _toggle('Store name', _showStoreName,
              (v) => setState(() => _showStoreName = v)),
          _toggle('Plan name', _showPlan, (v) => setState(() => _showPlan = v)),
          _toggle('Coverage period', _showPeriod,
              (v) => setState(() => _showPeriod = v)),
          _toggle('Payment reference', _showReference,
              (v) => setState(() => _showReference = v)),
          _toggle('Footer note', _showFooter,
              (v) => setState(() => _showFooter = v)),
        ],
      ),
    );
  }

  Widget _previewCard(ReceiptTemplate t) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Preview', style: AppTypography.display(size: 16)),
          const SizedBox(height: 4),
          const Text(
            'Email a sample receipt PDF (using the SAVED template) so you can '
            'check how it looks. Save first to preview your latest changes.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: _field(_testEmail, 'Send sample to',
                    hint: 'you@example.com',
                    keyboardType: TextInputType.emailAddress),
              ),
              const SizedBox(width: 10),
              OutlinedButton(
                onPressed: (_testing || !t.canSend) ? null : _sendTest,
                child: _testing
                    ? const SizedBox(
                        height: 16,
                        width: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('Send sample'),
              ),
            ],
          ),
          if (!t.canSend) ...[
            const SizedBox(height: 8),
            const Text(
              'Configure the Resend key and From address, then save, to enable '
              'sending.',
              style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
          ],
        ],
      ),
    );
  }

  Widget _toggle(String label, bool value, ValueChanged<bool> onChanged) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      activeThumbColor: AppColors.brand500,
      title: Text(label, style: const TextStyle(fontSize: 14)),
      value: value,
      onChanged: onChanged,
    );
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
    bool obscure = false,
    bool mono = false,
    int maxLines = 1,
    TextInputType? keyboardType,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.charcoal700)),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          obscureText: obscure,
          maxLines: obscure ? 1 : maxLines,
          keyboardType: keyboardType,
          style: mono ? AppTypography.mono(size: 13) : null,
          decoration: InputDecoration(
            isDense: true,
            hintText: hint,
            border:
                OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
      ],
    );
  }
}
