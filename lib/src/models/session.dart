import '../core/utils/json_utils.dart';
import 'enums.dart';

class NamedRef {
  const NamedRef({required this.id, required this.name});
  final String id;
  final String name;

  static NamedRef? maybe(dynamic v) =>
      v is Map<String, dynamic> ? NamedRef(id: v['id'].toString(), name: (v['name'] ?? '').toString()) : null;
}

class POSSession {
  const POSSession({
    required this.id,
    required this.sessionNumber,
    required this.status,
    required this.openedAt,
    required this.openingCash,
    required this.openedById,
    required this.totalSales,
    required this.totalTransactions,
    this.openedBy,
    this.closedAt,
    this.closingCash,
    this.expectedCash,
    this.cashDifference,
    this.closedBy,
    this.closingNotes,
  });

  final String id;
  final String sessionNumber;
  final SessionStatus status;
  final DateTime openedAt;
  final double openingCash;
  final String openedById;
  final double totalSales;
  final int totalTransactions;
  final NamedRef? openedBy;
  final DateTime? closedAt;
  final double? closingCash;
  final double? expectedCash;
  final double? cashDifference;
  final NamedRef? closedBy;
  final String? closingNotes;

  bool get isOpen => status == SessionStatus.open;

  factory POSSession.fromJson(Map<String, dynamic> json) => POSSession(
        id: json['id'].toString(),
        sessionNumber: (json['sessionNumber'] ?? '').toString(),
        status: SessionStatus.fromWire(json['status'] as String?),
        openedAt: asDate(json['openedAt']),
        openingCash: asDouble(json['openingCash']),
        openedById: (json['openedById'] ?? '').toString(),
        totalSales: asDouble(json['totalSales']),
        totalTransactions: asInt(json['totalTransactions']),
        openedBy: NamedRef.maybe(json['openedBy']),
        closedAt: asDateOrNull(json['closedAt']),
        closingCash: asDoubleOrNull(json['closingCash']),
        expectedCash: asDoubleOrNull(json['expectedCash']),
        cashDifference: asDoubleOrNull(json['cashDifference']),
        closedBy: NamedRef.maybe(json['closedBy']),
        closingNotes: asStringOrNull(json['closingNotes']),
      );
}
