import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';

/// How people check in for a meal. The store picks one method; whichever it
/// picks, the name list stays reachable, so a lost card or an unrecognised
/// finger never means a child goes without lunch.
///
/// A terminal does its own matching and tells the server only the number it
/// knows the person by. The scanner app is different: it enrolls faces itself
/// and keeps their templates on the server, so this app only shows whether a
/// person is enrolled and can remove it.

enum CheckInMethod {
  list('LIST', 'Name list', 'Staff tap the name on the list.'),
  photo('PHOTO', 'Photo check', "Staff tap the name, see the person's photo, and confirm it is them."),
  qr('QR', 'QR code', 'Each person carries a printed code. Staff scan it with the camera or a scanner.'),
  card('CARD', 'Card', 'Each person carries a card. A reader plugged into the tablet reads its number.'),
  terminal('TERMINAL', 'Fingerprint or face terminal', 'A terminal at the door recognises the person and records the meal.'),
  bioScanner('BIO_SCANNER', 'Bio-scanner app', "Staff scan the person's face with the scanner app on a phone, and the meal is recorded.");

  const CheckInMethod(this.wire, this.label, this.blurb);
  final String wire;
  final String label;
  final String blurb;

  /// Anything unknown, or a build older than a method, reads as the name list.
  static CheckInMethod fromWire(String? v) =>
      CheckInMethod.values.firstWhere((m) => m.wire == v, orElse: () => CheckInMethod.list);

  bool get scans => this == CheckInMethod.qr || this == CheckInMethod.card;

  /// The meal is recorded somewhere else (a terminal, or the scanner app on a
  /// phone), and the serving screen watches it arrive.
  bool get watched => this == CheckInMethod.terminal || this == CheckInMethod.bioScanner;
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
  const MemberIdentity({this.cardNumber, this.terminalUserId, this.checkInCode, this.hasPhoto = false, this.hasFace = false});
  final String? cardNumber;
  final String? terminalUserId;
  final String? checkInCode;
  final bool hasPhoto;

  /// Their face is enrolled with the scanner app.
  final bool hasFace;
  factory MemberIdentity.fromJson(Map<String, dynamic> j) => MemberIdentity(
        cardNumber: j['cardNumber'] as String?,
        terminalUserId: j['terminalUserId'] as String?,
        checkInCode: j['checkInCode'] as String?,
        hasPhoto: j['hasPhoto'] == true,
        hasFace: j['hasFace'] == true,
      );
}

class QrCodeEntry {
  const QrCodeEntry({
    required this.memberId,
    required this.name,
    required this.group,
    required this.code,
    this.externalId,
    this.parentName,
    this.parentPhone,
    this.sentAt,
    this.sentTo,
    this.key,
    this.enteredByStaff = false,
  });
  final String memberId;
  final String name;
  final String group;

  /// What the card shows: the QR code, or the card number in groups of four.
  final String code;

  /// What a scanner reads (the card number's digits). Null for a QR code.
  final String? key;

  /// A card number staff typed in (a plastic tap card's own), not one we made.
  final bool enteredByStaff;
  final String? externalId;

  /// The main parent, who a WhatsApp send goes to.
  final String? parentName;
  final String? parentPhone;

  /// When THIS code was sent on WhatsApp (a replaced code reads as not sent).
  final DateTime? sentAt;
  final String? sentTo;

  bool get sent => sentAt != null;

  QrCodeEntry copyWith({DateTime? sentAt, String? sentTo}) => QrCodeEntry(
        memberId: memberId,
        name: name,
        group: group,
        code: code,
        externalId: externalId,
        parentName: parentName,
        parentPhone: parentPhone,
        sentAt: sentAt ?? this.sentAt,
        sentTo: sentTo ?? this.sentTo,
        key: key,
        enteredByStaff: enteredByStaff,
      );

