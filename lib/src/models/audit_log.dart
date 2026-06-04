import '../core/utils/json_utils.dart';

/// A single recorded activity in the tenant audit log.
class AuditEvent {
  const AuditEvent({
    required this.id,
    required this.action,
    required this.category,
    required this.createdAt,
    this.userId,
    this.userName,
    this.entityType,
    this.entityId,
    this.ipAddress,
    this.details,
  });

  final String id;
  final String action; // CREATE, UPDATE, DELETE, VOID, LOGIN, VIEW, ...
  final String category; // SALES, POS, SETTINGS, AUTH, NAVIGATION, ...
  final DateTime? createdAt;
  final String? userId;
  final String? userName;
  final String? entityType;
  final String? entityId;
  final String? ipAddress;
  final Map<String, dynamic>? details;

  factory AuditEvent.fromJson(Map<String, dynamic> json) => AuditEvent(
        id: json['id'].toString(),
        action: (json['action'] ?? '').toString(),
        category: (json['category'] ?? '').toString(),
        createdAt: asDateOrNull(json['createdAt']),
        userId: asStringOrNull(json['userId']),
        userName: asStringOrNull(json['userName']),
        entityType: asStringOrNull(json['entityType']),
        entityId: asStringOrNull(json['entityId']),
        ipAddress: asStringOrNull(json['ipAddress']),
        details: json['details'] is Map
            ? Map<String, dynamic>.from(json['details'] as Map)
            : null,
      );
}
