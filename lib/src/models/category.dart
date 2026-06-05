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
  final int? productCount;

  factory Category.fromJson(Map<String, dynamic> json) => Category(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        sortOrder: asInt(json['sortOrder']),
        isActive: asBool(json['isActive'], true),
        description: asStringOrNull(json['description']),
        color: asStringOrNull(json['color']),
        group: asStringOrNull(json['group']),
        productCount:
            json['productCount'] == null ? null : asInt(json['productCount']),
      );
}
