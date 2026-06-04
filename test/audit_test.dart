import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/models/audit_log.dart';

void main() {
  test('AuditEvent parses a server row', () {
    final e = AuditEvent.fromJson({
      'id': 'a1',
      'action': 'VOID',
      'category': 'SALES',
      'userId': 'u1',
      'userName': 'Ama',
      'entityId': 'sale_42',
      'ipAddress': '10.0.0.1',
      'details': {'method': 'POST', 'path': '/api/sales/sale_42/void'},
      'createdAt': '2026-06-03T12:00:00.000Z',
    });
    expect(e.action, 'VOID');
    expect(e.category, 'SALES');
    expect(e.userName, 'Ama');
    expect(e.entityId, 'sale_42');
    expect(e.details?['path'], '/api/sales/sale_42/void');
    expect(e.createdAt, isNotNull);
  });

  test('AuditEvent tolerates missing optional fields', () {
    final e = AuditEvent.fromJson({
      'id': 'a2',
      'action': 'VIEW',
      'category': 'NAVIGATION',
    });
    expect(e.userName, isNull);
    expect(e.details, isNull);
    expect(e.createdAt, isNull);
  });
}
