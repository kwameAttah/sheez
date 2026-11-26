import '../core/utils/json_utils.dart';

class Category {
  const Category({
    required this.id,
    required this.name,
    required this.sortOrder,
    required this.isActive,
    this.description,
    this.color,
    this.group,
    this.branchIds = const [],
    this.productCount,
  });

  final String id;
  final String name;
  final int sortOrder;
  final bool isActive;
  final String? description;
  final String? color;

  /// Optional "main category" this category is grouped under (free-form,
  /// tenant-defined, e.g. "Food" / "Drinks"). null = ungrouped.
  final String? group;

  /// Branches whose till sells this category. Empty = every branch, which is
  /// what a category that never set it reads as.
  final List<String> branchIds;
  final int? productCount;

  /// True when the till of [branchId] sells this category. The server holds
  /// the same rule (`lib/branch-menu.ts`); keep the two in step.
  bool soldAtBranch(String? branchId) =>
      branchId == null || branchIds.isEmpty || branchIds.contains(branchId);

  factory Category.fromJson(Map<String, dynamic> json) => Category(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        sortOrder: asInt(json['sortOrder']),
        isActive: asBool(json['isActive'], true),
        description: asStringOrNull(json['description']),
        color: asStringOrNull(json['color']),
        group: asStringOrNull(json['group']),
        branchIds: [
          if (json['branchIds'] case final List<dynamic> ids)
            for (final v in ids)
              if (v is String && v.trim().isNotEmpty) v.trim(),
        ],
        productCount:
            json['productCount'] == null ? null : asInt(json['productCount']),
      );
}
