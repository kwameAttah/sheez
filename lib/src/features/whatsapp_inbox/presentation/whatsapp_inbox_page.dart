import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../meal_programmes/data/meal_payments.dart';
import '../../roles/data/roles_repository.dart';
import '../data/whatsapp_inbox_models.dart';
import '../data/whatsapp_inbox_repository.dart';

/// The WhatsApp inbox: conversations on the left, the open thread in the
/// middle, and who the sender is on the right. On a phone the three become
/// three steps (list → thread → contact sheet).
///
/// Feature `whatsapp_inbox` (OFF by default); the route wraps this in a
/// `FeatureModuleGate`, and reading needs `whatsapp_inbox.view`.
class WhatsappInboxPage extends ConsumerStatefulWidget {
  const WhatsappInboxPage({super.key, this.chatId});

  /// The open conversation, from `/whatsapp/:chatId`. Null = none open.
  final String? chatId;

  @override
  ConsumerState<WhatsappInboxPage> createState() => _WhatsappInboxPageState();
}

/// Below this the page shows one pane at a time.
const kWaInboxWideBreakpoint = 900.0;

String waErrorText(Object e) =>
    e is ApiException ? e.message : 'Something went wrong. Please try again.';

class _WhatsappInboxPageState extends ConsumerState<WhatsappInboxPage> {
  bool _showContact = true;

  void _open(String id) => context.go('/whatsapp/$id');

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionsProvider);
    if (!perms.can('whatsapp_inbox.view')) {
      return const Scaffold(
        body: EmptyState(
          icon: Icons.lock_outline_rounded,
          title: 'You do not have access to the WhatsApp inbox',
          message: 'Ask the store owner to give your role access on the Roles page.',
        ),
      );
    }
    final canReply = perms.can('whatsapp_inbox.reply');
    final chatId = widget.chatId;

    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= kWaInboxWideBreakpoint;
        if (!wide) {
          return chatId == null
              ? Scaffold(
                  appBar: AppBar(title: const Text('WhatsApp inbox')),
                  body: _ChatList(selectedId: null, onOpen: _open, canReply: canReply),
                )
              : _ThreadPane(
                  key: ValueKey('thread-$chatId'),
                  chatId: chatId,
                  canReply: canReply,
                  standalone: true,
                  onContact: () => _showContactSheet(chatId),
                );
        }
        return Scaffold(
          appBar: AppBar(title: const Text('WhatsApp inbox')),
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 340,
                child: _ChatList(selectedId: chatId, onOpen: _open, canReply: canReply),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: chatId == null
                    ? const EmptyState(
                        icon: Icons.forum_outlined,
                        title: 'Choose a conversation',
                        message: 'Messages sent to your WhatsApp number appear on the left.',
                      )
                    : _ThreadPane(
                        key: ValueKey('thread-$chatId'),
                        chatId: chatId,
                        canReply: canReply,
                        standalone: false,
                        onContact: () => setState(() => _showContact = !_showContact),
                      ),
              ),
              if (chatId != null && _showContact && c.maxWidth >= 1180) ...[
                const VerticalDivider(width: 1),
                SizedBox(width: 300, child: _ContactPanel(chatId: chatId)),
              ],
            ],
          ),
        );
      },
    );
  }

  void _showContactSheet(String chatId) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.7,
        child: _ContactPanel(chatId: chatId),
      ),
    );
  }
}

// ── Conversation list ───────────────────────────────────────────────────────

class _ChatList extends ConsumerStatefulWidget {
  const _ChatList({required this.selectedId, required this.onOpen, required this.canReply});
  final String? selectedId;
  final ValueChanged<String> onOpen;
  final bool canReply;

  @override
  ConsumerState<_ChatList> createState() => _ChatListState();
}

