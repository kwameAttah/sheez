import '../core/utils/json_utils.dart';

/// A store's onboarding progress, computed server-side by ONE service and
/// consumed by three surfaces: the System Console's Setup card (full list),
/// the tenant dashboard's getting-started card (staff-only items filtered
/// out by the server), and the BYA agent manifest (the agent's definition of
/// done).
class SetupStatus {
  const SetupStatus({
    required this.tenantId,
    required this.requiredDone,
    required this.requiredTotal,
    required this.complete,
    required this.items,
  });

  final String tenantId;
  final int requiredDone;
  final int requiredTotal;

  /// Every REQUIRED item (of the items visible to this caller) is done.
  final bool complete;
  final List<SetupItem> items;

  factory SetupStatus.fromJson(Map<String, dynamic> json) => SetupStatus(
        tenantId: (json['tenantId'] ?? '').toString(),
        requiredDone: asInt(json['requiredDone']),
        requiredTotal: asInt(json['requiredTotal']),
        complete: json['complete'] == true,
        items: (json['items'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(SetupItem.fromJson)
            .toList(),
      );
}

class SetupItem {
  const SetupItem({
    required this.key,
    required this.label,
    required this.done,
    required this.isRequired,
    required this.audience,
    required this.hint,
  });

  final String key;
  final String label;
  final bool done;
  final bool isRequired;

  /// Who can action it: 'staff' (platform), 'owner' (store), or 'both'.
  final String audience;
  final String hint;

  factory SetupItem.fromJson(Map<String, dynamic> json) => SetupItem(
        key: (json['key'] ?? '').toString(),
        label: (json['label'] ?? '').toString(),
        done: json['done'] == true,
        isRequired: json['required'] == true,
        audience: (json['audience'] ?? 'both').toString(),
        hint: (json['hint'] ?? '').toString(),
      );
}
