import '../core/utils/json_utils.dart';

class ModifierOption {
  const ModifierOption({
    required this.id,
    required this.name,
    required this.priceAdjustment,
    required this.isDefault,
    required this.sortOrder,
    required this.isActive,
  });

  final String id;
  final String name;
  final double priceAdjustment;
  final bool isDefault;
  final int sortOrder;
  final bool isActive;

  factory ModifierOption.fromJson(Map<String, dynamic> json) => ModifierOption(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        priceAdjustment: asDouble(json['priceAdjustment']),
        isDefault: asBool(json['isDefault']),
        sortOrder: asInt(json['sortOrder']),
        isActive: asBool(json['isActive'], true),
      );
}

class ModifierGroup {
  const ModifierGroup({
    required this.id,
    required this.name,
    required this.required,
    required this.multiSelect,
    required this.minSelections,
    required this.maxSelections,
    required this.sortOrder,
    required this.isActive,
    required this.modifiers,
    this.description,
  });

  final String id;
  final String name;
  final bool required;
  final bool multiSelect;
  final int minSelections;
  final int maxSelections;
  final int sortOrder;
  final bool isActive;
  final List<ModifierOption> modifiers;
  final String? description;

  factory ModifierGroup.fromJson(Map<String, dynamic> json) => ModifierGroup(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        required: asBool(json['required']),
        multiSelect: asBool(json['multiSelect']),
        minSelections: asInt(json['minSelections']),
        maxSelections: asInt(json['maxSelections']),
        sortOrder: asInt(json['sortOrder']),
        isActive: asBool(json['isActive'], true),
        description: asStringOrNull(json['description']),
        modifiers: asMapList(json['modifiers'])
            .map(ModifierOption.fromJson)
            .toList(),
      );
}

/// A modifier the user selected for a cart line.
class SelectedModifier {
  const SelectedModifier({
    required this.modifierId,
    required this.groupId,
    required this.groupName,
    required this.modifierName,
    required this.priceAdjustment,
  });

  final String modifierId;
  final String groupId;
  final String groupName;
  final String modifierName;
  final double priceAdjustment;
}
