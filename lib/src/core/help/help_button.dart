import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_typography.dart';
import 'page_guides.dart';

/// Overlays a small "?" help button on the top-right of the routed page when a
/// [PageGuide] exists for [location]. Mounted ONCE in the app shell so it works
/// across phone / tablet / desktop. Tapping opens a readable guide sheet.
class GuideOverlay extends StatelessWidget {
  const GuideOverlay({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final guide = guideFor(location);
    if (guide == null) return child;
    return Stack(
      children: [
        Positioned.fill(child: child),
        Positioned(
          top: 10,
          right: 14,
          child: _HelpDot(
            onTap: () => showPageGuide(context, guide),
          ),
        ),
      ],
    );
  }
}

class _HelpDot extends StatelessWidget {
  const _HelpDot({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'How this page works',
      child: Material(
        color: Colors.white.withValues(alpha: 0.92),
        shape: const CircleBorder(
          side: BorderSide(color: AppColors.cream400, width: 1.2),
        ),
        elevation: 1.5,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: const SizedBox(
            width: 34,
            height: 34,
            child: Icon(Icons.question_mark_rounded,
                size: 18, color: AppColors.brand600),
          ),
        ),
      ),
    );
  }
}

/// Opens the guide for a page as a scrollable bottom sheet.
Future<void> showPageGuide(BuildContext context, PageGuide guide) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      minChildSize: 0.45,
      maxChildSize: 0.92,
      builder: (context, scroll) => _GuideSheet(guide: guide, scroll: scroll),
    ),
  );
}

class _GuideSheet extends StatelessWidget {
  const _GuideSheet({required this.guide, required this.scroll});
  final PageGuide guide;
  final ScrollController scroll;

  @override
  Widget build(BuildContext context) {
    return ListView(
      controller: scroll,
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 32),
      children: [
        Center(
          child: Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.cream400,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            const Icon(Icons.lightbulb_outline_rounded,
                color: AppColors.brand600, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text(guide.title,
                  style: AppTypography.display(size: 22)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          guide.intro,
          style: const TextStyle(
              fontSize: 15.5, height: 1.5, color: AppColors.charcoal600),
        ),
        if (guide.steps.isNotEmpty) ...[
          const SizedBox(height: 22),
          const Text('How to use this page',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.charcoal500,
                  letterSpacing: 0.3)),
          const SizedBox(height: 12),
          for (var i = 0; i < guide.steps.length; i++)
            _StepRow(number: i + 1, step: guide.steps[i]),
        ],
        if (guide.tips.isNotEmpty) ...[
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.cream100,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.cream200),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Tips',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: AppColors.charcoal600)),
                const SizedBox(height: 8),
                for (final tip in guide.tips)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(top: 2, right: 8),
                          child: Icon(Icons.check_circle_outline_rounded,
                              size: 16, color: AppColors.sage600),
                        ),
                        Expanded(
                          child: Text(tip,
                              style: const TextStyle(
                                  fontSize: 14,
                                  height: 1.4,
                                  color: AppColors.charcoal600)),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({required this.number, required this.step});
  final int number;
  final GuideStep step;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: AppColors.brand50,
              shape: BoxShape.circle,
            ),
            child: Text('$number',
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.brand600)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(step.title,
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w700)),
                const SizedBox(height: 3),
                Text(step.body,
                    style: const TextStyle(
                        fontSize: 14.5,
                        height: 1.45,
                        color: AppColors.charcoal600)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
