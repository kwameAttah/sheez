import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../models/media.dart';

/// Port of `../client/src/api/media.ts`. All endpoints run inside the tenant
/// context server-side, so media is isolated per tenant automatically.
class MediaRepository {
  MediaRepository(this._api);
  final ApiClient _api;

  Future<Paginated<Media>> list({String? search, int page = 1, int limit = 60}) =>
      _api.getPaginated<Media>(
        '/media',
        query: {
          if (search != null && search.isNotEmpty) 'search': search,
          'page': page,
          'limit': limit,
        },
        parseItem: Media.fromJson,
      );

  /// Upload a file's bytes to the tenant's media library.
  Future<Media> upload(
    Uint8List bytes,
    String filename, {
    String? mimeType,
    String? folder,
    String? alt,
    // Platform staff: upload into a specific store's media (per-request
    // x-acting-tenant), e.g. a top-up proof for a store other than the one
    // being globally managed.
    String? forTenant,
  }) {
    final form = FormData.fromMap({
      'file': MultipartFile.fromBytes(
        bytes,
        filename: filename,
        contentType: mimeType != null ? DioMediaType.parse(mimeType) : null,
      ),
      if (folder != null && folder.isNotEmpty) 'folder': folder,
      if (alt != null && alt.isNotEmpty) 'alt': alt,
    });
    return _api.post<Media>(
      '/media/upload',
      body: form,
      headers: (forTenant != null && forTenant.isNotEmpty)
          ? {'x-acting-tenant': forTenant}
          : null,
      parse: (d) => Media.fromJson(d as Map<String, dynamic>),
    );
  }

  Future<void> deleteMedia(String id) => _api.delete('/media/$id');

  /// Where each picture is shown, keyed by media id: products, logos, the
  /// Showcase banner, online menu tiles. Read before a delete so the confirm
  /// can say what the delete will take the picture off. Chunked to the
  /// server's 100-id cap so a large selection still gets one answer.
  Future<Map<String, List<MediaUsagePlace>>> usage(List<String> ids) async {
    const chunk = 100;
    final out = <String, List<MediaUsagePlace>>{};
    for (var i = 0; i < ids.length; i += chunk) {
      final part = await _api.get<Map<String, List<MediaUsagePlace>>>(
        '/media/usage',
        query: {'ids': ids.skip(i).take(chunk).join(',')},
        parse: parseMediaUsage,
      );
      out.addAll(part);
    }
    return out;
  }
}

final mediaRepositoryProvider = Provider<MediaRepository>(
  (ref) => MediaRepository(ref.watch(apiClientProvider)),
);

/// Current media search query (client state).
final mediaSearchProvider = StateProvider.autoDispose<String>((ref) => '');

/// Current 1-based page for the media grid. Reset to 1 when the search changes.
final mediaPageProvider = StateProvider.autoDispose<int>((ref) => 1);

final mediaListProvider = FutureProvider.autoDispose<Paginated<Media>>((ref) {
  final search = ref.watch(mediaSearchProvider);
  final page = ref.watch(mediaPageProvider);
  return ref.watch(mediaRepositoryProvider).list(search: search, page: page);
});
