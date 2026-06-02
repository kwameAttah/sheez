import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../data/feedback_repository.dart';

class FeedbackPage extends ConsumerWidget {
  const FeedbackPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        body: NestedScrollView(
          headerSliverBuilder: (_, __) => [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Text('Feedback', style: AppTypography.display(size: 26)),
              ),
            ),
            const SliverToBoxAdapter(
              child: TabBar(
                labelColor: AppColors.brand700,
                indicatorColor: AppColors.brand500,
                unselectedLabelColor: AppColors.charcoal500,
                tabs: [Tab(text: 'Forms'), Tab(text: 'Responses')],
              ),
            ),
          ],
          body: const TabBarView(children: [_FormsTab(), _ResponsesTab()]),
        ),
      ),
    );
  }
}

class _FormsTab extends ConsumerWidget {
  const _FormsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final forms = ref.watch(feedbackFormsProvider);
    return AsyncValueView<List<FeedbackForm>>(
      value: forms,
      onRetry: () => ref.invalidate(feedbackFormsProvider),
      isEmpty: (d) => d.isEmpty,
      empty: const EmptyState(
        title: 'No feedback forms',
        message: 'Build feedback forms in the web admin, then toggle them here.',
        icon: Icons.rate_review_outlined,
      ),
      data: (items) => ListView.separated(
        padding: const EdgeInsets.all(20),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (_, i) {
          final f = items[i];
          return AppCard(
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Flexible(
                          child: Text(f.title,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w600)),
                        ),
                        const SizedBox(width: 8),
                        StatusChip(f.isActive ? 'Active' : f.status,
                            tone: f.isActive
                                ? StatusTone.success
                                : StatusTone.neutral),
                      ]),
                      const SizedBox(height: 3),
                      Text(
                        '${f.questionCount} questions · ${f.submissionCount} responses',
                        style: const TextStyle(
                            fontSize: 12, color: AppColors.charcoal500),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: f.isActive,
                  activeThumbColor: AppColors.brand500,
                  onChanged: (v) => _toggle(context, ref, f, v),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _toggle(
      BuildContext context, WidgetRef ref, FeedbackForm f, bool active) async {
    try {
      final repo = ref.read(feedbackRepositoryProvider);
      if (active) {
        await repo.activate(f.id);
      } else {
        await repo.deactivate(f.id);
      }
      ref.invalidate(feedbackFormsProvider);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

class _ResponsesTab extends ConsumerWidget {
  const _ResponsesTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final subs = ref.watch(feedbackSubmissionsProvider);
    return AsyncValueView<Paginated<FeedbackSubmission>>(
      value: subs,
      onRetry: () => ref.invalidate(feedbackSubmissionsProvider),
      isEmpty: (d) => d.items.isEmpty,
      empty: const EmptyState(
        title: 'No responses yet',
        message: 'Customer feedback submissions appear here.',
        icon: Icons.forum_outlined,
      ),
      data: (page) => ListView.separated(
        padding: const EdgeInsets.all(20),
        itemCount: page.items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (_, i) {
          final s = page.items[i];
          final (icon, color) = switch (s.sentiment) {
            'POSITIVE' => (Icons.sentiment_very_satisfied_rounded, AppColors.sage600),
            'NEGATIVE' => (Icons.sentiment_very_dissatisfied_rounded, AppColors.danger),
            'NEUTRAL' => (Icons.sentiment_neutral_rounded, AppColors.warning),
            _ => (Icons.chat_bubble_outline_rounded, AppColors.charcoal400),
          };
          return AppCard(
            child: Row(
              children: [
                Icon(icon, color: color, size: 28),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(s.customerName ?? 'Anonymous',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(
                        '${s.formTitle ?? 'Feedback'}'
                        '${s.orderNumber != null ? ' · ${s.orderNumber}' : ''} · '
                        '${Formatters.smartDate(s.createdAt)}',
                        style: const TextStyle(
                            fontSize: 12, color: AppColors.charcoal500),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
