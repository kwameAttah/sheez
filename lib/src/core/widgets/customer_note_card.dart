import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// The note a customer left with an order — the storefront's "Add a note for
/// the kitchen", or the Notes box on a staff-created delivery order.
///
/// One widget rather than three copies, because the same instruction has to
/// read the same wherever staff meet it: the POS Online Orders settle sheet,
/// Delivery → Orders, and the sale it becomes on the Sales page. It is the only
/// free text a customer can send the shop — where the protein, the spice level
/// and "no onions" arrive — so it is coloured as a warning rather than set as
/// quiet grey body text.
///
/// [SelectableText] because the usual next step is copying it into a message to
/// the kitchen or the rider.
class CustomerNoteCard extends StatelessWidget {
  const CustomerNoteCard({super.key, required this.note, this.label = 'Customer note'});

  final String note;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.sticky_note_2_outlined,
            size: 18,
            color: AppColors.warning,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                    color: AppColors.charcoal500,
                  ),
                ),
                const SizedBox(height: 2),
                SelectableText(
                  note,
                  style: const TextStyle(
                    fontSize: 13.5,
                    height: 1.3,
                    color: AppColors.charcoal800,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
