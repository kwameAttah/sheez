/// Lenient JSON coercion helpers.
///
/// The backend sometimes serializes decimals as strings (see `client/src/api/
/// sales.ts`, where `total` is typed `number | string`). These helpers parse
/// leniently so models never throw on a stringified number/bool.
library;

double asDouble(dynamic v, [double fallback = 0]) {
  if (v == null) return fallback;
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v) ?? fallback;
  return fallback;
}

double? asDoubleOrNull(dynamic v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v);
  return null;
}

int asInt(dynamic v, [int fallback = 0]) {
  if (v == null) return fallback;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? double.tryParse(v)?.toInt() ?? fallback;
  return fallback;
}

int? asIntOrNull(dynamic v) {
  if (v == null) return null;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? double.tryParse(v)?.toInt();
  return null;
}

bool asBool(dynamic v, [bool fallback = false]) {
  if (v == null) return fallback;
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) return v == 'true' || v == '1';
  return fallback;
}

String? asStringOrNull(dynamic v) => v?.toString();

DateTime? asDateOrNull(dynamic v) {
  if (v == null) return null;
  if (v is DateTime) return v;
  if (v is String) return DateTime.tryParse(v);
  return null;
}

DateTime asDate(dynamic v) => asDateOrNull(v) ?? DateTime.fromMillisecondsSinceEpoch(0);

List<Map<String, dynamic>> asMapList(dynamic v) {
  if (v is List) {
    return v.whereType<Map<String, dynamic>>().toList();
  }
  return const [];
}

/// A list of non-empty strings from a JSON array; anything else becomes `[]`.
List<String> asStringList(dynamic v) {
  if (v is! List) return const [];
  return v.whereType<Object>().map((e) => e.toString()).where((s) => s.isNotEmpty).toList();
}
