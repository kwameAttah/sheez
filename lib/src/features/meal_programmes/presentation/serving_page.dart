import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../roles/data/roles_repository.dart';
import '../data/meal_checkin.dart';
import '../data/meal_programmes_models.dart';
import '../data/meal_programmes_repository.dart';
import '../data/meal_serving.dart';
import 'check_in_pages.dart';
import 'meal_programmes_page.dart';

/// "Serve meals": the live programmes, each with a way into its serving list.
/// This is all a person with only the serve permission ever sees.
class ServeHomePage extends ConsumerWidget {
  const ServeHomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perms = ref.watch(permissionsProvider);
    if (!perms.can('meal_programmes.serve') &&
        !perms.can('meal_programmes.view')) {
      return const Scaffold(
        body: EmptyState(
          icon: Icons.lock_outline_rounded,
          title: 'You do not have access to the serving list',
          message:
              'Ask the store owner to give your role access on the Roles page.',
        ),
      );
    }
    final list = ref.watch(mpInstitutionsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Serve meals')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 700),
            child: AsyncValueView<List<MpInstitution>>(
              value: list,
              onRetry: () => ref.invalidate(mpInstitutionsProvider),
              data: (items) {
                final live = [
                  for (final i in items)
                    for (final p in i.programmes)
                      if (p.isLive) p,
                ];
                if (live.isEmpty) {
                  return const EmptyState(
                    icon: Icons.restaurant_outlined,
                    title: 'No programme is live yet',
                    message: 'A programme appears here once it has gone live.',
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: live.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 12),
                  itemBuilder: (_, i) => AppCard(
                    onTap: () => context.go('/meal-serving/${live[i].id}'),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.restaurant_outlined,
                          color: AppColors.sage600,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                live[i].name,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                live[i].institutionName,
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: AppColors.charcoal500,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Icon(
                          Icons.chevron_right_rounded,
                          color: AppColors.charcoal400,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// The serving list for one programme: pick the day and the meal, find the
/// child, press Serve. Works through an internet drop once it has loaded.
class ServingPage extends ConsumerStatefulWidget {
  const ServingPage({super.key, required this.programmeId, this.now});
  final String programmeId;

  /// Test seam for "today".
  final DateTime? now;

  @override
  ConsumerState<ServingPage> createState() => _ServingPageState();
}

class _ServingPageState extends ConsumerState<ServingPage> {
  late DateTime _day = widget.now ?? DateTime.now();
  String? _slotId;
  String? _group;
  String _search = '';

  /// Photo check only: show people as cards with a large photo (the default),
  /// or as the list. Staff with a long queue may prefer the list.
  bool _cards = true;

  /// The list shows who is still to be served (the default) or who has been.
  /// A person served leaves the first and appears in the second, where a
  /// mistake can still be undone.
  bool _showServed = false;

  /// "member|date|slot" for everyone tapped on this device. Keeps a person out
  /// of "To serve" between the queue sending their meal and the refreshed list
  /// showing it, so they never flash back onto the list. A refused meal or an
  /// undo takes them out of here again.
  final Set<String> _tapped = {};

  // Scanning (QR code or card). The field keeps the focus, because a card
  // reader or a handheld scanner types into whatever is focused.
  final _scanCtl = TextEditingController();
  final _scanFocus = FocusNode();
  ({String text, bool ok})? _lastScan;

  @override
  void dispose() {
    _scanCtl.dispose();
    _scanFocus.dispose();
    super.dispose();
  }

  /// A code was read. It is matched against the list this device already
  /// holds, then recorded through the same queue a tap uses, so scanning works
  /// through an internet drop exactly as tapping does.
  void _scanned(String raw, MpProgramme p, ServeRegister register, String slotId, List<ServeEvent> waiting) {
    final key = checkInCodeKey(raw);
    _scanCtl.clear();
    _scanFocus.requestFocus();
    if (key.isEmpty) return;
    final row = register.rows.where((r) => r.codes.contains(key)).firstOrNull;
    if (row == null) {
      setState(() => _lastScan = (text: 'Not recognised. Find the name on the list below.', ok: false));
      return;
    }
    final queued = waiting.any((e) => e.memberId == row.memberId && e.date == _date && e.slotId == slotId);
    if (row.isServed || queued) {
      setState(() => _lastScan = (text: '${row.name} has already had this meal.', ok: false));
      return;
    }
    ref.read(serveQueueProvider.notifier).add(programmeId: p.id, memberId: row.memberId, memberName: row.name, date: _date, slotId: slotId);
    final dish = row.orderedDish == null ? '' : ' · ${row.orderedDish}';
    setState(() => _lastScan = (text: '${row.name} · ${row.group}$dish', ok: true));
  }

  /// Photo check: show the picture large and ask before recording the meal.
  Future<bool> _confirmByPhoto(ServeRow r) async {
    if (!r.hasPhoto) return true; // nobody is refused a meal for want of a photo
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Is this ${r.name}?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            MemberAvatar(memberId: r.memberId, hasPhoto: true, name: r.name, size: 220),
            const SizedBox(height: 8),
            Text(r.group, style: const TextStyle(color: AppColors.charcoal500)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
          FilledButton(key: const Key('serve-photo-yes'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Yes, serve')),
        ],
      ),
    );
    return ok == true;
  }

  String get _date => mpIsoDate(_day);

  Future<void> _pickDay(MpProgramme p) async {
    final today = widget.now ?? DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _day,
      firstDate: DateTime.tryParse(p.startDate) ?? DateTime(2024),
      // A meal cannot be recorded for tomorrow.
      lastDate: today,
    );
    if (d != null) setState(() => _day = d);
  }

  Future<void> _reverse(ServeRow row) async {
    final c = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Undo ${row.name}\'s meal?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Their money is put back as it was. The record of the mistake is kept.',
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('serve-reverse-reason'),
              controller: c,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Why? (required)',
                hintText: 'Tapped the wrong child',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('serve-reverse-confirm'),
            onPressed: () {
              if (c.text.trim().length >= 3) {
                Navigator.pop(dialogContext, c.text.trim());
              }
            },
            child: const Text('Undo the meal'),
          ),
        ],
      ),
    );
    // Not disposed here: the dialog is still animating out and its field would
    // touch a dead controller.
    if (reason == null || !mounted) return;
    try {
      await ref
          .read(mealServingRepositoryProvider)
          .reverse(row.servingId!, reason);
      setState(() => _tapped.removeWhere((k) => k.startsWith('${row.memberId}|$_date|')));
      ref.invalidate(serveRegisterProvider);
    } catch (e) {
      if (mounted) mpShowError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    // A refused meal comes back to "To serve" (with its reason on screen).
    ref.listen<List<ServeEvent>>(serveQueueProvider, (_, next) {
      final refused = {for (final e in next.where((e) => e.failed)) '${e.memberId}|${e.date}|${e.slotId}'};
      if (refused.any(_tapped.contains)) setState(() => _tapped.removeAll(refused));
    });
    final perms = ref.watch(permissionsProvider);
    final canServe = perms.can('meal_programmes.serve');
    final canReverse = perms.can('meal_programmes.manage');
    final programme = ref.watch(mpProgrammeProvider(widget.programmeId));
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Back to programmes',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => context.go('/meal-serving'),
        ),
        title: Text(programme.valueOrNull?.name ?? 'Serve meals'),
      ),
      body: SafeArea(
        child: AsyncValueView<MpProgramme>(
          value: programme,
          onRetry: () =>
              ref.invalidate(mpProgrammeProvider(widget.programmeId)),
          data: (p) {
            if (!p.isLive) {
              return const EmptyState(
                icon: Icons.hourglass_empty_rounded,
                title: 'This programme is not live yet',
                message: 'Meals can be recorded once it has gone live.',
              );
            }
            if (p.slots.isEmpty) {
              return const EmptyState(title: 'This programme has no meal slot');
            }
            final slotId = _slotId ?? p.slots.first.id;
            return _body(p, slotId, canServe: canServe, canReverse: canReverse);
          },
        ),
      ),
    );
  }

