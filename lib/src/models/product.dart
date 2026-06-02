import '../core/utils/json_utils.dart';
import 'modifier.dart';

class ProductCategoryRef {
  const ProductCategoryRef({required this.id, required this.name, this.color});

  final String id;
  final String name;
  final String? color;

  factory ProductCategoryRef.fromJson(Map<String, dynamic> json) =>
      ProductCategoryRef(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        color: asStringOrNull(json['color']),
      );
}

class Product {
  const Product({
    required this.id,
    required this.name,
    required this.costPrice,
    required this.sellingPrice,
    required this.quantity,
    required this.minStock,
    required this.isActive,
    this.sku,
    this.barcode,
    this.description,
    this.categoryId,
    this.category,
    this.giftOnly = false,
    this.image,
    this.modifierGroups = const [],
  });

  final String id;
  final String name;
  final double costPrice;
  final double sellingPrice;
  final double quantity;
  final double minStock;
  final bool isActive;
  final String? sku;
  final String? barcode;
  final String? description;
  final String? categoryId;
  final ProductCategoryRef? category;
  final bool giftOnly;
  final String? image;
  final List<ModifierGroup> modifierGroups;

  bool get isLowStock => quantity <= minStock;
  bool get isOutOfStock => quantity <= 0;

  factory Product.fromJson(Map<String, dynamic> json) {
    final cat = json['category'];
    return Product(
      id: json['id'].toString(),
      name: (json['name'] ?? '').toString(),
      costPrice: asDouble(json['costPrice']),
      sellingPrice: asDouble(json['sellingPrice']),
      quantity: asDouble(json['quantity']),
      minStock: asDouble(json['minStock']),
      isActive: asBool(json['isActive'], true),
      sku: asStringOrNull(json['sku']),
      barcode: asStringOrNull(json['barcode']),
      description: asStringOrNull(json['description']),
      categoryId: asStringOrNull(json['categoryId']),
      category: cat is Map<String, dynamic>
          ? ProductCategoryRef.fromJson(cat)
          : null,
      giftOnly: asBool(json['giftOnly']),
      image: asStringOrNull(json['image']),
      modifierGroups: asMapList(json['modifierGroups'])
          .map((m) => m['modifierGroup'] as Map<String, dynamic>?)
          .whereType<Map<String, dynamic>>()
          .map(ModifierGroup.fromJson)
          .toList(),
    );
  }
}
