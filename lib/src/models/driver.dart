import '../core/utils/json_utils.dart';
import 'enums.dart';

class Driver {
  const Driver({
    required this.id,
    required this.name,
    required this.email,
    required this.isActive,
    required this.status,
    required this.totalDeliveries,
    this.phone,
  });

  final String id;
  final String name;
  final String email;
  final bool isActive;
  final DriverStatus status;
  final int totalDeliveries;
  final String? phone;

  factory Driver.fromJson(Map<String, dynamic> json) => Driver(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        email: (json['email'] ?? '').toString(),
        isActive: asBool(json['isActive'], true),
        status: DriverStatus.fromWire(json['status'] as String?),
        totalDeliveries: asInt(json['totalDeliveries']),
        phone: asStringOrNull(json['phone']),
      );
}