  Widget _body(
    MpProgramme p,
    String slotId, {
    required bool canServe,
    required bool canReverse,
  }) {
    final key = '${p.id}|$_date|$slotId';
    final async = ref.watch(serveRegisterProvider(key));
    // Keep the list on screen through a failed refresh: an internet drop in
    // the middle of lunch must not blank the queue.
    final register = async.valueOrNull;
    final queue = ref.watch(serveQueueProvider);
    final mine = queue.where((e) => e.programmeId == p.id).toList();
    final waiting = mine.where((e) => !e.failed).toList();
    final failed = mine.where((e) => e.failed).toList();
    final today = mpIsoDate(widget.now ?? DateTime.now());
    // Until it has loaded (or if it cannot be), the name list: it always works.
    final method = ref.watch(checkInMethodProvider).valueOrNull ?? CheckInMethod.list;
    // A day the programme does not serve: say so, and offer no Serve at all,
    // rather than let staff tap and be refused one person at a time.
    final dayProblem = servingDayProblem(p, _date, today: today);
    final serveNow = canServe && dayProblem == null;

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                    key: const Key('serve-day'),
                    onPressed: () => _pickDay(p),
                    icon: const Icon(Icons.event_outlined, size: 18),
                    label: Text(
                      _date == today
                          ? 'Today'
                          : DateFormat('EEE d MMM').format(_day),
                    ),
                  ),
                  for (final s in p.slots)
                    ChoiceChip(
                      key: Key('serve-slot-${s.id}'),
                      label: Text(s.name),
                      selected: s.id == slotId,
                      onSelected: (_) => setState(() => _slotId = s.id),
                    ),
                ],
              ),
            ),
            if (waiting.isNotEmpty || failed.isNotEmpty)
              _SyncStrip(
                waiting: waiting.length,
                failed: failed,
                onRetry: () => ref.read(serveQueueProvider.notifier).flush(),
                onDismiss: (id) =>
                    ref.read(serveQueueProvider.notifier).dismiss(id),
              ),
            if (register == null)
              Expanded(
                child: async.isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : ErrorState(
                        message: async.hasError
                            ? mpErrorText(async.error!)
                            : 'Could not load the list',
                        onRetry: () =>
                            ref.invalidate(serveRegisterProvider(key)),
                      ),
              )
            else ...[
              if (dayProblem != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Container(
                    key: const Key('serve-not-a-day'),
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: const Color(0xFFFBF1DD), borderRadius: BorderRadius.circular(12)),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.event_busy_outlined, color: Color(0xFF9A6B14)),
                        const SizedBox(width: 10),
                        Expanded(child: Text(dayProblem, style: const TextStyle(fontWeight: FontWeight.w600))),
                      ],
                    ),
                  ),
                ),
              if (method.scans && serveNow)
                _ScanBar(
                  controller: _scanCtl,
                  focusNode: _scanFocus,
                  card: method == CheckInMethod.card,
                  last: _lastScan,
                  onCode: (c) => _scanned(c, p, register, slotId, waiting),
                  onCamera: method == CheckInMethod.qr
                      ? () async {
                          final code = await scanWithCamera(context);
                          if (code != null && mounted) _scanned(code, p, register, slotId, waiting);
                        }
                      : null,
                ),
              if (method == CheckInMethod.terminal)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Container(
                    key: const Key('serve-terminal-note'),
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: const Color(0xFFE3EEF8), borderRadius: BorderRadius.circular(12)),
                    child: const Text('People check in at the terminal. Pull down to refresh this list. You can still serve someone by name here.'),
                  ),
                ),
              _Totals(
                register: register,
                waiting: waiting
                    .where((e) => e.date == _date && e.slotId == slotId)
                    .length,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: TextField(
                  key: const Key('serve-search'),
                  decoration: const InputDecoration(
                    hintText: 'Find a name',
                    prefixIcon: Icon(Icons.search_rounded),
                    isDense: true,
                  ),
                  onChanged: (v) =>
                      setState(() => _search = v.trim().toLowerCase()),
                ),
              ),
              if (register.groups.length > 1)
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Row(
                    children: [
                      for (final g in [null, ...register.groups])
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(g ?? 'All'),
                            selected: _group == g,
                            onSelected: (_) => setState(() => _group = g),
                          ),
                        ),
                    ],
                  ),
                ),
              Expanded(
                child: _list(
                  p,
                  register,
                  slotId,
                  waiting,
                  canServe: serveNow,
                  canReverse: canReverse,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _list(
    MpProgramme p,
    ServeRegister register,
    String slotId,
    List<ServeEvent> waiting, {
    required bool canServe,
    required bool canReverse,
  }) {
    final method = ref.watch(checkInMethodProvider).valueOrNull ?? CheckInMethod.list;
    bool queuedFor(ServeRow r) => waiting.any(
          (e) => e.memberId == r.memberId && e.date == _date && e.slotId == slotId,
        );
    String tapKey(ServeRow r) => '${r.memberId}|$_date|$slotId';
    bool done(ServeRow r) => r.isServed || queuedFor(r) || _tapped.contains(tapKey(r));
    // Sent but not yet back in the refreshed list: show it as saved, not as Serve.
    bool pending(ServeRow r) => !r.isServed && (queuedFor(r) || _tapped.contains(tapKey(r)));
    final inGroup = register.rows.where((r) => _group == null || r.group == _group).toList();
    final servedCount = inGroup.where(done).length;
    final toServeCount = inGroup.length - servedCount;
    final rows = inGroup
        .where((r) => _search.isEmpty || r.name.toLowerCase().contains(_search))
        .where((r) => done(r) == _showServed)
        .toList();
    final filters = Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ChoiceChip(
            key: const Key('serve-filter-todo'),
            visualDensity: VisualDensity.compact,
            showCheckmark: false,
            label: Text('To serve ($toServeCount)'),
            selected: !_showServed,
            onSelected: (_) => setState(() => _showServed = false),
          ),
          ChoiceChip(
            key: const Key('serve-filter-served'),
            visualDensity: VisualDensity.compact,
            showCheckmark: false,
            label: Text('Served ($servedCount)'),
            selected: _showServed,
            onSelected: (_) => setState(() => _showServed = true),
          ),
          if (method == CheckInMethod.photo) ...[
            const SizedBox(width: 6),
            ChoiceChip(
              key: const Key('serve-view-cards'),
              visualDensity: VisualDensity.compact,
              showCheckmark: false,
              label: const Text('Cards'),
              selected: _cards,
              onSelected: (_) => setState(() => _cards = true),
            ),
            ChoiceChip(
              key: const Key('serve-view-list'),
              visualDensity: VisualDensity.compact,
              showCheckmark: false,
              label: const Text('List'),
              selected: !_cards,
              onSelected: (_) => setState(() => _cards = false),
            ),
          ],
        ],
      ),
    );
    if (rows.isEmpty) {
      final note = _showServed
          ? 'Nobody has been served yet.'
          : toServeCount == 0 && inGroup.isNotEmpty
              ? 'Everyone has been served.'
              : 'Nobody matches.';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          filters,
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text(note, key: const Key('serve-empty'), style: const TextStyle(color: AppColors.charcoal500)),
          ),
        ],
      );
    }
    Future<void> serve(ServeRow r) async {
      if (method == CheckInMethod.photo && !await _confirmByPhoto(r)) return;
      if (!mounted) return;
      setState(() => _tapped.add(tapKey(r)));
      ref.read(serveQueueProvider.notifier).add(
            programmeId: p.id,
            memberId: r.memberId,
            memberName: r.name,
            date: _date,
            slotId: slotId,
          );
    }

    VoidCallback? reverseFor(ServeRow r) => canReverse && r.isServed ? () => _reverse(r) : null;
    Future<void> refresh() async {
      await ref.read(serveQueueProvider.notifier).flush();
      ref.invalidate(serveRegisterProvider);
    }

    // Photo check: cards, so the face is the biggest thing on screen.
    if (method == CheckInMethod.photo && _cards) {
      return Column(children: [filters, Expanded(child: RefreshIndicator(
        onRefresh: refresh,
        child: LayoutBuilder(
          builder: (context, box) {
            const pad = 16.0;
            const gap = 12.0;
            final avail = box.maxWidth - pad * 2;
            // ~170 px cards: a face large enough to recognise, and a whole
            // row (with its Serve buttons) above the fold on a landscape
            // tablet. Wider screens get more columns, not bigger faces.
            final cols = (avail / 170).floor().clamp(2, 6);
            final tile = (avail - gap * (cols - 1)) / cols;
            // As wide as the card, but never so tall that a whole card (and
            // its Serve button) cannot fit in the space the list has: on a
            // landscape tablet the header takes half the screen.
            final fitHeight = box.maxHeight - _ServeCard.belowPhoto - 40;
            final photo = (tile - 16).clamp(96.0, fitHeight < 96 ? 96.0 : fitHeight).toDouble();
            return GridView.builder(
              key: const Key('serve-cards'),
              padding: const EdgeInsets.fromLTRB(pad, 8, pad, 24),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                mainAxisSpacing: gap,
                crossAxisSpacing: gap,
                mainAxisExtent: photo + 16 + _ServeCard.belowPhoto,
              ),
              itemCount: rows.length,
              itemBuilder: (_, i) {
                final r = rows[i];
                return _ServeCard(
                  row: r,
                  photoSize: photo,
                  queued: pending(r),
                  guardianPays: register.guardianPays,
                  canServe: canServe,
                  onServe: () => serve(r),
                  onReverse: reverseFor(r),
                );
              },
            );
          },
        ),
      ))]);
    }

    return Column(children: [filters, Expanded(child: RefreshIndicator(
      onRefresh: refresh,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        itemCount: rows.length,
        separatorBuilder: (_, __) => const Divider(height: 1),
        itemBuilder: (_, i) {
          final r = rows[i];
          return _ServeTile(
            row: r,
            queued: pending(r),
            guardianPays: register.guardianPays,
            priceCents: register.priceCents,
            canServe: canServe,
            showPhoto: method == CheckInMethod.photo,
            onServe: () => serve(r),
            onReverse: reverseFor(r),
          );
        },
      ),
    ))]);
  }
}

