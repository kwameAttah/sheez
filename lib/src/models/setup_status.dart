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
    required this.categoryCount,
    required this.productCount,
    required this.productsWithoutImage,
  });

  final String tenantId;
  final int requiredDone;
  final int requiredTotal;

  /// Every REQUIRED item (of the items visible to this caller) is done.
  final bool complete;
  final List<SetupItem> items;

  /// Live size signals — the console shows these climbing while a BYA agent
  /// seeds the catalog, and photo coverage for the assign-images flow.
  final int categoryCount;
  final int productCount;
  final int productsWithoutImage;

  factory SetupStatus.fromJson(Map<String, dynamic> json) {
    final counts = (json['counts'] as Map<String, dynamic>?) ?? const {};
    return SetupStatus(
      tenantId: (json['tenantId'] ?? '').toString(),
      requiredDone: asInt(json['requiredDone']),
      requiredTotal: asInt(json['requiredTotal']),
      complete: json['complete'] == true,
      items: (json['items'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(SetupItem.fromJson)
          .toList(),
      categoryCount: asInt(counts['categories']),
      productCount: asInt(counts['products']),
      productsWithoutImage: asInt(counts['productsWithoutImage']),
    );
  }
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
