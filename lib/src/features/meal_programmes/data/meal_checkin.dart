import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';

/// How people check in for a meal. The store picks one method; whichever it
/// picks, the name list stays reachable, so a lost card or an unrecognised
/// finger never means a child goes without lunch.
///
/// No fingerprint or face data is held by this app. A terminal does its own
/// matching and tells the server only the number it knows the person by.

enum CheckInMethod {
  list('LIST', 'Name list', 'Staff tap the name on the list.'),
  photo('PHOTO', 'Photo check', "Staff tap the name, see the person's photo, and confirm it is them."),
  qr('QR', 'QR code', 'Each person carries a printed code. Staff scan it with the camera or a scanner.'),
  card('CARD', 'Card', 'Each person carries a card. A reader plugged into the tablet reads its number.'),
  terminal('TERMINAL', 'Fingerprint or face terminal', 'A terminal at the door recognises the person and records the meal.');

  const CheckInMethod(this.wire, this.label, this.blurb);
  final String wire;
  final String label;
  final String blurb;

  /// Anything unknown, or a build older than a method, reads as the name list.
  static CheckInMethod fromWire(String? v) =>
      CheckInMethod.values.firstWhere((m) => m.wire == v, orElse: () => CheckInMethod.list);

  bool get scans => this == CheckInMethod.qr || this == CheckInMethod.card;
}

/// What a scanner or reader hands over, made comparable: capitals, letters and
/// digits only, and the last part of a link. Mirrors the server's `codeKey`.
String checkInCodeKey(String raw) {
  var s = raw.trim();
  if (RegExp(r'^https?://', caseSensitive: false).hasMatch(s) && s.contains('/')) {
    s = s.substring(s.lastIndexOf('/') + 1);
  }
  return s.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
}

class MemberIdentity {
  const MemberIdentity({this.cardNumber, this.terminalUserId, this.checkInCode, this.hasPhoto = false});
  final String? cardNumber;
  final String? terminalUserId;
  final String? checkInCode;
  final bool hasPhoto;
  factory MemberIdentity.fromJson(Map<String, dynamic> j) => MemberIdentity(
        cardNumber: j['cardNumber'] as String?,
        terminalUserId: j['terminalUserId'] as String?,
        checkInCode: j['checkInCode'] as String?,
        hasPhoto: j['hasPhoto'] == true,
      );
}

class QrCodeEntry {
  const QrCodeEntry({required this.memberId, required this.name, required this.group, required this.code});
  final String memberId;
  final String name;
  final String group;
  final String code;
  factory QrCodeEntry.fromJson(Map<String, dynamic> j) => QrCodeEntry(
        memberId: j['memberId'] as String? ?? '',
        name: j['name'] as String? ?? '',
        group: j['group'] as String? ?? '',
        code: j['code'] as String? ?? '',
      );
}

class CheckInDevice {
  const CheckInDevice({required this.id, required this.name, this.programmeName = '', this.active = true, this.lastSeenAt, this.lastResult, this.key});
  final String id;
  final String name;
  final String programmeName;
  final bool active;
  final DateTime? lastSeenAt;
  final String? lastResult;

  /// Present only in the answer to "add": it is never shown again.
  final String? key;
  factory CheckInDevice.fromJson(Map<String, dynamic> j) => CheckInDevice(
        id: j['id'] as String? ?? '',
        name: j['name'] as String? ?? '',
        programmeName: j['programmeName'] as String? ?? '',
        active: j['active'] != false,
        lastSeenAt: j['lastSeenAt'] is String ? DateTime.tryParse(j['lastSeenAt'] as String)?.toLocal() : null,
        lastResult: j['lastResult'] as String?,
        key: j['key'] as String?,
      );
}

class MealCheckInRepository {
  MealCheckInRepository(this._api);
  final ApiClient _api;
  static const _b = '/meal-programmes';

  static List<Map<String, dynamic>> _maps(dynamic v) =>
      v is List ? v.whereType<Map<String, dynamic>>().toList() : const [];

  Future<CheckInMethod> method() => _api.get<CheckInMethod>(
        '$_b/check-in/settings',
        parse: (d) => CheckInMethod.fromWire((d as Map<String, dynamic>)['method'] as String?),
      );

  Future<void> setMethod(CheckInMethod m) =>
      _api.put<void>('$_b/check-in/settings', body: {'method': m.wire}, parse: (_) {});

  Future<MemberIdentity> identity(String memberId) => _api.get<MemberIdentity>(
        '$_b/members/$memberId/identity',
        parse: (d) => MemberIdentity.fromJson(d as Map<String, dynamic>),
      );

  Future<void> setIdentity(String memberId, {String? cardNumber, String? terminalUserId}) => _api.put<void>(
        '$_b/members/$memberId/identity',
        body: {if (cardNumber != null) 'cardNumber': cardNumber, if (terminalUserId != null) 'terminalUserId': terminalUserId},
        parse: (_) {},
      );

  Future<List<QrCodeEntry>> qrCodes(String programmeId) => _api.get<List<QrCodeEntry>>(
        '$_b/programmes/$programmeId/qr-codes',
        parse: (d) => _maps(d).map(QrCodeEntry.fromJson).toList(),
      );

  Future<void> replaceQr(String memberId) =>
      _api.post<void>('$_b/members/$memberId/qr-code/replace', parse: (_) {});

  Future<Uint8List> photo(String memberId) => _api.getBytes('$_b/members/$memberId/photo');

  Future<void> setPhoto(String memberId, {required Uint8List bytes, required String filename, required String mimeType}) =>
      _api.post<void>(
        '$_b/members/$memberId/photo',
        body: FormData.fromMap({
          'file': MultipartFile.fromBytes(bytes, filename: filename, contentType: DioMediaType.parse(mimeType)),
        }),
        parse: (_) {},
      );

  Future<void> removePhoto(String memberId) => _api.delete('$_b/members/$memberId/photo');

  Future<List<CheckInDevice>> devices() => _api.get<List<CheckInDevice>>(
        '$_b/check-in/devices',
        parse: (d) => _maps(d).map(CheckInDevice.fromJson).toList(),
      );

  Future<CheckInDevice> addDevice({required String name, required String programmeId}) => _api.post<CheckInDevice>(
        '$_b/check-in/devices',
        body: {'name': name, 'programmeId': programmeId},
        parse: (d) => CheckInDevice.fromJson(d as Map<String, dynamic>),
      );

  Future<void> removeDevice(String id) => _api.delete('$_b/check-in/devices/$id');
}

final mealCheckInRepositoryProvider =
    Provider<MealCheckInRepository>((ref) => MealCheckInRepository(ref.watch(apiClientProvider)));

/// The store's method. Not auto-disposed: the serving screen reads it on every
/// open, and it must survive an internet drop once it has been read.
final checkInMethodProvider = FutureProvider<CheckInMethod>(
  (ref) => ref.watch(mealCheckInRepositoryProvider).method(),
);
final memberIdentityProvider = FutureProvider.autoDispose.family<MemberIdentity, String>(
  (ref, id) => ref.watch(mealCheckInRepositoryProvider).identity(id),
);
final memberPhotoProvider = FutureProvider.family<Uint8List, String>(
  (ref, id) => ref.watch(mealCheckInRepositoryProvider).photo(id),
);
final checkInDevicesProvider = FutureProvider.autoDispose<List<CheckInDevice>>(
  (ref) => ref.watch(mealCheckInRepositoryProvider).devices(),
);
