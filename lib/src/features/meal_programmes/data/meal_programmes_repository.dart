import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import 'meal_programmes_models.dart';

/// `/api/meal-programmes` — the whole surface 403s unless platform staff have
/// switched the `meal_programmes` feature on for the store.
class MealProgrammesRepository {
  MealProgrammesRepository(this._api);
  final ApiClient _api;

  static const _base = '/meal-programmes';
  MpProgramme _programme(dynamic d) => MpProgramme.fromJson(d as Map<String, dynamic>);

  Future<List<MpInstitution>> institutions() => _api.get<List<MpInstitution>>(
        '$_base/institutions',
        parse: (d) => (d as List).map((e) => MpInstitution.fromJson(e as Map<String, dynamic>)).toList(),
      );

  Future<void> saveInstitution(String? id, Map<String, dynamic> body) => id == null
      ? _api.post<void>('$_base/institutions', body: body, parse: (_) {})
      : _api.put<void>('$_base/institutions/$id', body: body, parse: (_) {});

  Future<MpProgramme> createProgramme(String institutionId, Map<String, dynamic> body) =>
      _api.post<MpProgramme>('$_base/institutions/$institutionId/programmes', body: body, parse: _programme);

  Future<MpProgramme> programme(String id) => _api.get<MpProgramme>('$_base/programmes/$id', parse: _programme);

  Future<MpProgramme> updateProgramme(String id, Map<String, dynamic> body) =>
      _api.put<MpProgramme>('$_base/programmes/$id', body: body, parse: _programme);

  Future<MpProgramme> activate(String id) =>
      _api.post<MpProgramme>('$_base/programmes/$id/activate', parse: _programme);

  /// A new DRAFT programme from [id], with only the parts asked for. No people, no money.
  Future<MpProgramme> duplicate(String id, Map<String, dynamic> body) =>
      _api.post<MpProgramme>('$_base/programmes/$id/duplicate', body: body, parse: _programme);

  /// Who copying people from [fromProgrammeId] would bring. Nothing is saved.
  Future<MpCopyPreview> previewCopy(String programmeId, {required String fromProgrammeId, Map<String, String> groupMap = const {}}) =>
      _api.post<MpCopyPreview>(
        '$_base/programmes/$programmeId/copy-members/preview',
        body: {'fromProgrammeId': fromProgrammeId, 'groupMap': groupMap},
        parse: (d) => MpCopyPreview.fromJson(d as Map<String, dynamic>),
      );

  Future<MpCopyResult> copyMembers(
    String programmeId, {
    required String fromProgrammeId,
    required List<String> memberIds,
    Map<String, String> groupMap = const {},
    List<String> confirmed = const [],
  }) =>
      _api.post<MpCopyResult>(
        '$_base/programmes/$programmeId/copy-members',
        body: {'fromProgrammeId': fromProgrammeId, 'memberIds': memberIds, 'groupMap': groupMap, 'confirmed': confirmed},
        parse: (d) => MpCopyResult.fromJson(d as Map<String, dynamic>),
      );

  Future<MpMemberList> members(String programmeId, {String? search, String? group, String? status}) =>
      _api.get<MpMemberList>(
        '$_base/programmes/$programmeId/members',
        query: {
          if (search != null && search.isNotEmpty) 'q': search,
          if (group != null && group.isNotEmpty) 'group': group,
          if (status != null) 'status': status,
        },
        parse: (d) => MpMemberList.fromJson(d as Map<String, dynamic>),
      );

  Future<void> addMember(String programmeId, Map<String, dynamic> body) =>
      _api.post<void>('$_base/programmes/$programmeId/members', body: body, parse: (_) {});

  Future<void> updateMember(String id, Map<String, dynamic> body) =>
      _api.put<void>('$_base/members/$id', body: body, parse: (_) {});

  Future<void> setMemberStatus(String id, {required bool active, String reason = ''}) => _api.post<void>(
        '$_base/members/$id/status',
        body: {'status': active ? 'ACTIVE' : 'INACTIVE', if (reason.isNotEmpty) 'reason': reason},
        parse: (_) {},
      );