class _ChatListState extends ConsumerState<_ChatList> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _newChat() async {
    final phone = await showDialog<String>(
      context: context,
      builder: (_) => const _PhoneDialog(),
    );
    if (phone == null || !mounted) return;
    try {
      final chat = await ref.read(whatsappInboxRepositoryProvider).openChat(phone);
      await ref.read(waChatsProvider.notifier).refresh();
      if (mounted) widget.onOpen(chat.id);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(waErrorText(e))));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final chats = ref.watch(waChatsProvider);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('wa-search'),
                  controller: _search,
                  textInputAction: TextInputAction.search,
                  decoration: const InputDecoration(
                    hintText: 'Search name or number',
                    prefixIcon: Icon(Icons.search_rounded),
                    isDense: true,
                  ),
                  onChanged: (v) => ref.read(waChatSearchProvider.notifier).state = v.trim(),
                ),
              ),
              if (widget.canReply) ...[
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  key: const Key('wa-new-chat'),
                  tooltip: 'Message a new number',
                  onPressed: _newChat,
                  icon: const Icon(Icons.add_comment_outlined),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: AsyncValueView<List<WaChat>>(
            value: chats,
            onRetry: () => ref.invalidate(waChatsProvider),
            isEmpty: (l) => l.isEmpty,
            empty: EmptyState(
              icon: Icons.forum_outlined,
              title: _search.text.isEmpty ? 'No conversations yet' : 'No conversation matches',
              message: _search.text.isEmpty
                  ? 'When a customer messages your WhatsApp number, it shows here.'
                  : 'Try a different name or number.',
            ),
            data: (list) => RefreshIndicator(
              onRefresh: () => ref.read(waChatsProvider.notifier).refresh(),
              child: ListView.separated(
                itemCount: list.length,
                separatorBuilder: (_, __) => const Divider(height: 1, indent: 68),
                itemBuilder: (_, i) => _ChatTile(
                  chat: list[i],
                  selected: list[i].id == widget.selectedId,
                  onTap: () => widget.onOpen(list[i].id),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

String waShortTime(DateTime? t, {DateTime? now}) {
  if (t == null || t.year < 2000) return '';
  final n = now ?? DateTime.now();
  final sameDay = t.year == n.year && t.month == n.month && t.day == n.day;
  if (sameDay) return DateFormat.Hm().format(t);
  if (n.difference(t).inDays < 6) return DateFormat.E().format(t);
  return DateFormat('d MMM').format(t);
}

class _ChatTile extends StatelessWidget {
  const _ChatTile({required this.chat, required this.selected, required this.onTap});
  final WaChat chat;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final unread = chat.unreadCount > 0;
    final initial = chat.title.trim().isEmpty ? '?' : chat.title.trim()[0].toUpperCase();
    return Material(
      color: selected ? AppColors.sage50 : Colors.transparent,
      child: InkWell(
        key: Key('wa-chat-${chat.id}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              CircleAvatar(
                radius: 22,
                backgroundColor: chat.isCustomer ? AppColors.sage100 : AppColors.charcoal100,
                foregroundColor: chat.isCustomer ? AppColors.sage700 : AppColors.charcoal700,
                child: Text(initial, style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            chat.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: unread ? FontWeight.w700 : FontWeight.w600,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          waShortTime(chat.lastMessageAt),
                          style: TextStyle(
                            fontSize: 12,
                            color: unread ? AppColors.sage600 : AppColors.charcoal500,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            chat.lastMessageText.isEmpty
                                ? 'No messages yet'
                                : '${chat.lastMessageOutgoing ? 'You: ' : ''}${chat.lastMessageText}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              color: unread ? AppColors.charcoal900 : AppColors.charcoal500,
                            ),
                          ),
                        ),
                        if (unread) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppColors.sage500,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              chat.unreadCount > 99 ? '99+' : '${chat.unreadCount}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PhoneDialog extends StatefulWidget {
  const _PhoneDialog();
  @override
  State<_PhoneDialog> createState() => _PhoneDialogState();
}

class _PhoneDialogState extends State<_PhoneDialog> {
  final _c = TextEditingController();
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Message a new number'),
      content: TextField(
        controller: _c,
        autofocus: true,
        keyboardType: TextInputType.phone,
        decoration: const InputDecoration(labelText: 'Phone number', hintText: '024 123 4567'),
        onSubmitted: (v) => Navigator.pop(context, v.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            final v = _c.text.trim();
            if (v.length >= 6) Navigator.pop(context, v);
          },
          child: const Text('Open chat'),
        ),
      ],
    );
  }
}

// ── Thread ──────────────────────────────────────────────────────────────────

class _ThreadPane extends ConsumerStatefulWidget {
  const _ThreadPane({
    super.key,
    required this.chatId,
    required this.canReply,
    required this.standalone,
    required this.onContact,
  });

  final String chatId;
  final bool canReply;

  /// True on a phone, where the thread is the whole screen and needs its own
  /// app bar and a way back to the list.
  final bool standalone;
  final VoidCallback onContact;

  @override
  ConsumerState<_ThreadPane> createState() => _ThreadPaneState();
}

class _ThreadPaneState extends ConsumerState<_ThreadPane> {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  bool _sending = false;
  int _seen = -1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _markRead());
  }

  @override
  void dispose() {
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _markRead() async {
    if (!mounted) return;
    ref.read(waChatsProvider.notifier).markReadLocally(widget.chatId);
    try {
      await ref.read(whatsappInboxRepositoryProvider).markRead(widget.chatId);
    } catch (_) {
      // The badge clears on the next successful open; nothing to tell the user.
    }
  }

  void _toBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _fail(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(waErrorText(e))));
  }

  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final m = await ref.read(whatsappInboxRepositoryProvider).sendText(widget.chatId, text);
      _text.clear();
      ref.read(waMessagesProvider(widget.chatId).notifier).append(m);
    } catch (e) {
      // The server keeps a refused message in the thread as "Not sent"; pull it
      // in so the failure is visible where the message would have been.
      await ref.read(waMessagesProvider(widget.chatId).notifier).refresh();
      _fail(e);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _attach() async {
    if (_sending) return;
    final res = await FilePicker.platform.pickFiles(
      withData: true,
      type: FileType.custom,
      allowedExtensions: kWaSendableExtensions.keys.toList(),
    );
    final picked = res?.files.single;
    final bytes = picked?.bytes;
    if (picked == null || bytes == null || !mounted) return;
    if (bytes.length > 8 * 1024 * 1024) {
      _fail(ApiException('That file is larger than 8MB'));
      return;
    }
    final ext = (picked.extension ?? '').toLowerCase();
    final mime = kWaSendableExtensions[ext];
    if (mime == null) {
      _fail(ApiException('That file type cannot be sent.'));
      return;
    }
    setState(() => _sending = true);
    try {
      final m = await ref.read(whatsappInboxRepositoryProvider).sendFile(
            widget.chatId,
            bytes: bytes,
            filename: picked.name,
            mimeType: mime,
            caption: _text.text.trim(),
          );
      _text.clear();
      ref.read(waMessagesProvider(widget.chatId).notifier).append(m);
    } catch (e) {
      await ref.read(waMessagesProvider(widget.chatId).notifier).refresh();
      _fail(e);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final messages = ref.watch(waMessagesProvider(widget.chatId));
    final chat = ref
        .watch(waChatsProvider)
        .valueOrNull
        ?.where((c) => c.id == widget.chatId)
        .firstOrNull;
    final title = chat?.title ?? 'Conversation';
    final subtitle = chat == null
        ? null
        : (chat.phone ?? 'Number hidden by WhatsApp');

    // New messages (ours or theirs) bring the thread to the bottom, and reading
    // them clears the badge.
    final count = messages.valueOrNull?.length ?? -1;
    if (count != _seen) {
      final grew = _seen >= 0 && count > _seen;
      _seen = count;
      _toBottom();
      if (grew) WidgetsBinding.instance.addPostFrameCallback((_) => _markRead());
    }

    final body = Column(
      children: [
        if (!widget.standalone)
          _ThreadHeader(title: title, subtitle: subtitle, onContact: widget.onContact),
        Expanded(
          child: ColoredBox(
            color: AppColors.cream100,
            child: AsyncValueView<List<WaMessage>>(
              value: messages,
              onRetry: () => ref.invalidate(waMessagesProvider(widget.chatId)),
              isEmpty: (l) => l.isEmpty,
              empty: const EmptyState(
                icon: Icons.chat_bubble_outline_rounded,
                title: 'No messages yet',
                message: 'Send the first message below.',
              ),
              data: (list) => ListView.builder(
                controller: _scroll,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                itemCount: list.length,
                itemBuilder: (_, i) {
                  final m = list[i];
                  final prev = i == 0 ? null : list[i - 1];
                  final newDay = prev == null || !_sameDay(prev.timestamp, m.timestamp);
                  return Column(
                    children: [
                      if (newDay) _DayChip(m.timestamp),
                      _Bubble(chatId: widget.chatId, message: m),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
        if (widget.canReply)
          _Composer(controller: _text, sending: _sending, onSend: _send, onAttach: _attach)
        else
          const _ReadOnlyBar(),
      ],
    );

    if (!widget.standalone) return body;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Back to conversations',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => context.go('/whatsapp'),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (subtitle != null)
              Text(
                subtitle,
                style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
          ],
        ),
        actions: [
          IconButton(
            key: const Key('wa-contact-toggle'),
            tooltip: 'Who is this?',
            onPressed: widget.onContact,
            icon: const Icon(Icons.person_search_outlined),
          ),
        ],
      ),
      body: SafeArea(child: body),
    );
  }
}

bool _sameDay(DateTime? a, DateTime? b) =>
    a != null && b != null && a.year == b.year && a.month == b.month && a.day == b.day;

/// What staff may attach, by extension → MIME type. Mirrors the server's list.
const kWaSendableExtensions = <String, String>{
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'webp': 'image/webp',
  'gif': 'image/gif',
  'pdf': 'application/pdf',
  'txt': 'text/plain',
  'csv': 'text/csv',
  'doc': 'application/msword',
  'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls': 'application/vnd.ms-excel',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'mp3': 'audio/mpeg',
  'ogg': 'audio/ogg',
  'm4a': 'audio/mp4',
};

class _ThreadHeader extends StatelessWidget {
  const _ThreadHeader({required this.title, required this.subtitle, required this.onContact});
  final String title;
  final String? subtitle;
  final VoidCallback onContact;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: AppColors.charcoal100)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
                  ),
              ],
            ),
          ),
          IconButton(
            key: const Key('wa-contact-toggle'),
            tooltip: 'Who is this?',
            onPressed: onContact,
            icon: const Icon(Icons.person_search_outlined),
          ),
        ],
      ),
    );
  }
}