const _weekdayNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

/// Why [date] cannot be served on [p], in words, or null when it can. The same
/// rules as the server's `assertServingDay` (meal-serving.service.ts), so the
/// list says so up front instead of letting staff tap and be refused. The
/// server still decides; this only keeps the Serve buttons honest.
String? servingDayProblem(MpProgramme p, String date, {required String today}) {
  if (date.compareTo(today) > 0) return 'A meal cannot be recorded for a day that has not come yet.';
  if (p.startDate.isNotEmpty && date.compareTo(p.startDate) < 0) {
    return '${p.name} starts on ${p.startDate}. Pick a day from then on above.';
  }
  final end = p.endDate;
  if (end != null && end.isNotEmpty && date.compareTo(end) > 0) {
    return '${p.name} ended on $end.';
  }
  final weekday = DateTime.parse('${date}T00:00:00Z').weekday; // ISO: 1 = Monday
  if (!p.weekdays.contains(weekday)) {
    return '${_weekdayNames[weekday - 1]} is not a serving day for ${p.name}. '
        'Pick another day above, or add the day in Meals and rules.';
  }
  return null;
}

/// Photo check, card view: the photo as wide as the card, then the name, class
/// and balance, then Serve. Same keys as the list row, so a test (and the
/// queue) cannot tell the two apart.
class _ServeCard extends StatelessWidget {
  const _ServeCard({
    required this.row,
    required this.photoSize,
    required this.queued,
    required this.guardianPays,
    required this.canServe,
    required this.onServe,
    this.onReverse,
  });

