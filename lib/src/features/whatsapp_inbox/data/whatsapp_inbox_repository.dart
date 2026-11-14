import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import 'whatsapp_inbox_models.dart';

/// `/api/whatsapp-inbox` — the store's own WhatsApp number, read and answered
/// inside the app. The whole surface 403s unless platform staff have switched
/// the `whatsapp_inbox` feature on for the store.
class WhatsappInboxRepository {
  WhatsappInboxRepository(this._api);
  final ApiClient _api;

  Future<List<WaChat>> chats({String? search}) => _api.get<List<WaChat>>(
        '/whatsapp-inbox/chats',
        query: {if (search != null && search.isNotEmpty) 'q': search},
        parse: (d) => ((d as Map<String, dynamic>)['items'] as List? ?? const [])
            .map((e) => WaChat.fromJson(e as Map<String, dynamic>))
            .toList(),
      );

  Future<int> unreadChats() => _api.get<int>(
        '/whatsapp-inbox/unread',
        parse: (d) => ((d as Map<String, dynamic>)['unreadChats'] as num?)?.toInt() ?? 0,
      );

  Future<List<WaMessage>> messages(String chatId) => _api.get<List<WaMessage>>(
        '/whatsapp-inbox/chats/$chatId/messages',
        query: const {'limit': 100},
        parse: (d) => ((d as Map<String, dynamic>)['items'] as List? ?? const [])
            .map((e) => WaMessage.fromJson(e as Map<String, dynamic>))
            .toList(),
      );

  Future<void> markRead(String chatId) => _api.post<void>(
        '/whatsapp-inbox/chats/$chatId/read',
        parse: (_) {},
      );

  Future<WaMessage> sendText(String chatId, String text) => _api.post<WaMessage>(
        '/whatsapp-inbox/chats/$chatId/messages',
        body: {'text': text},
        parse: (d) => WaMessage.fromJson(d as Map<String, dynamic>),
      );

  Future<WaMessage> sendFile(
    String chatId, {
    required Uint8List bytes,
    required String filename,
    required String mimeType,
    String caption = '',
  }) {
    final form = FormData.fromMap({
      'file': MultipartFile.fromBytes(
        bytes,
        filename: filename,
        contentType: DioMediaType.parse(mimeType),
      ),
      if (caption.isNotEmpty) 'caption': caption,
    });
    return _api.post<WaMessage>(
      '/whatsapp-inbox/chats/$chatId/media',
      body: form,
      parse: (d) => WaMessage.fromJson(d as Map<String, dynamic>),
    );
  }

  /// An attachment's bytes. There is no public URL for these on purpose — a
  /// payment slip is only ever fetched with the signed-in user's token.
  Future<Uint8List> media(String chatId, String messageId) =>
      _api.getBytes('/whatsapp-inbox/chats/$chatId/messages/$messageId/media');

  Future<WaContact> contact(String chatId) => _api.get<WaContact>(
        '/whatsapp-inbox/chats/$chatId/contact',
        parse: (d) => WaContact.fromJson(d as Map<String, dynamic>),
      );

  Future<WaContact> saveAsCustomer(String chatId, {required String name, String? phone}) =>
      _api.post<WaContact>(
        '/whatsapp-inbox/chats/$chatId/customer',
        body: {'name': name, if (phone != null && phone.isNotEmpty) 'phone': phone},
        parse: (d) => WaContact.fromJson(d as Map<String, dynamic>),
      );

  Future<WaChat> openChat(String phone) => _api.post<WaChat>(
        '/whatsapp-inbox/chats',
        body: {'phone': phone},
        parse: (d) => WaChat.fromJson(d as Map<String, dynamic>),
      );
}

final whatsappInboxRepositoryProvider = Provider<WhatsappInboxRepository>(
  (ref) => WhatsappInboxRepository(ref.watch(apiClientProvider)),
);

/// What the conversation list is filtered by.
final waChatSearchProvider = StateProvider.autoDispose<String>((ref) => '');