class _DayChip extends StatelessWidget {
  const _DayChip(this.day);
  final DateTime? day;

  @override
  Widget build(BuildContext context) {
    if (day == null) return const SizedBox.shrink();
    final now = DateTime.now();
    final label = _sameDay(day, now)
        ? 'Today'
        : _sameDay(day, now.subtract(const Duration(days: 1)))
            ? 'Yesterday'
            : DateFormat('EEE d MMM yyyy').format(day!);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        decoration: BoxDecoration(
          color: AppColors.cream300,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(label, style: const TextStyle(fontSize: 12, color: AppColors.charcoal700)),
      ),
    );
  }
}

class _Bubble extends ConsumerWidget {
  const _Bubble({required this.chatId, required this.message});
  final String chatId;
  final WaMessage message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final m = message;
    final out = m.isOutgoing;
    final failed = m.status == WaMessageStatus.failed;
    final maxW = (MediaQuery.sizeOf(context).width * 0.72).clamp(220.0, 460.0);
    return Align(
      alignment: out ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        key: Key('wa-msg-${m.id}'),
        margin: const EdgeInsets.symmetric(vertical: 3),
        constraints: BoxConstraints(maxWidth: maxW),
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
        decoration: BoxDecoration(
          color: failed
              ? const Color(0xFFFBE9E9)
              : out
                  ? AppColors.sage100
                  : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: failed ? AppColors.danger : AppColors.charcoal100),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (m.media != null) _Attachment(chatId: chatId, message: m),
            if (m.media == null && m.mediaError != null)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.broken_image_outlined, size: 18, color: AppColors.charcoal500),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      'Attachment not received: ${m.mediaError}',
                      style: const TextStyle(
                        fontSize: 13,
                        fontStyle: FontStyle.italic,
                        color: AppColors.charcoal600,
                      ),
                    ),
                  ),
                ],
              ),
            if (!out &&
                m.media != null &&
                ref.watch(permissionsProvider).can('meal_programmes.finance') &&
                ref.watch(mealProgrammesEntitledProvider))
              // A slip from someone who is not on a list yet does not reach the
              // payment claims by itself; this puts it there.
              TextButton.icon(
                key: Key('wa-claim-${m.id}'),
                style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  try {
                    await ref.read(mealPaymentsRepositoryProvider).claimFromMessage(chatId, m.id);
                    messenger.showSnackBar(const SnackBar(content: Text('Added to the slips to check')));
                  } catch (e) {
                    messenger.showSnackBar(SnackBar(content: Text(waErrorText(e))));
                  }
                },
                icon: const Icon(Icons.receipt_long_outlined, size: 16),
                label: const Text('Add to payment slips'),
              ),
            if (m.text.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(top: m.media != null ? 6 : 0),
                child: SelectableText(m.text, style: const TextStyle(fontSize: 15, height: 1.3)),
              ),
            const SizedBox(height: 3),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (out && (m.sentByName != null || m.viaPhone))
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Text(
                      m.viaPhone ? 'From the phone' : m.sentByName!,
                      style: const TextStyle(fontSize: 11, color: AppColors.charcoal500),
                    ),
                  ),
                Text(
                  m.timestamp == null ? '' : DateFormat.Hm().format(m.timestamp!),
                  style: const TextStyle(fontSize: 11, color: AppColors.charcoal500),
                ),
                if (out) ...[const SizedBox(width: 4), _StatusTick(m.status)],
              ],
            ),
            if (failed)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Not sent${m.errorMessage == null ? '' : ': ${m.errorMessage}'}',
                  style: const TextStyle(fontSize: 12, color: AppColors.danger),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The state of a reply. Never colour alone: each state is a different icon,
