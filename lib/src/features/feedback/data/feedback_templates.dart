import 'package:flutter/material.dart';

/// Client-side starter feedback forms. Picking one creates a real form by
/// sequencing the existing feedback endpoints (create form -> add questions ->
/// add options), then drops the user into the editor to tweak it.
///
/// Templates use action-based flow only (THANK_YOU / FOLLOW_UP_TEXT / auto-next)
/// — never an explicit `nextQuestionId`, since question ids are assigned by the
/// server at creation time.
class FeedbackTemplate {
  const FeedbackTemplate({
    required this.key,
    required this.name,
    required this.description,
    required this.icon,
    required this.title,
    this.formDescription,
    required this.questions,
  });

  /// Stable id (analytics/debugging only).
  final String key;

  /// Card title + subtitle shown in the picker.
  final String name;
  final String description;
  final IconData icon;

  /// What the created form is seeded with.
  final String title;
  final String? formDescription;
  final List<TemplateQuestion> questions;

  int get questionCount => questions.length;
}

class TemplateQuestion {
  const TemplateQuestion({
    required this.text,
    this.type = 'ICON_CARDS',
    this.isRequired = true,
    this.placeholder,
    this.options = const [],
  });

  final String text;
  final String type; // ICON_CARDS | TEXT_INPUT | RATING
  final bool isRequired;
  final String? placeholder;
  final List<TemplateOption> options;
}

class TemplateOption {
  const TemplateOption({
    required this.label,
    this.iconName,
    this.sentiment = 'NEUTRAL',
    this.action = 'NEXT_QUESTION',
    this.followUpPrompt,
  });

  final String label;
  final String? iconName;
  final String sentiment; // POSITIVE | NEUTRAL | NEGATIVE
  final String action; // NEXT_QUESTION | THANK_YOU | FOLLOW_UP_TEXT
  final String? followUpPrompt;
}

/// The four icon-card options shared by the rating templates.
List<TemplateOption> _ratingOptions({required String action}) => [
      TemplateOption(
          label: 'Loved it',
          iconName: 'heart',
          sentiment: 'POSITIVE',
          action: action),
      TemplateOption(
          label: 'It was good',
          iconName: 'smile',
          sentiment: 'POSITIVE',
          action: action),
      TemplateOption(
          label: 'It was okay',
          iconName: 'meh',
          sentiment: 'NEUTRAL',
          action: action == 'THANK_YOU' ? 'FOLLOW_UP_TEXT' : action,
          followUpPrompt:
              action == 'THANK_YOU' ? 'What could we do better?' : null),
      TemplateOption(
          label: 'Not great',
          iconName: 'frown',
          sentiment: 'NEGATIVE',
          action: action == 'THANK_YOU' ? 'FOLLOW_UP_TEXT' : action,
          followUpPrompt: action == 'THANK_YOU'
              ? 'Sorry to hear that — what went wrong?'
              : null),
    ];

const _comment = TemplateQuestion(
  text: 'Anything else you would like to share?',
  type: 'TEXT_INPUT',
  isRequired: false,
  placeholder: 'Optional',
);

final List<FeedbackTemplate> feedbackTemplates = [
  // 1. Quick rating — one tap, follow-up only on the low ratings.
  FeedbackTemplate(
    key: 'quick-rating',
    name: 'Quick rating',
    description: 'One question, one tap. Asks for detail only on low ratings.',
    icon: Icons.star_rounded,
    title: 'How was your order?',
    questions: [
      TemplateQuestion(
        text: 'How was your experience today?',
        type: 'ICON_CARDS',
        options: _ratingOptions(action: 'THANK_YOU'),
      ),
    ],
  ),

  // 2. Order experience — rating then an open comment for everyone.
  FeedbackTemplate(
    key: 'order-experience',
    name: 'Order experience',
    description: 'A quick rating, then an open comment. Great for takeaway.',
    icon: Icons.receipt_long_rounded,
    title: 'Your order experience',
    questions: [
      TemplateQuestion(
        text: 'How was your experience today?',
        type: 'ICON_CARDS',
        options: _ratingOptions(action: 'NEXT_QUESTION'),
      ),
      const TemplateQuestion(
        text: 'Anything we can improve?',
        type: 'TEXT_INPUT',
        isRequired: false,
        placeholder: 'Tell us more (optional)',
      ),
    ],
  ),

  // 3. Detailed survey — rate each part of the experience.
  const FeedbackTemplate(
    key: 'detailed-survey',
    name: 'Detailed survey',
    description: 'Rate food, service, speed and value, plus a final comment.',
    icon: Icons.fact_check_rounded,
    title: 'Customer satisfaction survey',
    questions: [
      TemplateQuestion(text: 'How would you rate the food quality?', type: 'RATING'),
      TemplateQuestion(text: 'How was our service?', type: 'RATING'),
      TemplateQuestion(text: 'How was the speed of service?', type: 'RATING'),
      TemplateQuestion(text: 'How would you rate value for money?', type: 'RATING'),
      _comment,
    ],
  ),

  // 4. Recommend (NPS-style).
  const FeedbackTemplate(
    key: 'recommend-nps',
    name: 'Recommend (NPS)',
    description: 'A likelihood-to-recommend score with a reason follow-up.',
    icon: Icons.recommend_rounded,
    title: 'Would you recommend us?',
    questions: [
      TemplateQuestion(
          text: 'How likely are you to recommend us to a friend?',
          type: 'RATING'),
      TemplateQuestion(
        text: "What's the main reason for your score?",
        type: 'TEXT_INPUT',
        isRequired: false,
        placeholder: 'Optional',
      ),
    ],
  ),
];
