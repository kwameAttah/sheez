import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';

import '../theme/app_colors.dart';

/// Required "I agree to the Terms & Refund Policy" consent row shown at
/// storefront checkout (public store + link-only pre-order) when the tenant has
/// terms enabled. The linked policy name opens the full text via
/// [showTermsPolicySheet]. Shared so both checkouts behave identically.
class TermsConsentRow extends StatelessWidget {
  const TermsConsentRow({
    super.key,
    required this.accepted,
    required this.onChanged,
    required this.onView,
  });

  final bool accepted;
  final ValueChanged<bool> onChanged;

  /// Opens the full policy text (typically a `showTermsPolicySheet` call).
  final VoidCallback onView;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => onChanged(!accepted),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: Checkbox(
                value: accepted,
                activeColor: AppColors.brand600,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                onChanged: (v) => onChanged(v ?? false),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text.rich(
                  TextSpan(
                    style: const TextStyle(
                      fontSize: 13,
                      height: 1.4,
                      color: AppColors.charcoal700,
                    ),
                    children: [
                      const TextSpan(text: 'I agree to the '),
                      TextSpan(
                        text: 'Terms of Service & Refund Policy',
                        style: const TextStyle(
                          color: AppColors.brand600,
                          fontWeight: FontWeight.w600,
                          decoration: TextDecoration.underline,
                        ),
                        recognizer: TapGestureRecognizer()..onTap = onView,
                      ),
                      const TextSpan(text: '.'),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
