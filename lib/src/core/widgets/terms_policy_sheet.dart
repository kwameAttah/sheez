import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_typography.dart';

/// Full-text viewer for the storefront Terms of Service + Refund Policy.
///
/// Shared by the admin editor (a "Preview" affordance) and both customer
/// checkouts (the storefront and the link-only pre-order page), so the customer
/// reads exactly what the owner sees. Presented as a draggable bottom sheet with
/// its own scroll area — the policy can be long.
Future<void> showTermsPolicySheet(
  BuildContext context, {
  required String text,
  String title = 'Terms of Service & Refund Policy',
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (context) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (context, scrollController) => Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.cream300,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(title, style: AppTypography.display(size: 17)),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  color: AppColors.charcoal500,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: SingleChildScrollView(
              controller: scrollController,
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
              child: SelectableText(
                text,
                style: const TextStyle(
                  fontSize: 13.5,
                  height: 1.55,
                  color: AppColors.charcoal700,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