  factory QrCodeEntry.fromJson(Map<String, dynamic> j) => QrCodeEntry(
        memberId: j['memberId'] as String? ?? '',
        name: j['name'] as String? ?? '',
        group: j['group'] as String? ?? '',
        code: j['code'] as String? ?? '',
        externalId: j['externalId'] as String?,
        parentName: (j['parentName'] as String?)?.trim().isEmpty == true ? null : j['parentName'] as String?,
        parentPhone: j['parentPhone'] as String?,
        sentAt: j['sentAt'] is String ? DateTime.tryParse(j['sentAt'] as String)?.toLocal() : null,
        sentTo: j['sentTo'] as String?,
        key: j['cardKey'] as String?,
        enteredByStaff: j['minted'] == false,
      );
}

/// Whether QR codes can go out on WhatsApp now. The same anti-ban limits as a
/// campaign: a daily allowance that grows as the number ages, and sending hours.
class QrWhatsappStatus {
  const QrWhatsappStatus({
    this.connected = false,
    this.number,
    this.dailyLimit = 0,
    this.sentToday = 0,
    this.remainingToday = 0,
    this.withinHours = true,
    this.startHour = 8,
    this.endHour = 20,
    this.priceCents = 0,
  });
  final bool connected;
  final String? number;
  final int dailyLimit;
  final int sentToday;
  final int remainingToday;
  final bool withinHours;
  final int startHour;
  final int endHour;
  final int priceCents;

  String get hours => '${startHour.toString().padLeft(2, '0')}:00 to ${endHour.toString().padLeft(2, '0')}:00';

  factory QrWhatsappStatus.fromJson(Map<String, dynamic> j) {
    final h = j['hours'] is Map<String, dynamic> ? j['hours'] as Map<String, dynamic> : const <String, dynamic>{};
    int n(dynamic v, [int d = 0]) => v is num ? v.toInt() : d;
    return QrWhatsappStatus(
      connected: j['connected'] == true,
      number: j['number'] as String?,
      dailyLimit: n(j['dailyLimit']),
      sentToday: n(j['sentToday']),
      remainingToday: n(j['remainingToday']),
      withinHours: j['withinHours'] != false,
      startHour: n(h['start'], 8),
      endHour: n(h['end'], 20),
      priceCents: n(j['priceCents']),
    );
  }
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

  Future<QrWhatsappStatus> whatsappStatus() => _api.get<QrWhatsappStatus>(
        '$_b/qr-codes/whatsapp-status',
        parse: (d) => QrWhatsappStatus.fromJson(d as Map<String, dynamic>),
      );

  /// Everyone's prepaid meal card. Numbers are made on first ask.
  Future<List<QrCodeEntry>> cards(String programmeId) => _api.get<List<QrCodeEntry>>(
        '$_b/programmes/$programmeId/cards',
        parse: (d) => _maps(d).map(QrCodeEntry.fromJson).toList(),
      );

  Future<void> replaceCard(String memberId) =>
      _api.post<void>('$_b/members/$memberId/card/replace', parse: (_) {});

  /// Send one person's meal card (a PNG the app drew) to their main parent.
  Future<({DateTime sentAt, String sentTo})> sendCard(String memberId, Uint8List png) => _send('card/send', memberId, png);

  /// Send one person's QR card (a PNG the app drew) to their main parent.
  Future<({DateTime sentAt, String sentTo})> sendQr(String memberId, Uint8List png) => _send('qr-code/send', memberId, png);

  Future<({DateTime sentAt, String sentTo})> _send(String path, String memberId, Uint8List png) => _api.post(
        '$_b/members/$memberId/$path',
        body: FormData.fromMap({
          'file': MultipartFile.fromBytes(png, filename: 'meal-code.png', contentType: DioMediaType.parse('image/png')),
        }),
        parse: (d) {
          final m = d as Map<String, dynamic>;
          return (
            sentAt: DateTime.tryParse(m['sentAt'] as String? ?? '')?.toLocal() ?? DateTime.now(),
            sentTo: m['sentTo'] as String? ?? '',
          );
        },
      );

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

  /// Remove the face the scanner app enrolled. Enrolling happens in that app.
  Future<void> removeFace(String memberId) => _api.delete('$_b/members/$memberId/face');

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