  /// Everything under the photo: two lines of name, one of class and
  /// balance, one of ordered dish, the 44 px action and the gaps between.
  static const double belowPhoto = 140;

  final ServeRow row;
  final double photoSize;
  final bool queued;
  final bool guardianPays;
  final bool canServe;
  final VoidCallback onServe;
  final VoidCallback? onReverse;

  @override
  Widget build(BuildContext context) {
    final r = row;
    final done = r.isServed || queued;
    final (standing, standingColor) = !guardianPays
        ? ('', AppColors.charcoal600)
        : r.arrearsCents > 0
            ? ('Owes ${mpMoney(r.arrearsCents)}', const Color(0xFF9A6B14))
            : r.advanceCents > 0
                ? ('Credit ${mpMoney(r.advanceCents)}', AppColors.sage700)
                : ('No credit', AppColors.charcoal600);
    return Container(
      key: Key('serve-row-${r.memberId}'),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: done ? AppColors.success : AppColors.cream200, width: done ? 2 : 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Stack(
              children: [
                MemberAvatar(memberId: r.memberId, hasPhoto: r.hasPhoto, name: r.name, size: photoSize),
                if (done)
                  const Positioned(
                    top: 6,
                    right: 6,
                    child: CircleAvatar(
                      radius: 15,
                      backgroundColor: Colors.white,
                      child: Icon(Icons.check_circle_rounded, color: AppColors.success, size: 28),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            r.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, height: 1.2),
          ),
          const SizedBox(height: 2),
          Text.rich(
            TextSpan(
              children: [
                TextSpan(text: r.group, style: const TextStyle(color: AppColors.charcoal500)),
                if (standing.isNotEmpty) ...[
                  const TextSpan(text: ' · ', style: TextStyle(color: AppColors.charcoal500)),
                  TextSpan(text: standing, style: TextStyle(color: standingColor, fontWeight: FontWeight.w600)),
                ],
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12.5),
          ),
          if (r.orderedDish != null)
            Text(
              'Ordered: ${r.orderedDish}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          const Spacer(),
          SizedBox(
            height: 44,
            child: done
                ? InkWell(
                    key: Key('serve-done-${r.memberId}'),
                    onTap: onReverse,
                    borderRadius: BorderRadius.circular(10),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          queued && !r.isServed ? 'Saved' : 'Served',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: queued && !r.isServed ? AppColors.charcoal500 : AppColors.success,
                          ),
                        ),
                        Text(
                          r.isServed
                              ? [
                                  if (r.servedAt != null) DateFormat.Hm().format(r.servedAt!),
                                  if (r.servedUnpaid) 'unpaid',
                                  if (onReverse != null) 'tap to undo',
                                ].join(' · ')
                              : 'waiting to send',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11, color: AppColors.charcoal500),
                        ),
                      ],
                    ),
                  )
                : canServe
                    ? FilledButton(
                        key: Key('serve-btn-${r.memberId}'),
                        onPressed: onServe,
                        child: const Text('Serve', style: TextStyle(fontSize: 16)),
                      )
                    : const Center(child: Text('Not served', style: TextStyle(color: AppColors.charcoal500))),
          ),
        ],
      ),
    );
  }
}