/// The conversation list, refreshed while the screen is open. Same shape as the
/// POS online-orders poller: a failed poll keeps the list it has (never a
/// skeleton flash, never an error over good data).
class WaChatsNotifier extends AutoDisposeAsyncNotifier<List<WaChat>> {
  static const pollInterval = Duration(seconds: 8);
  Timer? _timer;

  @override
  Future<List<WaChat>> build() async {
    final search = ref.watch(waChatSearchProvider);
    _timer = Timer.periodic(pollInterval, (_) => _poll(search));
    ref.onDispose(() => _timer?.cancel());
    return ref.read(whatsappInboxRepositoryProvider).chats(search: search);
  }

  Future<void> refresh() => _poll(ref.read(waChatSearchProvider));

  Future<void> _poll(String search) async {
    try {
      final fresh = await ref.read(whatsappInboxRepositoryProvider).chats(search: search);
      state = AsyncData(fresh);
    } catch (_) {
      // Keep what is on screen; the next tick tries again.
    }
  }

  /// Clear a conversation's unread badge at once, without waiting for a poll.
  void markReadLocally(String chatId) {
    final cur = state.valueOrNull;
    if (cur == null) return;
    state = AsyncData([
      for (final c in cur)
        if (c.id == chatId && c.unreadCount > 0)
          WaChat(
            id: c.id,
            title: c.title,
            phone: c.phone,
            displayName: c.displayName,
            customerId: c.customerId,
            customerName: c.customerName,
            lastMessageAt: c.lastMessageAt,
            lastMessageText: c.lastMessageText,
            lastMessageOutgoing: c.lastMessageOutgoing,
            hasPhone: c.hasPhone,
          )
        else
          c,
    ]);
  }
}

final waChatsProvider =
    AsyncNotifierProvider.autoDispose<WaChatsNotifier, List<WaChat>>(WaChatsNotifier.new);

/// One conversation's messages, oldest first, refreshed while it is open.
class WaMessagesNotifier extends AutoDisposeFamilyAsyncNotifier<List<WaMessage>, String> {
  static const pollInterval = Duration(seconds: 5);
  Timer? _timer;

  @override
  Future<List<WaMessage>> build(String arg) async {
    _timer = Timer.periodic(pollInterval, (_) => refresh());
    ref.onDispose(() => _timer?.cancel());
    return ref.read(whatsappInboxRepositoryProvider).messages(arg);
  }

  Future<void> refresh() async {
    try {
      final fresh = await ref.read(whatsappInboxRepositoryProvider).messages(arg);
      state = AsyncData(fresh);
    } catch (_) {
      // Keep the thread on screen.
    }
  }

  /// Show a just-sent message immediately.
  void append(WaMessage m) {
    final cur = state.valueOrNull ?? const <WaMessage>[];
    if (cur.any((x) => x.id == m.id)) return;
    state = AsyncData([...cur, m]);
  }
}

final waMessagesProvider = AsyncNotifierProvider.autoDispose
    .family<WaMessagesNotifier, List<WaMessage>, String>(WaMessagesNotifier.new);

final waContactProvider = FutureProvider.autoDispose.family<WaContact, String>(
  (ref, chatId) => ref.watch(whatsappInboxRepositoryProvider).contact(chatId),
);

/// Attachment bytes, keyed `chatId|messageId`. Kept for the life of the screen
/// so scrolling a thread does not download the same photo again.
final waMediaProvider = FutureProvider.autoDispose.family<Uint8List, String>((ref, key) {
  ref.keepAlive();
  final i = key.indexOf('|');
  return ref
      .watch(whatsappInboxRepositoryProvider)
      .media(key.substring(0, i), key.substring(i + 1));
});

/// Conversations with something unread — the number on the nav item.
final waUnreadProvider = FutureProvider.autoDispose<int>(
  (ref) => ref.watch(whatsappInboxRepositoryProvider).unreadChats(),
);
