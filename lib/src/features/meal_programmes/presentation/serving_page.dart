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
import 'programme_page.dart';
import 'qr_scan_station.dart';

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

  /// The header shows only what serving needs (To serve / Served, the class
  /// filter). The day and meal, the counts, the name search and Cards/List
  /// open under the "Today · Lunch" button.
  bool _more = false;

  /// Owned here, not by the field: the field moves between the open section
  /// and the header (a search in use stays visible when the section closes),
  /// and its text must go with it.
  final _searchCtl = TextEditingController();

  /// "member|date|slot" for everyone tapped on this device. Keeps a person out
  /// of "To serve" between the queue sending their meal and the refreshed list
  /// showing it, so they never flash back onto the list. A refused meal or an
  /// undo takes them out of here again.
  final Set<String> _tapped = {};

  // Scanning (QR code or card). The field keeps the focus, because a card
  // reader or a handheld scanner types into whatever is focused.
  final _scanCtl = TextEditingController();
  final _scanFocus = FocusNode();
  ScanOutcome? _lastScan;
  int _scanSeq = 0;

  @override
  void dispose() {
    _scanCtl.dispose();
    _scanFocus.dispose();
    _searchCtl.dispose();
    super.dispose();
  }

  /// A code was read. It is matched against the list this device already
  /// holds, then recorded through the same queue a tap uses, so scanning works
  /// through an internet drop exactly as tapping does.
  void _scanned(
    String raw,
    MpProgramme p,
    ServeRegister register,
    String slotId,
    List<ServeEvent> waiting, {
    bool fromCamera = false,
  }) {
    final key = checkInCodeKey(raw);
    _scanCtl.clear();
    // The camera needs no field: focusing it would raise the tablet's keyboard
    // over the list after every scan.
    if (!fromCamera) _scanFocus.requestFocus();
    if (key.isEmpty) return;
    final row = register.rows.where((r) => r.codes.contains(key)).firstOrNull;
    void say(String text, {required bool ok}) => setState(
          () => _lastScan = (
            text: text,
            ok: ok,
            seq: ++_scanSeq,
            memberId: row?.memberId,
            name: row?.name ?? '',
            hasPhoto: row?.hasPhoto ?? false,
          ),
        );
    if (row == null) {
      say('Not recognised. Find the name on the list below.', ok: false);
      return;
    }
    final queued = waiting.any((e) => e.memberId == row.memberId && e.date == _date && e.slotId == slotId);
    if (row.isServed || queued) {
      say('${row.name} has already had this meal.', ok: false);
      return;
    }
    ref.read(serveQueueProvider.notifier).add(programmeId: p.id, memberId: row.memberId, memberName: row.name, date: _date, slotId: slotId);
    final dish = row.orderedDish == null ? '' : ' · ${row.orderedDish}';
    say('${row.name} · ${row.group}$dish', ok: true);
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
    // A day the programme does not serve: say so up front. The Serve buttons
    // stay, greyed, so the list looks the same every day, and nobody taps and
    // is refused one person at a time.
    final issue = servingDayIssue(p, _date, today: today);
    final serveNow = canServe && issue == null;

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: Column(
          children: [
            if (waiting.isNotEmpty || failed.isNotEmpty)
              _SyncStrip(
                waiting: waiting.length,
                failed: failed,
                onRetry: () => ref.read(serveQueueProvider.notifier).flush(),
                onDismiss: (id) =>
                    ref.read(serveQueueProvider.notifier).dismiss(id),
              ),
            if (register == null) ...[
              // Still loading, or it failed: the day and meal stay reachable.
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: _dayAndMeal(p, slotId, today),
              ),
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
              ),
            ] else ...[
              if (issue != null)
                _NotAServingDay(
                  message: issue.message,
                  onPickDay: () => _pickDay(p),
                  // Only the serving days are fixed in Meals and rules; a day
                  // still to come or outside the term is not.
                  onChangeDays: canReverse && issue.offWeekday ? () => _changeServingDays(p) : null,
                ),
              // QR: the scan station, on screen every day (switched off, with
              // the reason, on a day that cannot be served).
              if (method == CheckInMethod.qr && canServe)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: QrScanStation(
                    controller: _scanCtl,
                    focusNode: _scanFocus,
                    last: _lastScan,
                    offReason: issue == null ? null : 'This day cannot be served, so nothing is scanned.',
                    onCode: (c) => _scanned(c, p, register, slotId, waiting),
                    onCameraCode: (c) => _scanned(c, p, register, slotId, waiting, fromCamera: true),
                  ),
                ),
              if (method == CheckInMethod.card && serveNow)
                _ScanBar(
                  controller: _scanCtl,
                  focusNode: _scanFocus,
                  card: true,
                  last: _lastScan,
                  onCode: (c) => _scanned(c, p, register, slotId, waiting),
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
              Expanded(
                child: _list(
                  p,
                  register,
                  slotId,
                  waiting,
                  today: today,
                  canServe: canServe,
                  dayOpen: issue == null,
                  canReverse: canReverse,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The day and the meal being recorded. In the section under the header
  /// button, and on its own while the list loads.
  Widget _dayAndMeal(MpProgramme p, String slotId, String today) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        OutlinedButton.icon(
          key: const Key('serve-day'),
          onPressed: () => _pickDay(p),
          icon: const Icon(Icons.event_outlined, size: 18),
          label: Text(_date == today ? 'Today' : DateFormat('EEE d MMM').format(_day)),
        ),
        for (final s in p.slots)
          ChoiceChip(
            key: Key('serve-slot-${s.id}'),
            label: Text(s.name),
            selected: s.id == slotId,
            onSelected: (_) => setState(() => _slotId = s.id),
          ),
      ],
    );
  }

  /// Meals and rules, opened from the serving list: add today as a serving day
  /// without leaving the queue.
  Future<void> _changeServingDays(MpProgramme p) async {
    final saved = await showMealRulesDialog(context, p);
    if (!saved || !mounted) return;
    ref.invalidate(mpProgrammeProvider(p.id));
    ref.invalidate(serveRegisterProvider);
  }

  Widget _list(
    MpProgramme p,
    ServeRegister register,
    String slotId,
    List<ServeEvent> waiting, {
    required String today,
    required bool canServe,
    required bool dayOpen,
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
    final slotName = p.slots.where((x) => x.id == slotId).firstOrNull?.name ?? '';
    final onToday = _date == today;
    final search = TextField(
      key: const Key('serve-search'),
      controller: _searchCtl,
      decoration: InputDecoration(
        hintText: 'Find a name',
        prefixIcon: const Icon(Icons.search_rounded),
        isDense: true,
        suffixIcon: _search.isEmpty
            ? null
            : IconButton(
                key: const Key('serve-search-clear'),
                tooltip: 'Clear',
                icon: const Icon(Icons.close_rounded),
                onPressed: () {
                  _searchCtl.clear();
                  setState(() => _search = '');
                },
              ),
      ),
      onChanged: (v) => setState(() => _search = v.trim().toLowerCase()),
    );
    // What serving needs stays in view: who is still to serve, and the class.
    // The rest opens under the day button, which always says which day and
    // meal is being recorded (in amber when it is not today).
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: LayoutBuilder(
            builder: (context, box) {
              // On a phone the button names the day only, and the meal when
              // the programme has more than one.
              final wide = box.maxWidth >= 480;
              final label = [
                onToday ? 'Today' : DateFormat('EEE d MMM').format(_day),
                if (slotName.isNotEmpty && (wide || p.slots.length > 1)) slotName,
              ].join(' · ');
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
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
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        key: const Key('serve-more'),
                        onPressed: () => setState(() => _more = !_more),
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          backgroundColor: onToday ? null : const Color(0xFFFBF1DD),
                          side: BorderSide(color: onToday ? AppColors.cream400 : AppColors.warning),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // On a phone the icon would push the chips onto a second line.
                            if (wide) ...[
                              const Icon(Icons.event_outlined, size: 18),
                              const SizedBox(width: 6),
                            ],
                            Text(label),
                            const SizedBox(width: 2),
                            Icon(_more ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20),
                          ],
                        ),
                      ),
                    ],
                  ),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 180),
                    alignment: Alignment.topCenter,
                    child: _more
                        ? Container(
                            key: const Key('serve-more-panel'),
                            width: double.infinity,
                            margin: const EdgeInsets.only(top: 8),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: AppColors.cream300),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _dayAndMeal(p, slotId, today),
                                const SizedBox(height: 10),
                                _Totals(
                                  register: register,
                                  waiting: waiting.where((e) => e.date == _date && e.slotId == slotId).length,
                                ),
                                const SizedBox(height: 10),
                                search,
                                if (method == CheckInMethod.photo) ...[
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      const Text('Show as', style: TextStyle(color: AppColors.charcoal500)),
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
                                  ),
                                ],
                              ],
                            ),
                          )
                        // A search in use stays in view, so a short list is
                        // never a mystery.
                        : _search.isNotEmpty
                            ? Padding(padding: const EdgeInsets.only(top: 8), child: search)
                            : const SizedBox(width: double.infinity),
                  ),
                ],
              );
            },
          ),
        ),
        if (register.groups.length > 1)
          SingleChildScrollView(
            key: const Key('serve-groups'),
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Row(
              children: [
                for (final g in [null, ...register.groups])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      showCheckmark: false,
                      label: Text(g ?? 'All'),
                      selected: _group == g,
                      onSelected: (_) => setState(() => _group = g),
                    ),
                  ),
              ],
            ),
          ),
      ],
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
          header,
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
      return Column(children: [header, Expanded(child: RefreshIndicator(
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
                  onServe: dayOpen ? () => serve(r) : null,
                  onReverse: reverseFor(r),
                );
              },
            );
          },
        ),
      ))]);
    }

    return Column(children: [header, Expanded(child: RefreshIndicator(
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
            onServe: dayOpen ? () => serve(r) : null,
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
String? servingDayProblem(MpProgramme p, String date, {required String today}) =>
    servingDayIssue(p, date, today: today)?.message;

/// [servingDayProblem], plus whether the fix is adding the day to the
/// programme's serving days (Meals and rules) rather than picking another day.
({String message, bool offWeekday})? servingDayIssue(MpProgramme p, String date, {required String today}) {
  if (date.compareTo(today) > 0) {
    return (message: 'A meal cannot be recorded for a day that has not come yet.', offWeekday: false);
  }
  if (p.startDate.isNotEmpty && date.compareTo(p.startDate) < 0) {
    return (message: '${p.name} starts on ${p.startDate}. Pick a day from then on.', offWeekday: false);
  }
  final end = p.endDate;
  if (end != null && end.isNotEmpty && date.compareTo(end) > 0) {
    return (message: '${p.name} ended on $end.', offWeekday: false);
  }
  final weekday = DateTime.parse('${date}T00:00:00Z').weekday; // ISO: 1 = Monday
  if (!p.weekdays.contains(weekday)) {
    return (
      message: '${_weekdayNames[weekday - 1]} is not a serving day for ${p.name}, so Serve is switched off. '
          'Pick another day, or add the day to the serving days.',
      offWeekday: true,
    );
  }
  return null;
}

/// The note on a day that cannot be served, with the way out.
class _NotAServingDay extends StatelessWidget {
  const _NotAServingDay({required this.message, required this.onPickDay, this.onChangeDays});
  final String message;
  final VoidCallback onPickDay;

  /// Only for someone who may change the programme's rules.
  final VoidCallback? onChangeDays;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Container(
        key: const Key('serve-not-a-day'),
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
        decoration: BoxDecoration(color: const Color(0xFFFBF1DD), borderRadius: BorderRadius.circular(12)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.event_busy_outlined, color: Color(0xFF9A6B14)),
                const SizedBox(width: 10),
                Expanded(child: Text(message, style: const TextStyle(fontWeight: FontWeight.w600))),
              ],
            ),
            Wrap(
              spacing: 4,
              children: [
                TextButton(key: const Key('serve-pick-day'), onPressed: onPickDay, child: const Text('Pick another day')),
                if (onChangeDays != null)
                  TextButton(
                    key: const Key('serve-change-days'),
                    onPressed: onChangeDays,
                    child: const Text('Change serving days'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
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

  /// Null on a day the programme does not serve: the button shows, greyed.
  final VoidCallback? onServe;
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
    return Wrap(
      key: const Key('serve-totals'),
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

  /// Null on a day the programme does not serve: the button shows, greyed.
  final VoidCallback? onServe;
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

/// Where a card tap lands: the reader types the number and presses Enter.
/// (QR codes have their own station, `QrScanStation`.)
class _ScanBar extends StatelessWidget {
  const _ScanBar({
    required this.controller,
    required this.focusNode,
    required this.card,
    required this.last,
    required this.onCode,
  });
  final TextEditingController controller;
  final FocusNode focusNode;
  final bool card;
  final ScanOutcome? last;
  final ValueChanged<String> onCode;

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
