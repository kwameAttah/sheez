import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/shell/presentation/nav_destinations.dart';
import 'package:foodbase_mobile/src/features/whatsapp_inbox/data/whatsapp_inbox_models.dart';
import 'package:foodbase_mobile/src/features/whatsapp_inbox/data/whatsapp_inbox_repository.dart';
import 'package:foodbase_mobile/src/features/whatsapp_inbox/presentation/whatsapp_inbox_page.dart';
import 'package:foodbase_mobile/src/models/enums.dart';
import 'package:go_router/go_router.dart';

// The WhatsApp inbox screen: the conversation list, the thread and the
// "who is this?" panel, at desktop and phone widths, for someone who can reply,
// someone who can only read, and someone with no access at all.

const _parent = '233241234567';
const _stranger = '233201112223';

final _chats = [
  WaChat.fromJson({
    'id': _parent,
    'title': 'Abena Owusu',
    'phone': '+233241234567',
    'customerId': 'c1',
    'customerName': 'Abena Owusu',
    'lastMessageAt': DateTime.now().toIso8601String(),
    'lastMessageText': 'Thank you, received',
    'lastMessageDirection': 'OUT',
    'unreadCount': 0,
    'hasPhone': true,
  }),
  WaChat.fromJson({
    'id': _stranger,
    'title': 'New Person',
    'phone': '+233201112223',
    'displayName': 'New Person',
    'lastMessageAt': DateTime.now().toIso8601String(),
    'lastMessageText': 'Do you deliver?',
    'lastMessageDirection': 'IN',
    'unreadCount': 3,
    'hasPhone': true,
  }),
];

List<WaMessage> _thread() => [
      WaMessage.fromJson({
        'id': 'm1',
        'direction': 'IN',
        'type': 'TEXT',
        'text': 'Paid for Ama, class 4',
        'status': 'RECEIVED',
        'timestamp': DateTime.now().toIso8601String(),
      }),
      WaMessage.fromJson({
        'id': 'm2',
        'direction': 'IN',
        'type': 'DOCUMENT',
        'text': '',
        'media': {'mimetype': 'application/pdf', 'filename': 'slip.pdf', 'sizeBytes': 204800},
        'status': 'RECEIVED',
        'timestamp': DateTime.now().toIso8601String(),
      }),
      WaMessage.fromJson({
        'id': 'm3',
        'direction': 'IN',
        'type': 'IMAGE',
        'text': '',
        'mediaError': 'File too large',
        'status': 'RECEIVED',
        'timestamp': DateTime.now().toIso8601String(),
      }),
      WaMessage.fromJson({
        'id': 'm4',
        'direction': 'OUT',
        'type': 'TEXT',
        'text': 'Thank you, received',
        'status': 'READ',
        'sentByName': 'Akosua',
        'timestamp': DateTime.now().toIso8601String(),
      }),
      WaMessage.fromJson({
        'id': 'm5',
        'direction': 'OUT',
        'type': 'TEXT',
        'text': 'One more thing',
        'status': 'FAILED',
        'errorMessage': 'number not on WhatsApp',
        'sentByName': 'Akosua',
        'timestamp': DateTime.now().toIso8601String(),
      }),
    ];

class _FakeChats extends WaChatsNotifier {
  @override
  Future<List<WaChat>> build() async => _chats;
  @override
  Future<void> refresh() async {}
}

class _FakeMessages extends WaMessagesNotifier {
  @override
  Future<List<WaMessage>> build(String arg) async => arg == _parent ? _thread() : [];
  @override
  Future<void> refresh() async {}
}

class _FakeRepo implements WhatsappInboxRepository {
  final sentTexts = <String>[];
  final read = <String>[];
  bool failNext = false;

  @override
  Future<void> markRead(String chatId) async => read.add(chatId);

  @override
  Future<WaMessage> sendText(String chatId, String text) async {
    sentTexts.add(text);
    return WaMessage.fromJson({
      'id': 'new-${sentTexts.length}',
      'direction': 'OUT',
      'type': 'TEXT',
      'text': text,
      'status': 'SENT',
      'sentByName': 'Akosua',
      'timestamp': DateTime.now().toIso8601String(),
    });
  }

