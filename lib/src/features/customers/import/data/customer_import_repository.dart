import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/api_client.dart';
import '../../../../core/providers.dart';

/// A single editable name/phone pair in the import preview. Mutable so the
/// preview grid can bind text fields directly to it.
class ImportRow {
  ImportRow({this.name = '', this.phone = ''});
  String name;
  String phone;

  bool get isValid => phone.trim().isNotEmpty;
}

/// Result of committing an import — mirrors the server's
/// `{ created, skipped, errors }` payload from `customerService.bulkCreate`.
class ImportResult {
  ImportResult({required this.created, required this.skipped, required this.errors});
  final int created;
  final int skipped;
  final List<ImportRowError> errors;

  factory ImportResult.fromJson(Map<String, dynamic> json) => ImportResult(
        created: (json['created'] as num?)?.toInt() ?? 0,
        skipped: (json['skipped'] as num?)?.toInt() ?? 0,
        errors: (json['errors'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(ImportRowError.fromJson)
            .toList(),
      );
}

class ImportRowError {
  ImportRowError({required this.row, required this.message});
  final int row;
  final String message;

  factory ImportRowError.fromJson(Map<String, dynamic> json) => ImportRowError(
        row: (json['row'] as num?)?.toInt() ?? 0,
        message: (json['message'] ?? '').toString(),
      );
}

/// Talks to the `/customers/import/*` endpoints: template download, Excel
/// preview parse, image OCR, and the final commit.
class CustomerImportRepository {
  CustomerImportRepository(this._api);
  final ApiClient _api;

  /// Raw bytes of the blank Name/Phone .xlsx template.
  Future<Uint8List> downloadTemplate() =>
      _api.getBytes('/customers/import/template');

  /// Parse a spreadsheet into preview rows WITHOUT creating anything.
  Future<List<ImportRow>> parseExcel(Uint8List bytes, String filename) {
    final form = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: filename),
    });
    return _api.post<List<ImportRow>>(
      '/customers/import/parse-excel',
      body: form,
      parse: _parseRows,
    );
  }

  /// Extract name/phone pairs from images via the configured AI provider.
  Future<List<ImportRow>> ocrImages(List<MapEntry<String, Uint8List>> images) {
    final form = FormData.fromMap({
      'images': [
        for (final img in images)
          MultipartFile.fromBytes(img.value, filename: img.key),
      ],
    });
    return _api.post<List<ImportRow>>(
      '/customers/import/ocr',
      body: form,
      parse: _parseRows,
    );
  }

  /// Create customers from the confirmed rows. When [groupId] is set, every
  /// imported customer is assigned to that customer group.
  Future<ImportResult> commit(List<ImportRow> rows, {String? groupId}) =>
      _api.post<ImportResult>(
        '/customers/import/commit',
        body: {
          'rows': [
            for (final r in rows)
              {'name': r.name.trim(), 'phone': r.phone.trim()},
          ],
          if (groupId != null && groupId.isNotEmpty) 'groupId': groupId,
        },
        parse: (d) => ImportResult.fromJson(d as Map<String, dynamic>),
      );

  List<ImportRow> _parseRows(dynamic data) {
    final rows = (data is Map<String, dynamic> ? data['rows'] : data) as List?;
    return (rows ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((r) => ImportRow(
              name: (r['name'] ?? '').toString(),
              phone: (r['phone'] ?? '').toString(),
            ))
        .toList();
  }
}

final customerImportRepositoryProvider = Provider<CustomerImportRepository>(
  (ref) => CustomerImportRepository(ref.watch(apiClientProvider)),
);
