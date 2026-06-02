import '../core/utils/json_utils.dart';
import 'enums.dart';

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
    this.maxRedemptions,
    this.endDate,
  });

  final String id;
  final String code;
  final String name;
  final CouponType type;
  final CouponStatus status;
  final double value;
  final int currentRedemptions;
  final DateTime startDate;
  final String? description;
  final int? maxRedemptions;
  final DateTime? endDate;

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
        maxRedemptions:
            json['maxRedemptions'] == null ? null : asInt(json['maxRedemptions']),
        endDate: asDateOrNull(json['endDate']),
      );
}
