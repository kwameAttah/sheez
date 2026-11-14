/// Models for the WhatsApp inbox (`/api/whatsapp-inbox`). Plain value classes —
/// every field defaults on read, so an older or newer server never crashes the
/// screen.
library;

enum WaDirection { incoming, outgoing }

enum WaMessageType { text, image, video, audio, document, other }

enum WaMessageStatus { received, queued, sent, delivered, read, failed }

WaMessageType _type(String? v) => switch (v) {
      'TEXT' => WaMessageType.text,
      'IMAGE' => WaMessageType.image,
      'VIDEO' => WaMessageType.video,
      'AUDIO' => WaMessageType.audio,
      'DOCUMENT' => WaMessageType.document,
      _ => WaMessageType.other,
    };

WaMessageStatus _status(String? v) => switch (v) {
      'QUEUED' => WaMessageStatus.queued,
      'SENT' => WaMessageStatus.sent,
      'DELIVERED' => WaMessageStatus.delivered,
      'READ' => WaMessageStatus.read,
      'FAILED' => WaMessageStatus.failed,
      _ => WaMessageStatus.received,
    };

DateTime? _date(dynamic v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;

class WaChat {
  const WaChat({
    required this.id,
    required this.title,
    this.phone,
    this.displayName,
    this.customerId,
    this.customerName,
    this.lastMessageAt,
    this.lastMessageText = '',
    this.lastMessageOutgoing = false,
    this.unreadCount = 0,
    this.hasPhone = true,
  });

  final String id;
  final String title;
  final String? phone;
  final String? displayName;
  final String? customerId;
  final String? customerName;
  final DateTime? lastMessageAt;
  final String lastMessageText;
  final bool lastMessageOutgoing;
  final int unreadCount;

  /// False for a WhatsApp privacy alias: staff can reply, but there is no
  /// number to look up until the sender gives one.
  final bool hasPhone;

  bool get isCustomer => customerId != null;

  factory WaChat.fromJson(Map<String, dynamic> j) => WaChat(
        id: j['id'] as String? ?? '',
        title: j['title'] as String? ?? 'WhatsApp contact',
        phone: j['phone'] as String?,
        displayName: j['displayName'] as String?,
        customerId: j['customerId'] as String?,
        customerName: j['customerName'] as String?,
        lastMessageAt: _date(j['lastMessageAt']),
        lastMessageText: j['lastMessageText'] as String? ?? '',
        lastMessageOutgoing: j['lastMessageDirection'] == 'OUT',
        unreadCount: (j['unreadCount'] as num?)?.toInt() ?? 0,
        hasPhone: j['hasPhone'] as bool? ?? (j['phone'] != null),
      );
}

class WaMedia {
  const WaMedia({required this.mimetype, required this.filename, this.sizeBytes = 0});
  final String mimetype;
  final String filename;
  final int sizeBytes;

  bool get isImage => mimetype.startsWith('image/');

  String get sizeLabel {
    if (sizeBytes <= 0) return '';
    if (sizeBytes < 1024 * 1024) return '${(sizeBytes / 1024).ceil()} KB';
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  factory WaMedia.fromJson(Map<String, dynamic> j) => WaMedia(
        mimetype: j['mimetype'] as String? ?? 'application/octet-stream',
        filename: j['filename'] as String? ?? 'file',
        sizeBytes: (j['sizeBytes'] as num?)?.toInt() ?? 0,
      );
}

class WaMessage {
  const WaMessage({
    required this.id,
    required this.direction,
    this.type = WaMessageType.text,
    this.text = '',
    this.media,
    this.mediaError,
    this.status = WaMessageStatus.received,
    this.sentByName,
    this.viaPhone = false,
    this.errorMessage,
    this.timestamp,
  });

  final String id;
  final WaDirection direction;
  final WaMessageType type;
  final String text;
  final WaMedia? media;

  /// Why an attachment did not arrive (too large, download failed).
  final String? mediaError;
  final WaMessageStatus status;
  final String? sentByName;

  /// Typed on the shop's own phone, not in the app.
  final bool viaPhone;
  final String? errorMessage;
  final DateTime? timestamp;

  bool get isOutgoing => direction == WaDirection.outgoing;

  factory WaMessage.fromJson(Map<String, dynamic> j) => WaMessage(
        id: j['id'] as String? ?? '',
        direction: j['direction'] == 'OUT' ? WaDirection.outgoing : WaDirection.incoming,
        type: _type(j['type'] as String?),
        text: j['text'] as String? ?? '',
        media: j['media'] is Map<String, dynamic>
            ? WaMedia.fromJson(j['media'] as Map<String, dynamic>)
            : null,
        mediaError: j['mediaError'] as String?,
        status: _status(j['status'] as String?),
        sentByName: j['sentByName'] as String?,
        viaPhone: j['viaPhone'] as bool? ?? false,
        errorMessage: j['errorMessage'] as String?,
        timestamp: _date(j['timestamp']),
      );
}

/// The store's own record of whoever is on the other end.
class WaContactCustomer {
  const WaContactCustomer({
    required this.id,
    required this.name,
    this.phone,
    this.email,
    this.totalOrders = 0,
    this.salesCount = 0,
    this.onlineOrdersCount = 0,
    this.tierName,
  });

  final String id;
  final String name;
  final String? phone;
  final String? email;
  final int totalOrders;
  final int salesCount;
  final int onlineOrdersCount;
  final String? tierName;

  factory WaContactCustomer.fromJson(Map<String, dynamic> j) {
    final count = j['_count'];
    final tier = j['tier'];
    return WaContactCustomer(
      id: j['id'] as String? ?? '',
      name: j['name'] as String? ?? '',
      phone: j['phone'] as String?,
      email: j['email'] as String?,
      totalOrders: (j['totalOrders'] as num?)?.toInt() ?? 0,
      salesCount: count is Map ? (count['sales'] as num?)?.toInt() ?? 0 : 0,
      onlineOrdersCount: count is Map ? (count['deliveryOrders'] as num?)?.toInt() ?? 0 : 0,
      tierName: tier is Map ? tier['name'] as String? : null,
    );
  }
}

/// A child (or employee) a guardian pays for on a meal programme.
class WaWard {
  const WaWard({required this.name, required this.group, required this.programmeName, required this.institutionName, this.active = true});
  final String name;
  final String group;
  final String programmeName;
  final String institutionName;
  final bool active;
}

/// The sender as a parent or guardian on the store's meal programmes.
class WaGuardian {
  const WaGuardian({required this.name, this.wards = const []});
  final String name;
  final List<WaWard> wards;

  factory WaGuardian.fromJson(Map<String, dynamic> j) => WaGuardian(
        name: j['name'] as String? ?? '',
        wards: (j['wards'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map((w) => WaWard(
                  name: w['name'] as String? ?? '',
                  group: w['group'] as String? ?? '',
                  programmeName: w['programmeName'] as String? ?? '',
                  institutionName: w['institutionName'] as String? ?? '',
                  active: w['status'] != 'INACTIVE',
                ))
            .toList(),
      );
}

class WaContact {
  const WaContact({required this.chat, this.customer, this.guardian});
  final WaChat chat;
  final WaContactCustomer? customer;

  /// Null when the store has no meal programmes, or the number is no guardian's.
  final WaGuardian? guardian;

  factory WaContact.fromJson(Map<String, dynamic> j) => WaContact(
        chat: WaChat.fromJson(j['chat'] as Map<String, dynamic>? ?? const {}),
        customer: j['customer'] is Map<String, dynamic>
            ? WaContactCustomer.fromJson(j['customer'] as Map<String, dynamic>)
            : null,
        guardian: j['guardian'] is Map<String, dynamic>
            ? WaGuardian.fromJson(j['guardian'] as Map<String, dynamic>)
            : null,
      );
}