  Future<MpStatement> statement(String memberId) => _api.get<MpStatement>(
        '$_base/members/$memberId/statement',
        parse: (d) => MpStatement.fromJson(d as Map<String, dynamic>),
      );

  Future<void> setOpeningBalance(String memberId, Map<String, dynamic> body) =>
      _api.post<void>('$_base/members/$memberId/opening-balance', body: body, parse: (_) {});

  Future<Uint8List> template({required bool school}) =>
      _api.getBytes('$_base/import/template', query: {'type': school ? 'SCHOOL' : 'COMPANY'});

  /// Read a file into rows. Nothing is saved.
  Future<({String filename, List<MpImportRow> rows})> parseFile(Uint8List bytes, String filename) {
    final form = FormData.fromMap({'file': MultipartFile.fromBytes(bytes, filename: filename)});
    return _api.post(
      '$_base/import/parse',
      body: form,
      parse: (d) {
        final m = d as Map<String, dynamic>;
        return (
          filename: m['filename'] as String? ?? filename,
          rows: (m['rows'] as List? ?? const [])
              .map((e) => MpImportRow.fromJson(e as Map<String, dynamic>))
              .toList(),
        );
      },
    );
  }

  Future<MpImportPlan> previewImport(String programmeId, List<MpImportRow> rows) => _api.post<MpImportPlan>(
        '$_base/programmes/$programmeId/import/preview',
        body: {'rows': rows.map((r) => r.toJson()).toList()},
        parse: (d) => MpImportPlan.fromJson(d as Map<String, dynamic>),
      );

  Future<MpImportResult> commitImport(
    String programmeId, {
    required List<MpImportRow> rows,
    required Map<int, Map<String, dynamic>> decisions,
    required Map<String, String> missing,
    String? filename,
  }) =>
      _api.post<MpImportResult>(
        '$_base/programmes/$programmeId/import/commit',
        body: {
          'rows': rows.map((r) => r.toJson()).toList(),
          'decisions': {for (final e in decisions.entries) '${e.key}': e.value},
          'missing': missing,
          if (filename != null) 'filename': filename,
        },
        parse: (d) => MpImportResult.fromJson(d as Map<String, dynamic>),
      );
}

final mealProgrammesRepositoryProvider = Provider<MealProgrammesRepository>(
  (ref) => MealProgrammesRepository(ref.watch(apiClientProvider)),
);

final mpInstitutionsProvider = FutureProvider.autoDispose<List<MpInstitution>>(
  (ref) => ref.watch(mealProgrammesRepositoryProvider).institutions(),
);

final mpProgrammeProvider = FutureProvider.autoDispose.family<MpProgramme, String>(
  (ref, id) => ref.watch(mealProgrammesRepositoryProvider).programme(id),
);

/// Member list filters for one programme.
class MpMemberFilter {
  const MpMemberFilter({this.search = '', this.group, this.showInactive = false});
  final String search;
  final String? group;
  final bool showInactive;

  MpMemberFilter copyWith({String? search, String? Function()? group, bool? showInactive}) => MpMemberFilter(
        search: search ?? this.search,
        group: group == null ? this.group : group(),
        showInactive: showInactive ?? this.showInactive,
      );
}

final mpMemberFilterProvider =
    StateProvider.autoDispose.family<MpMemberFilter, String>((ref, id) => const MpMemberFilter());

final mpMembersProvider = FutureProvider.autoDispose.family<MpMemberList, String>((ref, programmeId) {
  final f = ref.watch(mpMemberFilterProvider(programmeId));
  return ref.watch(mealProgrammesRepositoryProvider).members(
        programmeId,
        search: f.search,
        group: f.group,
        status: f.showInactive ? null : 'ACTIVE',
      );
});

final mpMemberStatementProvider = FutureProvider.autoDispose.family<MpStatement, String>(
  (ref, memberId) => ref.watch(mealProgrammesRepositoryProvider).statement(memberId),
);
