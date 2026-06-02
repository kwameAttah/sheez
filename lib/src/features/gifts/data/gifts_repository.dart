import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';

class GiftPackage {
  const GiftPackage({
    required this.id,
    required this.name,
    required this.price,
    required this.isActive,
    required this.itemCount,
    this.image,
    this.description,
  });

  final String id;
  final String name;
  final double price;
  final bool isActive;
  final int itemCount;
  final String? image;
  final String? description;

  factory GiftPackage.fromJson(Map<String, dynamic> json) => GiftPackage(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        price: asDouble(json['price']),
        isActive: asBool(json['isActive'], true),
        itemCount: asMapList(json['items']).length,
        image: asStringOrNull(json['image']),
        description: asStringOrNull(json['description']),
      );
}

/// Port of `../client/src/api/gifts.ts` (gift packages).
class GiftsRepository {
  GiftsRepository(this._api);
  final ApiClient _api;

  Future<Paginated<GiftPackage>> list({int page = 1}) => _api.getPaginated(
        '/gift-packages',
        query: {'page': page, 'limit': 50},
        parseItem: GiftPackage.fromJson,
      );

  Future<GiftPackage> create(
          {required String name, required double price, String? description}) =>
      _api.post<GiftPackage>('/gift-packages',
          body: {
            'name': name,
            'price': price,
            if (description != null && description.isNotEmpty)
              'description': description,
          },
          parse: (d) => GiftPackage.fromJson(d as Map<String, dynamic>));
}

final giftsRepositoryProvider =
    Provider<GiftsRepository>((ref) => GiftsRepository(ref.watch(apiClientProvider)));

final giftPackagesProvider =
    FutureProvider.autoDispose<Paginated<GiftPackage>>(
  (ref) => ref.watch(giftsRepositoryProvider).list(),
);
