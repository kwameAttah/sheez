import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';
import 'feedback_templates.dart';

class FeedbackForm {
  const FeedbackForm({
    required this.id,
    required this.title,
    required this.status,
    required this.questionCount,
    required this.submissionCount,
    this.description,
  });

  final String id;
  final String title;
  final String status; // ACTIVE | INACTIVE | DRAFT
  final int questionCount;
  final int submissionCount;
  final String? description;

  bool get isActive => status == 'ACTIVE';

  factory FeedbackForm.fromJson(Map<String, dynamic> json) {
    final count = json['_count'] as Map<String, dynamic>?;
    return FeedbackForm(
      id: json['id'].toString(),
      title: (json['title'] ?? '').toString(),
      status: (json['status'] ?? 'DRAFT').toString(),
      questionCount: count == null ? 0 : asInt(count['questions']),
      submissionCount: count == null ? 0 : asInt(count['submissions']),
      description: asStringOrNull(json['description']),
    );
  }
}

class FeedbackSubmission {
  const FeedbackSubmission({
    required this.id,
    required this.createdAt,
    this.orderNumber,
    this.sentiment,
    this.customerName,
    this.formTitle,
  });

  final String id;
  final DateTime createdAt;
  final String? orderNumber;
  final String? sentiment; // POSITIVE | NEUTRAL | NEGATIVE
  final String? customerName;
  final String? formTitle;

  factory FeedbackSubmission.fromJson(Map<String, dynamic> json) =>
      FeedbackSubmission(
        id: json['id'].toString(),
        createdAt: asDate(json['createdAt']),
        orderNumber: asStringOrNull(json['orderNumber']),
        sentiment: asStringOrNull(json['overallSentiment']),
        customerName:
            (json['customer'] as Map<String, dynamic>?)?['name']?.toString(),
        formTitle: (json['form'] as Map<String, dynamic>?)?['title']?.toString(),
      );
}

/// One option on an ICON_CARDS question.
class FeedbackOption {
  const FeedbackOption({
    required this.id,
    required this.label,
    required this.sentiment,
    required this.action,
    this.iconName,
    this.followUpPrompt,
  });

  final String id;
  final String label;
  final String? iconName;
  final String sentiment; // POSITIVE | NEUTRAL | NEGATIVE
  final String action; // NEXT_QUESTION | THANK_YOU | FOLLOW_UP_TEXT
  final String? followUpPrompt;

  factory FeedbackOption.fromJson(Map<String, dynamic> json) => FeedbackOption(
        id: json['id'].toString(),
        label: (json['label'] ?? '').toString(),
        iconName: asStringOrNull(json['iconName']),
        sentiment: (json['sentiment'] ?? 'NEUTRAL').toString(),
        action: (json['action'] ?? 'NEXT_QUESTION').toString(),
        followUpPrompt: asStringOrNull(json['followUpPrompt']),
      );
}

class FeedbackQuestion {
  const FeedbackQuestion({
    required this.id,
    required this.text,
    required this.type,
    required this.isRequired,
    this.placeholder,
    this.options = const [],
  });

  final String id;
  final String text;
  final String type; // ICON_CARDS | TEXT_INPUT | RATING
  final bool isRequired;
  final String? placeholder;
  final List<FeedbackOption> options;