/// and each has a tooltip that says it in words.
class _StatusTick extends StatelessWidget {
  const _StatusTick(this.status);
  final WaMessageStatus status;

  @override
  Widget build(BuildContext context) {
    final (IconData icon, Color color, String label) = switch (status) {
      WaMessageStatus.queued => (Icons.schedule_rounded, AppColors.charcoal500, 'Sending'),
      WaMessageStatus.sent => (Icons.check_rounded, AppColors.charcoal500, 'Sent'),
      WaMessageStatus.delivered => (Icons.done_all_rounded, AppColors.charcoal500, 'Delivered'),
      WaMessageStatus.read => (Icons.done_all_rounded, const Color(0xFF1E7BD8), 'Read'),
      WaMessageStatus.failed => (Icons.error_outline_rounded, AppColors.danger, 'Not sent'),
      WaMessageStatus.received => (Icons.check_rounded, AppColors.charcoal500, 'Received'),
    };
    return Tooltip(
      message: label,
      child: Icon(icon, size: 15, color: color, semanticLabel: label),
    );
  }
}

class _Attachment extends ConsumerWidget {
  const _Attachment({required this.chatId, required this.message});
  final String chatId;
  final WaMessage message;

  String get _key => '$chatId|${message.id}';

  Future<void> _save(BuildContext context, WidgetRef ref) async {
    final media = message.media!;
    try {
      final bytes = await ref.read(waMediaProvider(_key).future);
      await Share.shareXFiles(
        [XFile.fromData(bytes, name: media.filename, mimeType: media.mimetype)],
        fileNameOverrides: [media.filename],
      );
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(waErrorText(e))));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final media = message.media!;
    if (!media.isImage) {
      return InkWell(
        onTap: () => _save(context, ref),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                message.type == WaMessageType.audio
                    ? Icons.mic_none_rounded
                    : Icons.insert_drive_file_outlined,
                color: AppColors.charcoal700,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      media.filename,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                    ),
                    Text(
                      [media.sizeLabel, 'Tap to download'].where((s) => s.isNotEmpty).join(' · '),
                      style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    final bytes = ref.watch(waMediaProvider(_key));
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: bytes.when(
        loading: () => const SizedBox(
          width: 220,
          height: 160,
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ),
        error: (_, __) => SizedBox(
          width: 220,
          height: 80,
          child: Center(
            child: TextButton.icon(
              onPressed: () => ref.invalidate(waMediaProvider(_key)),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Photo did not load. Retry'),
            ),
          ),
        ),
        data: (b) => InkWell(
          onTap: () => _showImage(context, ref, b),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: Image.memory(b, fit: BoxFit.cover, gaplessPlayback: true),
          ),
        ),
      ),
    );
  }

  void _showImage(BuildContext context, WidgetRef ref, Uint8List bytes) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: InteractiveViewer(child: Image.memory(bytes))),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton.icon(
                    onPressed: () => _save(context, ref),
                    icon: const Icon(Icons.download_rounded),
                    label: const Text('Download'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: const Text('Close'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.sending,
    required this.onSend,
    required this.onAttach,
  });
  final TextEditingController controller;
  final bool sending;
  final VoidCallback onSend;
  final VoidCallback onAttach;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: AppColors.charcoal100)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          IconButton(
            key: const Key('wa-attach'),
            tooltip: 'Attach a file',
            onPressed: sending ? null : onAttach,
            icon: const Icon(Icons.attach_file_rounded),
          ),
          Expanded(
            child: TextField(
              key: const Key('wa-composer'),
              controller: controller,
              minLines: 1,
              maxLines: 5,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'Type a message', isDense: true),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            key: const Key('wa-send'),
            tooltip: 'Send',
            onPressed: sending ? null : onSend,
            icon: sending
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.send_rounded),
          ),
        ],
      ),
    );
  }
}