class _Totals extends StatelessWidget {
  const _Totals({required this.register, required this.waiting});
  final ServeRegister register;
  final int waiting;

  @override
  Widget build(BuildContext context) {
    final r = register;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _Pill(
            '${r.served + waiting} of ${r.rows.length} served',
            AppColors.sage100,
          ),
          if (r.guardianPays) ...[
            _Pill('${r.unpaidAndAte} ate unpaid', const Color(0xFFFBF1DD)),
            _Pill(
              '${r.paidAndAbsent} paid, not yet served',
              AppColors.charcoal100,
            ),
          ],
          _Pill('${r.slotName} ${mpMoney(r.priceCents)}', AppColors.cream200),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.label, this.color);
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// What is waiting to be sent, and what the server refused. A refusal stays
/// here, with its reason, until someone dismisses it.
class _SyncStrip extends StatelessWidget {
  const _SyncStrip({
    required this.waiting,
    required this.failed,
    required this.onRetry,
    required this.onDismiss,
  });
  final int waiting;
  final List<ServeEvent> failed;
  final VoidCallback onRetry;
  final ValueChanged<String> onDismiss;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('serve-sync-strip'),
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: failed.isEmpty
            ? const Color(0xFFFBF1DD)
            : const Color(0xFFFBE9E9),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (waiting > 0)
            Row(
              children: [
                const Icon(Icons.cloud_off_outlined, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '$waiting ${waiting == 1 ? 'meal' : 'meals'} saved on this device, waiting to send',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                TextButton(onPressed: onRetry, child: const Text('Send now')),
              ],
            ),
          for (final e in failed)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    size: 18,
                    color: AppColors.danger,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${e.memberName} (${e.date}) was not recorded: ${e.message ?? 'refused'}',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  TextButton(
                    key: Key('serve-dismiss-${e.clientEventId}'),
                    onPressed: () => onDismiss(e.clientEventId),
                    child: const Text('OK'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ServeTile extends StatelessWidget {
  const _ServeTile({
    required this.row,
    required this.queued,
    required this.guardianPays,
    required this.priceCents,
    required this.canServe,
    required this.onServe,
    this.onReverse,
    this.showPhoto = false,
  });

  /// Photo check: the person's picture sits beside their name.
  final bool showPhoto;
  final ServeRow row;
  final bool queued;
  final bool guardianPays;
  final int priceCents;
  final bool canServe;
  final VoidCallback onServe;
  final VoidCallback? onReverse;

  @override
  Widget build(BuildContext context) {
    final r = row;
    final done = r.isServed || queued;
    // Plain text, not a chip: it must wrap on a narrow phone, and it says the
    // state in words (never colour alone).
    final Widget standing = !guardianPays
        ? const SizedBox.shrink()
        : r.arrearsCents > 0
            ? _Standing('Owes ${mpMoney(r.arrearsCents)}', const Color(0xFF9A6B14))
            : r.advanceCents > 0
                ? _Standing('Credit ${mpMoney(r.advanceCents)}', AppColors.sage700)
                : const _Standing('No credit', AppColors.charcoal600);
    return Padding(
      key: Key('serve-row-${r.memberId}'),
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          if (showPhoto) ...[
            MemberAvatar(memberId: r.memberId, hasPhoto: r.hasPhoto, name: r.name, size: 44),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  r.name,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      r.group,
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppColors.charcoal500,
                      ),
                    ),
                    standing,
                    if (r.orderedDish != null)
                      Text(
                        'Ordered: ${r.orderedDish}',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (done)
            // Flexible: on a phone the name and this block share one line, and
            // "12:05 · unpaid · tap to undo" must wrap rather than overflow.
            Flexible(
              child: InkWell(
                key: Key('serve-done-${r.memberId}'),
                onTap: onReverse,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            queued && !r.isServed
                                ? Icons.schedule_rounded
                                : Icons.check_circle_rounded,
                            color: queued && !r.isServed
                                ? AppColors.charcoal500
                                : AppColors.success,
                            size: 22,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            queued && !r.isServed ? 'Saved' : 'Served',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                      Text(
                        r.isServed
                            ? [
                                if (r.servedAt != null)
                                  DateFormat.Hm().format(r.servedAt!),
                                if (r.servedUnpaid) 'unpaid',
                                if (onReverse != null) 'tap to undo',
                              ].join(' · ')
                            : 'waiting to send',
                        textAlign: TextAlign.end,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.charcoal500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else if (canServe)
            SizedBox(
              height: 48,
              child: FilledButton(
                key: Key('serve-btn-${r.memberId}'),
                onPressed: onServe,
                child: const Text('Serve', style: TextStyle(fontSize: 16)),
              ),
            )
          else
            const Text(
              'Not served',
              style: TextStyle(color: AppColors.charcoal500),
            ),
        ],
      ),
    );
  }
}

class _Standing extends StatelessWidget {
  const _Standing(this.label, this.color);
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) =>
      Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color));
}

/// Where a scan lands. A card reader or a handheld scanner types the code and
/// presses Enter; the camera button is for a tablet with no scanner.
class _ScanBar extends StatelessWidget {
  const _ScanBar({
    required this.controller,
    required this.focusNode,
    required this.card,
    required this.last,
    required this.onCode,
    this.onCamera,
  });
  final TextEditingController controller;
  final FocusNode focusNode;
  final bool card;
  final ({String text, bool ok})? last;
  final ValueChanged<String> onCode;
  final VoidCallback? onCamera;

  @override
  Widget build(BuildContext context) {
    final l = last;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('serve-scan'),
                  controller: controller,
                  focusNode: focusNode,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    hintText: card ? 'Tap a card on the reader' : 'Scan a code',
                    prefixIcon: Icon(card ? Icons.credit_card_rounded : Icons.qr_code_scanner_rounded),
                    isDense: true,
                  ),
                  onSubmitted: onCode,
                ),
              ),
              if (onCamera != null) ...[
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  key: const Key('serve-scan-camera'),
                  onPressed: onCamera,
                  icon: const Icon(Icons.photo_camera_outlined, size: 18),
                  label: const Text('Camera'),
                ),
              ],
            ],
          ),
          if (l != null)
            Container(
              key: const Key('serve-scan-result'),
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: l.ok ? AppColors.sage100 : const Color(0xFFF8E3E3),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(l.ok ? Icons.check_circle_rounded : Icons.error_outline_rounded, color: l.ok ? AppColors.sage700 : AppColors.danger),
                  const SizedBox(width: 10),
                  // Said in words, never by colour alone.
                  Expanded(
                    child: Text(
                      l.ok ? 'Served: ${l.text}' : l.text,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
