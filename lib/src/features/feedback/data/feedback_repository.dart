import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';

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
