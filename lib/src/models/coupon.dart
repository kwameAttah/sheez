import '../core/utils/json_utils.dart';
import 'enums.dart';

List<String> _stringList(dynamic v) {
  if (v is List) {
    return v.map((e) => e.toString()).where((s) => s.isNotEmpty).toList();
  }
  return const [];
}

/// The product a FREE_ITEM coupon gives away (snapshot returned by the server).
class CouponFreeItem {
  const CouponFreeItem({required this.id, this.name, this.sellingPrice});

  final String id;
  final String? name;
  final double? sellingPrice;

  factory CouponFreeItem.fromJson(Map<String, dynamic> json) => CouponFreeItem(
        id: json['id'].toString(),
        name: asStringOrNull(json['name']),
        sellingPrice: asDoubleOrNull(json['sellingPrice']),
      );
}

class Coupon {
  const Coupon({
    required this.id,
    required this.code,
    required this.name,
    required this.type,
    required this.status,
    required this.value,
    required this.currentRedemptions,
    required this.startDate,
    this.description,
    this.endDate,
    this.appliesTo = CouponAppliesTo.orderItems,
    this.channel = CouponChannel.all,
    this.audienceType = CouponAudienceType.all,
    this.audienceCustomerIds = const [],
    this.audienceTierIds = const [],
    this.audienceSegmentIds = const [],
    this.eligibleProductIds = const [],
    this.excludedProductIds = const [],
    this.eligibleCategoryIds = const [],
    this.excludedCategoryIds = const [],
    this.minSpend,
    this.minQuantity,
    this.maxDiscountCap,
    this.maxRedemptions,
    this.maxPerCustomer,
    this.maxPerPhone,
    this.maxPerOrder = 1,
    this.freeItemProductId,
    this.freeItemQuantity = 1,
    this.freeItemProduct,
    this.isStackable = false,
    this.timezone,
  });

  final String id;
  final String code;
  final String name;
  final CouponType type;
  final CouponStatus status;

  /// Percentage (e.g. 30) or fixed/delivery amount in major currency.
  final double value;
  final int currentRedemptions;
  final DateTime startDate;
  final String? description;
  final DateTime? endDate;

  final CouponAppliesTo appliesTo;
  final CouponChannel channel;

  final CouponAudienceType audienceType;
  final List<String> audienceCustomerIds;
  final List<String> audienceTierIds;
  final List<String> audienceSegmentIds;

  final List<String> eligibleProductIds;
  final List<String> excludedProductIds;
  final List<String> eligibleCategoryIds;
  final List<String> excludedCategoryIds;

  final double? minSpend;
  final int? minQuantity;
  final double? maxDiscountCap;

  final int? maxRedemptions;
  final int? maxPerCustomer;
  final int? maxPerPhone;
  final int maxPerOrder;

  final String? freeItemProductId;
  final int freeItemQuantity;
  final CouponFreeItem? freeItemProduct;

  final bool isStackable;
  final String? timezone;

  factory Coupon.fromJson(Map<String, dynamic> json) => Coupon(
        id: json['id'].toString(),
        code: (json['code'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        type: CouponType.fromWire(json['type'] as String?),
        status: CouponStatus.fromWire(json['status'] as String?),
        value: asDouble(json['value']),
        currentRedemptions: asInt(json['currentRedemptions']),
        startDate: asDate(json['startDate']),
        description: asStringOrNull(json['description']),
        endDate: asDateOrNull(json['endDate']),
        appliesTo: CouponAppliesTo.fromWire(json['appliesTo'] as String?),
        channel: CouponChannel.fromWire(json['channel'] as String?),
        audienceType: CouponAudienceType.fromWire(json['audienceType'] as String?),
        audienceCustomerIds: _stringList(json['audienceCustomerIds']),
        audienceTierIds: _stringList(json['audienceTierIds']),
        audienceSegmentIds: _stringList(json['audienceSegmentIds']),
        eligibleProductIds: _stringList(json['eligibleProductIds']),
        excludedProductIds: _stringList(json['excludedProductIds']),
        eligibleCategoryIds: _stringList(json['eligibleCategoryIds']),
        excludedCategoryIds: _stringList(json['excludedCategoryIds']),
        minSpend: asDoubleOrNull(json['minSpend']),
        minQuantity: asIntOrNull(json['minQuantity']),
        maxDiscountCap: asDoubleOrNull(json['maxDiscountCap']),
        maxRedemptions: asIntOrNull(json['maxRedemptions']),
        maxPerCustomer: asIntOrNull(json['maxPerCustomer']),
        maxPerPhone: asIntOrNull(json['maxPerPhone']),
        maxPerOrder: asInt(json['maxPerOrder'], 1),
        freeItemProductId: asStringOrNull(json['freeItemProductId']),
        freeItemQuantity: asInt(json['freeItemQuantity'], 1),
        freeItemProduct: json['freeItemProduct'] is Map<String, dynamic>
            ? CouponFreeItem.fromJson(json['freeItemProduct'] as Map<String, dynamic>)
            : null,
        isStackable: asBool(json['isStackable']),
        timezone: asStringOrNull(json['timezone']),
      );
}
