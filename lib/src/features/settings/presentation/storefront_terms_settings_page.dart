import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/terms_policy_sheet.dart';
import '../data/storefront_terms.dart';
import '../data/storefront_terms_repository.dart';
import 'settings_shell.dart';

/// Admin editor for the storefront Terms of Service + Refund Policy shown to
/// customers at checkout (both the public `/order` store and the `/p/` pre-order
/// page). Opt-in: off by default, but pre-seeded with a sensible default policy
/// so turning it on is edit-and-save.
class StorefrontTermsSettingsPage extends ConsumerWidget {
  const StorefrontTermsSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final terms = ref.watch(storefrontTermsProvider);
    return Scaffold(
      appBar: settingsAppBar('Terms & refund policy'),
      body: AsyncValueView<StorefrontTerms>(
        value: terms,
        onRetry: () => ref.invalidate(storefrontTermsProvider),
        data: (t) => _Editor(terms: t),
      ),
    );
  }
}

class _Editor extends ConsumerStatefulWidget {
  const _Editor({required this.terms});
  final StorefrontTerms terms;

  @override
  ConsumerState<_Editor> createState() => _EditorState();
}

class _EditorState extends ConsumerState<_Editor> {
  late bool _enabled = widget.terms.enabled;
  late final TextEditingController _text =
      TextEditingController(text: widget.terms.termsText);
  bool _saving = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final text = _text.text.trim();
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('The terms text cannot be empty.'),
          backgroundColor: AppColors.danger,
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(storefrontTermsRepositoryProvider).update({
        'enabled': _enabled,
        'termsText': text,
      });
      ref.invalidate(storefrontTermsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Terms & refund policy saved')),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message), backgroundColor: AppColors.danger),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
          children: [
            // ── Enable toggle ──────────────────────────────────────────────
            AppCard(
              child: Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Require acceptance at checkout',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'When on, customers must tick "I agree" before they can '
                          'pay or place an order — on every storefront.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: AppColors.charcoal500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    value: _enabled,
                    activeThumbColor: AppColors.brand500,
                    onChanged: (v) => setState(() => _enabled = v),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            // ── Policy text ────────────────────────────────────────────────
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Text('Policy text',
                      style: AppTypography.display(size: 18)),
                ),
                TextButton.icon(
                  onPressed: () => showTermsPolicySheet(
                    context,
                    text: _text.text.trim().isEmpty
                        ? 'Nothing to preview yet.'
                        : _text.text,
                  ),
                  icon: const Icon(Icons.visibility_rounded, size: 18),
                  label: const Text('Preview'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              'This is what customers read and agree to. Replace the '
              '{Store Name} / {Store Phone} placeholders with your details.',
              style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            AppCard(
              child: TextField(
                controller: _text,
                minLines: 12,
                maxLines: 30,
                maxLength: 20000,
                keyboardType: TextInputType.multiline,
                textCapitalization: TextCapitalization.sentences,
                style: const TextStyle(fontSize: 13.5, height: 1.5),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  hintText: 'Your Terms of Service & Refund Policy…',
                  counterText: '',
                ),
              ),
            ),
          ],
        ),

        // Save bar.
        Positioned(
          left: 16,
          right: 16,
          bottom: 16,
          child: SizedBox(
            height: 50,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Text('Save changes'),
            ),
          ),
        ),
      ],
    );
  }
}
