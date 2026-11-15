import '../core/utils/json_utils.dart';

/// A tenant-scoped media asset. Mirrors `../client/src/api/media.ts` `Media`.
/// Tenant isolation is enforced server-side (the `/media` routes run inside the
/// tenant context), so the client never needs to pass a tenant id.
class Media {
  const Media({
    required this.id,
    required this.url,
    required this.filename,
    required this.originalName,
    required this.mimeType,
    required this.size,
    this.folder = 'general',
    this.alt,
    this.width,
    this.height,
    this.uploadedByName,
  });

  final String id;
  final String url;
  final String filename;
  final String originalName;
  final String mimeType;
  final int size;
  final String folder;
  final String? alt;
  final int? width;
  final int? height;
  final String? uploadedByName;

  bool get isImage => mimeType.startsWith('image/');

  String get prettySize {
    if (size <= 0) return '';
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  factory Media.fromJson(Map<String, dynamic> json) {
    final by = json['uploadedBy'];
    return Media(
      id: json['id'].toString(),
      url: (json['url'] ?? '').toString(),
      filename: (json['filename'] ?? '').toString(),
      originalName:
          (json['originalName'] ?? json['filename'] ?? '').toString(),
      mimeType: (json['mimeType'] ?? '').toString(),
      size: (json['size'] as num?)?.toInt() ?? 0,
      folder: (json['folder'] ?? 'general').toString(),
      alt: asStringOrNull(json['alt']),
      width: (json['width'] as num?)?.toInt(),
      height: (json['height'] as num?)?.toInt(),
      uploadedByName:
          by is Map<String, dynamic> ? asStringOrNull(by['name']) : null,
    );
  }
}

/// One place a picture is shown, from `GET /media/usage`. Deleting the picture
/// takes it off every one of these (products, gift packages and logos are
/// cleared by the server; the Showcase banner and menu tiles are left pointing
/// at a file that is gone). [kind] is one of PRODUCT, GIFT_PACKAGE,
/// BRANCH_LOGO, STORE_LOGO, STOREFRONT_BACKGROUND, SHOWCASE_BANNER, MENU_TILE.
class MediaUsagePlace {
  const MediaUsagePlace({required this.kind, required this.name, this.id});

  final String kind;
  final String? id;
  final String name;

  factory MediaUsagePlace.fromJson(Map<String, dynamic> json) => MediaUsagePlace(
        kind: (json['kind'] ?? '').toString(),
        id: asStringOrNull(json['id']),
        name: (json['name'] ?? '').toString(),
      );

  /// Same place reached through two pictures (e.g. two selected copies used
  /// by one product) is listed once.
  String get key => '$kind|${id ?? name}';
}

/// Decode the `data` of `GET /media/usage`: `{ mediaId: [place, …] }`.
Map<String, List<MediaUsagePlace>> parseMediaUsage(dynamic data) {
  final out = <String, List<MediaUsagePlace>>{};
  if (data is! Map) return out;
  data.forEach((id, places) {
    out[id.toString()] = places is List
        ? places
            .whereType<Map>()
            .map((p) => MediaUsagePlace.fromJson(p.cast<String, dynamic>()))
            .toList()
        : const <MediaUsagePlace>[];
  });
  return out;
}
