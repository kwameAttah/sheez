import '../../../core/utils/json_utils.dart';

/// The offline mutation types the backend `/sync/push` endpoint understands
/// (`server/src/services/sync.service.ts` → `processPushMutation` handles
/// `CREATE_SALE`, `CREATE_CUSTOMER`, `UPDATE_CUSTOMER`, `VOID_SALE`). There is
/// intentionally no `UPDATE_STOCK` here — the backend does not implement that
/// mutation, so queuing it would fail permanently.
enum OutboxType {
  createSale('CREATE_SALE'),
  createCustomer('CREATE_CUSTOMER'),
  updateCustomer('UPDATE_CUSTOMER'),
  voidSale('VOID_SALE');

  const OutboxType(this.wire);
  final String wire;

  static OutboxType fromWire(String? v) =>
      OutboxType.values.firstWhere((e) => e.wire == v, orElse: () => OutboxType.createSale);
}

enum OutboxStatus { pending, inProgress, synced, failed }

OutboxStatus _statusFromName(String? v) =>
    OutboxStatus.values.firstWhere((e) => e.name == v, orElse: () => OutboxStatus.pending);

/// A single queued offline mutation. Persisted as a JSON-primitive map in the
/// Hive `outbox` box, keyed by [idempotencyKey].
class OutboxItem {
  OutboxItem({
    required this.idempotencyKey,
    required this.type,
    required this.payload,
    required this.createdAt,
    this.status = OutboxStatus.pending,
    this.retries = 0,
    this.lastError,
    this.syncedAt,
  });

  /// Client-generated UUID v4 — stable for the life of the item (never
  /// regenerated on retry) so the server can dedupe replays.
  final String idempotencyKey;
  final OutboxType type;
  final Map<String, dynamic> payload;
  final DateTime createdAt;

  OutboxStatus status;
  int retries;
  String? lastError;
  DateTime? syncedAt;

  Map<String, dynamic> toMap() => {
        'idempotencyKey': idempotencyKey,
        'type': type.wire,
        'payload': payload,
        'status': status.name,
        'retries': retries,
        'lastError': lastError,
        'createdAt': createdAt.toIso8601String(),
        'syncedAt': syncedAt?.toIso8601String(),
      };

  factory OutboxItem.fromMap(Map<dynamic, dynamic> map) => OutboxItem(
        idempotencyKey: (map['idempotencyKey'] ?? '').toString(),
        type: OutboxType.fromWire(map['type'] as String?),
        payload: Map<String, dynamic>.from(map['payload'] as Map? ?? const {}),
        createdAt: asDate(map['createdAt']),
        status: _statusFromName(map['status'] as String?),
        retries: asInt(map['retries']),
        lastError: asStringOrNull(map['lastError']),
        syncedAt: asDateOrNull(map['syncedAt']),
      );
}
