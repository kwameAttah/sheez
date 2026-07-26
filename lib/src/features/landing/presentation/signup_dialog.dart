import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/providers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_typography.dart';
import 'landing_data.dart';

/// Opens the "Get Started Free" lead-capture dialog. Mirrors the web client's
/// `SignUpModal` — collects a prospect and posts to the public
/// `POST /api/signup` endpoint (writes a lead to Firestore `sign_up_leads`).
Future<void> showSignupDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    barrierColor: AppColors.charcoal950.withValues(alpha: 0.6),
    builder: (_) => const _SignupDialog(),
  );
}

class _SignupDialog extends ConsumerStatefulWidget {
  const _SignupDialog();

  @override
  ConsumerState<_SignupDialog> createState() => _SignupDialogState();
}

class _SignupDialogState extends ConsumerState<_SignupDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _company = TextEditingController();
  final _phone = TextEditingController();
  String? _type;
  bool _submitting = false;
  bool _submitted = false;
  String? _error;

  /// The application link minted for this prospect. The popup only asks four
  /// questions; the rest of what we need to open their shop lives on
  /// `/apply/{token}`, and handing it over here is what turns a name on a list
  /// into a completed application.
  String? _token;

  @override
  void dispose() {
    _name.dispose();
    _company.dispose();
    _phone.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final token = await ref.read(apiClientProvider).post<String?>(
        '/signup',
        body: {
          'name': _name.text.trim(),
          'company': _company.text.trim(),
          'phone': _phone.text.trim(),
          'businessType': _type,
        },
        parse: (d) => (d as Map<String, dynamic>?)?['token']?.toString(),
      );
      if (mounted) {
        setState(() {
          _token = token;
          _submitted = true;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Something went wrong. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppColors.cream50,
      insetPadding: const EdgeInsets.all(20),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Stack(
          children: [
            SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(28, 28, 28, 24),
              child: _submitted ? _success() : _form(),
            ),
            Positioned(
              top: 10,
              right: 10,
              child: IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, size: 20),
                color: AppColors.charcoal600,
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.charcoal100,
                  minimumSize: const Size(34, 34),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _form() {
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 32),
            child: Text(
              'Get Started Free',
              style: AppTypography.display(size: 24, color: AppColors.charcoal950),
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            "Tell us about your business and we'll set you up.",
            style: TextStyle(color: AppColors.charcoal400, fontSize: 14),
          ),
          const SizedBox(height: 22),
          TextFormField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Full Name'),
            validator: (v) =>
                (v == null || v.trim().isEmpty) ? 'Enter your name' : null,
          ),
          const SizedBox(height: 14),
          TextFormField(
            controller: _company,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Company Name'),
            validator: (v) =>
                (v == null || v.trim().isEmpty) ? 'Enter your company' : null,
          ),
          const SizedBox(height: 14),
          TextFormField(
            controller: _phone,
            keyboardType: TextInputType.phone,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Phone'),
            validator: (v) =>
                (v == null || v.trim().isEmpty) ? 'Enter your phone' : null,
          ),
          const SizedBox(height: 14),
          DropdownButtonFormField<String>(
            initialValue: _type,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Type of Business'),
            hint: const Text('Select your business type'),
            items: [
              for (final t in kBusinessTypes)
                DropdownMenuItem(value: t, child: Text(t)),
            ],
            onChanged: _submitting ? null : (v) => setState(() => _type = v),
            validator: (v) => v == null ? 'Select a business type' : null,
          ),
          if (_error != null) ...[
            const SizedBox(height: 14),
            Text(
              _error!,
              style: const TextStyle(color: AppColors.danger, fontSize: 13),
            ),
          ],
          const SizedBox(height: 20),
          SizedBox(
            height: 50,
            child: ElevatedButton(
              onPressed: _submitting ? null : _submit,
              child: _submitting
                  ? const SizedBox(
                      height: 22,
                      width: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: Colors.white,
                      ),
                    )
                  : const Text('Get Started'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _success() {
    final firstName = _name.text.trim().split(' ').first;
    final company = _company.text.trim();
    final token = _token;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: const BoxDecoration(
              color: AppColors.sage100,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.check_rounded, color: AppColors.sage600, size: 32),
          ),
          const SizedBox(height: 20),
          Text(
            "You're on the list!",
            style: AppTypography.display(size: 24, color: AppColors.charcoal950),
          ),
          const SizedBox(height: 8),
          Text(
            "Thanks${firstName.isEmpty ? '' : ', $firstName'}! We'll reach out shortly "
            "to get ${company.isEmpty ? 'your business' : company} set up on goFoodBase.",
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.charcoal400,
              fontSize: 14,
              height: 1.5,
            ),
          ),
          if (token != null && token.isNotEmpty) ...[
            const SizedBox(height: 22),
            const Divider(color: AppColors.cream300),
            const SizedBox(height: 16),
            const Text(
              'Want to skip the back-and-forth? Fill in the rest of your shop\'s '
              'details now — it takes about 3 minutes, and you can follow your '
              'progress on the same page.',
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: AppColors.charcoal600, fontSize: 13.5, height: 1.5),
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 48,
              child: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).pop();
                  context.go('/apply/$token');
                },
                child: const Text('Complete my details'),
              ),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Maybe later'),
            ),
          ] else ...[
            const SizedBox(height: 28),
            OutlinedButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
          ],
        ],
      ),
    );
  }
}