  @override
  Future<Uint8List> media(String chatId, String messageId) async => Uint8List(0);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

WaContact _contact(String id) => id == _parent
    ? WaContact.fromJson({
        'chat': {'id': _parent, 'title': 'Abena Owusu', 'phone': '+233241234567', 'customerId': 'c1'},
        'customer': {
          'id': 'c1',
          'name': 'Abena Owusu',
          'phone': '0241234567',
          'tier': {'name': 'Gold'},
          '_count': {'sales': 12, 'deliveryOrders': 4},
        },
      })
    : WaContact.fromJson({
        'chat': {'id': id, 'title': 'New Person', 'phone': '+233201112223', 'displayName': 'New Person', 'hasPhone': true},
        'customer': null,
        // Not a customer, but a parent on the store's meal programme.
        'guardian': {
          'name': 'New Person',
          'wards': [
            {'name': 'Ama Owusu', 'group': 'Class 4', 'status': 'ACTIVE', 'programmeName': 'Term 1 lunch', 'institutionName': 'Bright Future School'},
            {'name': 'Kojo Owusu', 'group': 'Class 2', 'status': 'INACTIVE', 'programmeName': 'Term 1 lunch', 'institutionName': 'Bright Future School'},
          ],
        },
      });

Widget _app(_FakeRepo repo, {required Set<String> keys, String start = '/whatsapp'}) {
  final router = GoRouter(
    initialLocation: start,
    routes: [
      GoRoute(path: '/whatsapp', builder: (_, __) => const WhatsappInboxPage()),
      GoRoute(
        path: '/whatsapp/:chatId',
        builder: (_, s) => WhatsappInboxPage(chatId: s.pathParameters['chatId']),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      permissionsProvider.overrideWithValue(Permissions(isAdmin: false, keys: keys)),
      whatsappInboxRepositoryProvider.overrideWithValue(repo),
      waChatsProvider.overrideWith(_FakeChats.new),
      waMessagesProvider.overrideWith(_FakeMessages.new),
      waContactProvider.overrideWith((ref, id) async => _contact(id)),
    ],
    child: MaterialApp.router(routerConfig: router),
  );
}

Future<void> _size(WidgetTester t, double w, double h) async {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

const _full = {'whatsapp_inbox.view', 'whatsapp_inbox.reply', 'customers.create'};

void main() {
  testWidgets('no access: says so and shows no conversations', (t) async {
    await _size(t, 1280, 800);
    await t.pumpWidget(_app(_FakeRepo(), keys: {'customers.view'}));
    await t.pumpAndSettle();
    expect(find.text('You do not have access to the WhatsApp inbox'), findsOneWidget);
    expect(find.text('Abena Owusu'), findsNothing);
  });

  testWidgets('desktop: list, then the thread and who the sender is', (t) async {
    await _size(t, 1280, 800);
    final repo = _FakeRepo();
    await t.pumpWidget(_app(repo, keys: _full));
    await t.pumpAndSettle();

    expect(find.text('Abena Owusu'), findsOneWidget);
    expect(find.text('You: Thank you, received'), findsOneWidget);
    expect(find.text('Do you deliver?'), findsOneWidget);
    expect(find.text('3'), findsOneWidget, reason: 'unread badge');
    expect(find.text('Choose a conversation'), findsOneWidget);

    await t.tap(find.byKey(const Key('wa-chat-$_parent')));
    await t.pumpAndSettle();

    expect(find.text('Paid for Ama, class 4'), findsOneWidget);
    expect(find.text('slip.pdf'), findsOneWidget);
    expect(find.textContaining('200 KB'), findsOneWidget);
    expect(find.text('Attachment not received: File too large'), findsOneWidget);
    expect(find.text('Not sent: number not on WhatsApp'), findsOneWidget);
    expect(repo.read, contains(_parent), reason: 'opening a chat marks it read');

    // Who is this?
    expect(find.text('Customer'), findsOneWidget);
    expect(find.text('Gold'), findsOneWidget);
    expect(find.text('12'), findsOneWidget);
    expect(find.byKey(const Key('wa-save-customer')), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('a reply is sent and appears in the thread', (t) async {
    await _size(t, 1280, 800);
    final repo = _FakeRepo();
    await t.pumpWidget(_app(repo, keys: _full, start: '/whatsapp/$_parent'));
    await t.pumpAndSettle();

    await t.enterText(find.byKey(const Key('wa-composer')), '  We will check and confirm  ');
    await t.tap(find.byKey(const Key('wa-send')));
    await t.pumpAndSettle();

    expect(repo.sentTexts, ['We will check and confirm']);
    expect(find.text('We will check and confirm'), findsOneWidget);
    // An empty message is never sent.
    await t.tap(find.byKey(const Key('wa-send')));
    await t.pumpAndSettle();
    expect(repo.sentTexts.length, 1);
  });

  testWidgets('read-only: no composer and no new-chat button', (t) async {
    await _size(t, 1280, 800);
    await t.pumpWidget(_app(_FakeRepo(), keys: {'whatsapp_inbox.view'}, start: '/whatsapp/$_parent'));
    await t.pumpAndSettle();

    expect(find.byKey(const Key('wa-composer')), findsNothing);
    expect(find.byKey(const Key('wa-new-chat')), findsNothing);
    expect(find.textContaining('You can read this conversation but not reply'), findsOneWidget);
  });

  testWidgets('an unknown sender can be saved as a customer, with the permission', (t) async {
    await _size(t, 1280, 800);
    await t.pumpWidget(_app(_FakeRepo(), keys: _full, start: '/whatsapp/$_stranger'));
    await t.pumpAndSettle();
    expect(find.text('Not a customer yet'), findsOneWidget);
    expect(find.byKey(const Key('wa-save-customer')), findsOneWidget);

    await t.pumpWidget(_app(_FakeRepo(),
        keys: {'whatsapp_inbox.view', 'whatsapp_inbox.reply'}, start: '/whatsapp/$_stranger'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('wa-save-customer')), findsNothing);
  });

  testWidgets('a parent is shown with their wards, even when not a customer', (t) async {
    await _size(t, 1280, 800);
    await t.pumpWidget(_app(_FakeRepo(), keys: _full, start: '/whatsapp/$_stranger'));
    await t.pumpAndSettle();
    expect(find.text('Parent or guardian'), findsOneWidget);
    expect(find.text('Ama Owusu'), findsOneWidget);
    expect(find.text('Class 4 · Bright Future School · Term 1 lunch'), findsOneWidget);
    expect(find.text('Kojo Owusu (left)'), findsOneWidget);
    expect(find.text('They are not in your customer list.'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('phone: the list, then the thread with a way back, no overflow', (t) async {
    await _size(t, 360, 720);
    await t.pumpWidget(_app(_FakeRepo(), keys: _full));
    await t.pumpAndSettle();

    expect(find.text('Abena Owusu'), findsOneWidget);
    expect(find.byKey(const Key('wa-composer')), findsNothing);
    expect(t.takeException(), isNull);

    await t.tap(find.byKey(const Key('wa-chat-$_parent')));
    await t.pumpAndSettle();
    expect(find.text('Paid for Ama, class 4'), findsOneWidget);
    expect(find.byKey(const Key('wa-composer')), findsOneWidget);
    expect(find.byTooltip('Back to conversations'), findsOneWidget);
    expect(t.takeException(), isNull);

    // The contact panel is a sheet on a phone.
    await t.tap(find.byKey(const Key('wa-contact-toggle')));
    await t.pumpAndSettle();
    expect(find.text('Who is this?'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  test('the nav item is hidden until the store has the feature', () {
    expect(kWhatsappInboxPaths, contains('/whatsapp'));
    final keys = {'whatsapp_inbox.view'};
    bool shown(Set<String> hidden) => allDestinationsFor(UserRole.owner, keys, hiddenPaths: hidden)
        .any((d) => d.path == '/whatsapp');
    expect(shown(kWhatsappInboxPaths), isFalse, reason: 'feature off');
    expect(shown(const {}), isTrue, reason: 'feature on, permission held');
    expect(
      allDestinationsFor(UserRole.manager, const {}, hiddenPaths: const {})
          .any((d) => d.path == '/whatsapp'),
      isFalse,
      reason: 'feature on, permission NOT held',
    );
  });

  test('times in the list read like a chat app', () {
    final now = DateTime(2026, 11, 14, 15, 0);
    expect(waShortTime(DateTime(2026, 11, 14, 9, 5), now: now), '09:05');
    expect(waShortTime(DateTime(2026, 11, 12, 9, 5), now: now), 'Thu');
    expect(waShortTime(DateTime(2026, 10, 1, 9, 5), now: now), '1 Oct');
    expect(waShortTime(DateTime.fromMillisecondsSinceEpoch(0), now: now), '',
        reason: 'a chat with no messages yet shows no time');
  });
}