class _ReadOnlyBar extends StatelessWidget {
  const _ReadOnlyBar();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      color: AppColors.charcoal50,
      child: const Text(
        'You can read this conversation but not reply. Ask the store owner for reply access.',
        style: TextStyle(fontSize: 13, color: AppColors.charcoal600),
      ),
    );
  }
}

// ── Who is this? ────────────────────────────────────────────────────────────

class _ContactPanel extends ConsumerWidget {
  const _ContactPanel({required this.chatId});
  final String chatId;

  Future<void> _save(BuildContext context, WidgetRef ref, WaChat chat) async {
    final result = await showDialog<(String, String?)>(
      context: context,
      builder: (_) => _SaveCustomerDialog(
        initialName: chat.displayName ?? '',
        askPhone: !chat.hasPhone,
      ),
    );
    if (result == null) return;
    try {
      await ref
          .read(whatsappInboxRepositoryProvider)
          .saveAsCustomer(chatId, name: result.$1, phone: result.$2);
      ref.invalidate(waContactProvider(chatId));
      await ref.read(waChatsProvider.notifier).refresh();
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(waErrorText(e))));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final contact = ref.watch(waContactProvider(chatId));
    final canCreate = ref.watch(permissionsProvider).can('customers.create');
    return AsyncValueView<WaContact>(
      value: contact,
      onRetry: () => ref.invalidate(waContactProvider(chatId)),
      data: (c) {
        final customer = c.customer;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'Who is this?',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 8),
            Text(
              customer?.name ?? c.chat.displayName ?? 'Unknown contact',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            SelectableText(
              c.chat.phone ?? 'Number hidden by WhatsApp',
              style: const TextStyle(fontSize: 14, color: AppColors.charcoal600),
            ),
            const SizedBox(height: 12),
            if (c.guardian != null) ...[
              const Align(
                alignment: Alignment.centerLeft,
                child: StatusChip('Parent or guardian', tone: StatusTone.brand, icon: Icons.family_restroom_outlined),
              ),
              const SizedBox(height: 8),
              for (final w in c.guardian!.wards)
                Padding(
                  key: Key('wa-ward-${w.name}'),
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        w.active ? w.name : '${w.name} (left)',
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                      Text(
                        [w.group, w.institutionName, w.programmeName].where((x) => x.isNotEmpty).join(' · '),
                        style: const TextStyle(fontSize: 13, color: AppColors.charcoal600),
                      ),
                    ],
                  ),
                ),
              const Divider(height: 24),
            ],
            if (customer != null) ...[
              const Align(
                alignment: Alignment.centerLeft,
                child: StatusChip('Customer', tone: StatusTone.success, icon: Icons.verified_outlined),
              ),
              const SizedBox(height: 16),
              if (customer.tierName != null) _Fact('Tier', customer.tierName!),
              _Fact('Till sales', '${customer.salesCount}'),
              _Fact('Online orders', '${customer.onlineOrdersCount}'),
              if (customer.email != null && customer.email!.isNotEmpty) _Fact('Email', customer.email!),
            ] else ...[
              const Align(
                alignment: Alignment.centerLeft,
                child: StatusChip('Not a customer yet'),
              ),
              const SizedBox(height: 12),
              Text(
                c.guardian != null
                    ? 'They are not in your customer list.'
                    : c.chat.hasPhone
                    ? 'This number does not match any customer.'
                    : 'WhatsApp is hiding this person\'s number. Ask them for it to look them up.',
                style: const TextStyle(fontSize: 13, color: AppColors.charcoal600),
              ),
              if (canCreate) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  key: const Key('wa-save-customer'),
                  onPressed: () => _save(context, ref, c.chat),
                  icon: const Icon(Icons.person_add_alt_1_outlined),
                  label: const Text('Save as customer'),
                ),
              ],
            ],
          ],
        );
      },
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: const TextStyle(fontSize: 14, color: AppColors.charcoal600)),
          ),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

class _SaveCustomerDialog extends StatefulWidget {
  const _SaveCustomerDialog({required this.initialName, required this.askPhone});
  final String initialName;
  final bool askPhone;

  @override
  State<_SaveCustomerDialog> createState() => _SaveCustomerDialogState();
}

class _SaveCustomerDialogState extends State<_SaveCustomerDialog> {
  late final _name = TextEditingController(text: widget.initialName);
  final _phone = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    final phone = _phone.text.trim();
    if (name.isEmpty) return;
    if (widget.askPhone && phone.length < 6) return;
    Navigator.pop(context, (name, widget.askPhone ? phone : null));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Save as customer'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const Key('wa-customer-name'),
            controller: _name,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Name'),
          ),
          if (widget.askPhone) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _phone,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                labelText: 'Phone number',
                helperText: 'WhatsApp is hiding it, so type the number they gave you.',
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _submit, child: const Text('Save')),
      ],
    );
  }
}