  factory FeedbackQuestion.fromJson(Map<String, dynamic> json) =>
      FeedbackQuestion(
        id: json['id'].toString(),
        text: (json['text'] ?? '').toString(),
        type: (json['type'] ?? 'ICON_CARDS').toString(),
        isRequired: asBool(json['isRequired'], true),
        placeholder: asStringOrNull(json['placeholder']),
        options: (json['options'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(FeedbackOption.fromJson)
            .toList(),
      );
}

/// A form with its full question/option tree (`GET /feedback/forms/:id`).
class FeedbackFormDetail {
  const FeedbackFormDetail({
    required this.id,
    required this.title,
    required this.status,
    required this.questions,
    this.description,
    this.submissionCount = 0,
  });

  final String id;
  final String title;
  final String status;
  final String? description;
  final List<FeedbackQuestion> questions;
  final int submissionCount;

  bool get isActive => status == 'ACTIVE';

  factory FeedbackFormDetail.fromJson(Map<String, dynamic> json) {
    final count = json['_count'] as Map<String, dynamic>?;
    return FeedbackFormDetail(
      id: json['id'].toString(),
      title: (json['title'] ?? '').toString(),
      status: (json['status'] ?? 'DRAFT').toString(),
      description: asStringOrNull(json['description']),
      submissionCount: count == null ? 0 : asInt(count['submissions']),
      questions: (json['questions'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(FeedbackQuestion.fromJson)
          .toList(),
    );
  }
}

/// Port of `../client/src/api/feedback.ts` (forms + submissions read/manage).
class FeedbackRepository {
  FeedbackRepository(this._api);
  final ApiClient _api;

  Future<List<FeedbackForm>> forms() => _api.get<List<FeedbackForm>>(
        '/feedback/forms',
        parse: (d) => (d as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(FeedbackForm.fromJson)
            .toList(),
      );

  Future<void> activate(String id) =>
      _api.post<void>('/feedback/forms/$id/activate', parse: (_) {});

  Future<void> deactivate(String id) =>
      _api.post<void>('/feedback/forms/$id/deactivate', parse: (_) {});

  Future<void> deleteForm(String id) => _api.delete('/feedback/forms/$id');

  Future<Paginated<FeedbackSubmission>> submissions({int page = 1}) =>
      _api.getPaginated('/feedback/submissions',
          query: {'page': page, 'limit': 30},
          parseItem: FeedbackSubmission.fromJson);

  // ---- form detail + builder ----

  Future<FeedbackFormDetail> getForm(String id) =>
      _api.get<FeedbackFormDetail>('/feedback/forms/$id',
          parse: (d) => FeedbackFormDetail.fromJson(d as Map<String, dynamic>));

  Future<FeedbackFormDetail> createForm({
    required String title,
    String? description,
  }) =>
      _api.post<FeedbackFormDetail>('/feedback/forms',
          body: {
            'title': title,
            if (description != null && description.isNotEmpty)
              'description': description,
          },
          parse: (d) => FeedbackFormDetail.fromJson(d as Map<String, dynamic>));

  Future<void> updateForm(String id,
          {required String title, String? description}) =>
      _api.put<void>('/feedback/forms/$id',
          body: {'title': title, 'description': description ?? ''},
          parse: (_) {});

  Future<FeedbackQuestion> addQuestion(
    String formId, {
    required String text,
    String? type,
    bool? isRequired,
    String? placeholder,
  }) =>
      _api.post<FeedbackQuestion>('/feedback/forms/$formId/questions',
          body: {
            'text': text,
            if (type != null) 'type': type,
            if (isRequired != null) 'isRequired': isRequired,
            if (placeholder != null && placeholder.isNotEmpty)
              'placeholder': placeholder,
          },
          parse: (d) => FeedbackQuestion.fromJson(d as Map<String, dynamic>));

  Future<void> updateQuestion(
    String id, {
    required String text,
    required String type,
    required bool isRequired,
    String? placeholder,
  }) =>
      _api.put<void>('/feedback/questions/$id',
          body: {
            'text': text,
            'type': type,
            'isRequired': isRequired,
            if (placeholder != null && placeholder.isNotEmpty)
              'placeholder': placeholder,
          },
          parse: (_) {});

  Future<void> deleteQuestion(String id) =>
      _api.delete('/feedback/questions/$id');

  Future<void> addOption(
    String questionId, {
    required String label,
    String? iconName,
    String? sentiment,
    String? action,
    String? followUpPrompt,
  }) =>
      _api.post<void>('/feedback/questions/$questionId/options',
          body: {
            'label': label,
            if (iconName != null && iconName.isNotEmpty) 'iconName': iconName,
            if (sentiment != null) 'sentiment': sentiment,
            if (action != null) 'action': action,
            if (followUpPrompt != null && followUpPrompt.isNotEmpty)
              'followUpPrompt': followUpPrompt,
          },
          parse: (_) {});

  Future<void> updateOption(
    String id, {
    required String label,
    String? iconName,
    required String sentiment,
    required String action,
    String? followUpPrompt,
  }) =>
      _api.put<void>('/feedback/options/$id',
          body: {
            'label': label,
            'sentiment': sentiment,
            'action': action,
            if (iconName != null && iconName.isNotEmpty) 'iconName': iconName,
            // followUpPrompt is nullable server-side; clear it unless the
            // action actually uses a prompt.
            'followUpPrompt':
                action == 'FOLLOW_UP_TEXT' ? (followUpPrompt ?? '') : null,
          },
          parse: (_) {});

  Future<void> deleteOption(String id) =>
      _api.delete('/feedback/options/$id');

  /// Creates a form from a [template] by sequencing the create/add endpoints,
  /// returning the new form id. Throws if a step fails (the partially built
  /// form is left for the user to fix or delete).
  Future<String> createFromTemplate(FeedbackTemplate template) async {
    final form = await createForm(
        title: template.title, description: template.formDescription);
    for (final q in template.questions) {
      final question = await addQuestion(form.id,
          text: q.text,
          type: q.type,
          isRequired: q.isRequired,
          placeholder: q.placeholder);
      for (final o in q.options) {
        await addOption(question.id,
            label: o.label,
            iconName: o.iconName,
            sentiment: o.sentiment,
            action: o.action,
            followUpPrompt: o.followUpPrompt);
      }
    }
    return form.id;
  }

  /// Materializes every starter [feedbackTemplates] entry as a real (draft)
  /// form, so they appear in the list ready to publish. Returns the count
  /// created; stops at the first failure (already-created forms remain).
  Future<int> createStarterForms() async {
    var created = 0;
    for (final t in feedbackTemplates) {
      await createFromTemplate(t);
      created++;
    }
    return created;
  }
}

final feedbackRepositoryProvider = Provider<FeedbackRepository>(
  (ref) => FeedbackRepository(ref.watch(apiClientProvider)),
);

final feedbackFormsProvider = FutureProvider.autoDispose<List<FeedbackForm>>(
  (ref) => ref.watch(feedbackRepositoryProvider).forms(),
);
final feedbackSubmissionsProvider =
    FutureProvider.autoDispose<Paginated<FeedbackSubmission>>(
  (ref) => ref.watch(feedbackRepositoryProvider).submissions(),
);

final feedbackFormDetailProvider =
    FutureProvider.autoDispose.family<FeedbackFormDetail, String>(
  (ref, id) => ref.watch(feedbackRepositoryProvider).getForm(id),
);
