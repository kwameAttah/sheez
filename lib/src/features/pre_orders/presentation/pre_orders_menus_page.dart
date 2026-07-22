import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/searchable_picker.dart';
import '../../../core/widgets/skeletons.dart';
import '../data/pre_orders_models.dart';
import '../data/pre_orders_repository.dart';

/// Per-date overrides for the visible month of a link. Keyed by the link + the
/// month's `[from, to]` window so switching months / links caches independently
/// and a save can invalidate just the affected month.
final _monthOverridesProvider = FutureProvider.autoDispose
    .family<Map<String, DateOverride>, ({String linkId, String from, String to})>(
  (ref, key) =>
      ref.watch(preOrdersRepositoryProvider).listOverrides(key.linkId, key.from, key.to),
);

// ---- date / time helpers (pure calendar dates, formatted as plain YYYY-MM-DD) ----

String _iso(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

/// Snap any date back to its week's Sunday. Dart weekday is Mon=1…Sun=7, so
/// `weekday % 7` is the number of days back to Sunday (0 when already Sunday).
DateTime _snapToSunday(DateTime d) {
  final date = DateTime(d.year, d.month, d.day);
  return date.subtract(Duration(days: date.weekday % 7));
}

/// "Sun 06 Jul – Sat 12 Jul" for the Sun–Sat week starting at [sunday].
String _weekSpan(DateTime sunday) {
  final fmt = DateFormat('EEE dd MMM');
  return '${fmt.format(sunday)} – ${fmt.format(sunday.add(const Duration(days: 6)))}';
}

TimeOfDay _parseHHmm(String s) {
  final parts = s.split(':');
  final h = int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? 18;
  final m = int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0;
  return TimeOfDay(hour: h.clamp(0, 23), minute: m.clamp(0, 59));
}

String _fmtHHmm(TimeOfDay t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Friendly 12-hour label ("6:00 PM") for an 'HH:mm' cutoff time.
String _timeLabel(String hhmm) {
  final t = _parseHHmm(hhmm);
  return DateFormat.jm().format(DateTime(2000, 1, 1, t.hour, t.minute));
}

/// The weekday key ('SUN'..'SAT') governing [date]. Dart weekday is Mon=1…Sun=7,
/// so `% 7` lands Sunday on 0 — the server's `WEEKDAY_KEYS` order.
String _weekdayKeyFor(DateTime date) => kWeekdayKeys[date.weekday % 7];

/// The recurring weekday rule that governs [date] (before any per-date override).
DayRule _weekdayRuleFor(PrivateLink link, DateTime date) =>
    link.availability[_weekdayKeyFor(date)] ?? DayRule.defaults();

bool _isSameDate(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// The absolute UTC moment a `{daysBefore, 'HH:mm'}` rule resolves to for
/// [date] — the Dart twin of `cutoffAt` in private-availability.service.ts.
/// `DateTime.utc` normalises the day underflow exactly as `Date.UTC` does.
DateTime _cutoffAt(DateTime date, CutoffRule rule) {
  final parts = rule.time.split(':');
  final hh = int.tryParse(parts.first) ?? 0;
  final mm = int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0;
  return DateTime.utc(date.year, date.month, date.day - rule.daysBefore, hh, mm);
}

/// A date's *effective* configuration: the weekday rule merged with any
/// per-date override. Mirrors `resolveDayRule` + `dayAvailability` on the
/// server so the calendar can show what a customer actually sees on every day,
/// not just the handful carrying an exception. Everything needed is already in
/// hand (the link's availability + the month's overrides), so this costs no
/// extra request.
class _DayState {
  const _DayState({
    required this.closed,
    required this.pinned,
    required this.dishCount,
    required this.orderCutoffAt,
    required this.deadlinePassed,
  });

  /// Disabled weekday, or an explicit closed override.
  final bool closed;

  /// This date carries an override, so it no longer tracks the weekly rota.
  final bool pinned;

  /// Dishes offered; null = the full daily-dish catalog.
  final int? dishCount;

  final DateTime orderCutoffAt;

  /// The order deadline has passed — the menu is still right, but a customer
  /// can no longer book this day. The single most common cause of
  /// "customers can't order for tomorrow".
  final bool deadlinePassed;
}

_DayState _dayState(
  PrivateLink link,
  DateTime date,
  DateOverride? override,
  DateTime nowUtc,
) {
  final base = _weekdayRuleFor(link, date);
  final enabled = override?.enabled ?? base.enabled;
  final menu =
      (override?.hasMenuKey ?? false) ? override!.menuProductIds : base.menuProductIds;
  final cutoffAt = _cutoffAt(date, override?.orderCutoff ?? base.orderCutoff);
  return _DayState(
    closed: override?.closed == true || !enabled,
    pinned: override != null,
    dishCount: menu?.length,
    orderCutoffAt: cutoffAt,
    deadlinePassed: !nowUtc.isBefore(cutoffAt),
  );
}

PrivateLink? _linkById(List<PrivateLink> links, String? id) {
  if (id == null) return null;
  for (final l in links) {
    if (l.id == id) return l;
  }
  return null;
}

/// Pre-Orders → Daily Menus. Three tabs over the currently-picked link:
/// weekly availability, a per-date calendar of exceptions, and a "duplicate
/// week" copier. The link picker sits above the tabs and drives all three.
class PreOrdersMenusPage extends ConsumerStatefulWidget {
  const PreOrdersMenusPage({super.key});

  @override
  ConsumerState<PreOrdersMenusPage> createState() => _PreOrdersMenusPageState();
}

class _PreOrdersMenusPageState extends ConsumerState<PreOrdersMenusPage> {
  String? _linkId;

  @override
  Widget build(BuildContext context) {
    // Auto-select the sole active link once links load, and drop a stale
    // selection if the chosen link disappears on refresh. (ref.listen keeps the
    // setState out of the build phase.)
    ref.listen<AsyncValue<List<PrivateLink>>>(preOrdersLinksProvider, (_, next) {
      final links = next.valueOrNull;
      if (links == null) return;
      if (_linkId != null && !links.any((l) => l.id == _linkId)) {
        setState(() => _linkId = null);
        return;
      }
      if (_linkId == null) {
        final active = links.where((l) => l.isActive).toList();
        if (active.length == 1) setState(() => _linkId = active.first.id);
      }
    });

    final linksAsync = ref.watch(preOrdersLinksProvider);

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        body: NestedScrollView(
          headerSliverBuilder: (_, __) => [
            SliverToBoxAdapter(child: _header(linksAsync)),
            const SliverToBoxAdapter(
              child: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelColor: AppColors.brand700,
                indicatorColor: AppColors.brand500,
                unselectedLabelColor: AppColors.charcoal500,
                tabs: [
                  Tab(text: 'Weekly'),
                  Tab(text: 'Calendar'),
                  Tab(text: 'Duplicate week'),
                ],
              ),
            ),
          ],
          body: linksAsync.when(
            loading: () => const SkeletonList(),
            error: (err, _) => ErrorState(
              message: err is ApiException
                  ? err.message
                  : "We couldn't load your private-ordering links.",
              onRetry: () => ref.invalidate(preOrdersLinksProvider),
            ),
            data: (links) {
              if (links.isEmpty) {
                return const EmptyState(
                  icon: Icons.link_off_rounded,
                  title: 'No private-ordering links yet',
                  message: 'Create a link first, then set up its daily menus.',
                );
              }
              final link = _linkById(links, _linkId);
              return TabBarView(
                children: [
                  _WeeklyTab(link: link),
                  _CalendarTab(link: link),
                  _DuplicateTab(link: link),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _header(AsyncValue<List<PrivateLink>> linksAsync) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Daily Menus', style: AppTypography.display(size: 26)),
          const SizedBox(height: 4),
          const Text(
            'Set which weekdays take pre-orders, add per-date exceptions, and '
            "copy a week's menus onto another week.",
            style: TextStyle(color: AppColors.charcoal500),
          ),
          const SizedBox(height: 14),
          linksAsync.when(
            loading: () => const SkeletonField(height: 56),
            // No links / errors are surfaced in the body; keep the header lean.
            error: (_, __) => const SizedBox.shrink(),
            data: (links) {
              if (links.isEmpty) return const SizedBox.shrink();
              final link = _linkById(links, _linkId);
              return SearchablePickerField(
                label: 'Private-ordering link',
                hint: 'Select a link',
                value: link == null
                    ? null
                    : (link.isActive ? link.name : '${link.name} (inactive)'),
                onTap: () async {
                  final picked = await showSearchablePicker<PrivateLink>(
                    context: context,
                    title: 'Choose a link',
                    items: links,
                    labelOf: (l) => l.name,
                    detailOf: (l) => l.isActive ? '' : 'Inactive',
                    selected: link,
                  );
                  if (picked != null) setState(() => _linkId = picked.id);
                },
              );
            },
          ),
        ],
      ),
    );
  }
}

/// Shown inside a tab when links exist but none is picked yet.
class _PickLinkPrompt extends StatelessWidget {
  const _PickLinkPrompt();

  @override
  Widget build(BuildContext context) {
    return const EmptyState(
      icon: Icons.touch_app_rounded,
      title: 'Select a link',
      message: 'Choose a private-ordering link above to edit its menus.',
    );
  }
}

// ==================== Weekly ====================

class _WeeklyTab extends ConsumerStatefulWidget {
  const _WeeklyTab({required this.link});
  final PrivateLink? link;

  @override
  ConsumerState<_WeeklyTab> createState() => _WeeklyTabState();
}

class _WeeklyTabState extends ConsumerState<_WeeklyTab>
    with AutomaticKeepAliveClientMixin {
  Availability? _availability;
  bool _dirty = false;
  bool _saving = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _seed();
  }

  @override
  void didUpdateWidget(_WeeklyTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Re-seed only when the picked link actually changes — an unrelated links
    // refresh (e.g. after our own save) must not discard in-progress edits.
    if (oldWidget.link?.id != widget.link?.id) _seed();
  }

  void _seed() {
    final l = widget.link;
    _availability = l == null ? null : Map<String, DayRule>.of(l.availability);
    _dirty = false;
  }

  void _patchDay(String key, DayRule Function(DayRule) update) {
    setState(() {
      final a = _availability!;
      a[key] = update(a[key] ?? DayRule.defaults());
      _dirty = true;
    });
  }

  Future<void> _editMenu(String key, DayRule rule) async {
    final res = await _showMenuChooser(
      context,
      title: '${kWeekdayLabels[key]} menu',
      initial: rule.menuProductIds,
    );
    if (res == null || !mounted) return;
    _patchDay(
      key,
      (r) => res.ids == null ? r.copyWith(clearMenu: true) : r.copyWith(menuProductIds: res.ids),
    );
  }

  Future<void> _save() async {
    final l = widget.link;
    final a = _availability;
    if (l == null || a == null || _saving) return;
    setState(() => _saving = true);
    try {
      await ref.read(preOrdersRepositoryProvider).setAvailability(l.id, a);
      ref.invalidate(preOrdersLinksProvider);
      if (!mounted) return;
      setState(() => _dirty = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Availability saved')));
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final a = _availability;
    if (widget.link == null || a == null) return const _PickLinkPrompt();

    return Scaffold(
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          for (final key in kWeekdayKeys) ...[
            _dayCard(key, a[key] ?? DayRule.defaults()),
            const SizedBox(height: 10),
          ],
        ],
      ),
      bottomNavigationBar: _saveBar(),
    );
  }

  Widget _dayCard(String key, DayRule rule) {
    final menuLabel = rule.menuProductIds == null
        ? 'Full menu'
        : '${rule.menuProductIds!.length} item${rule.menuProductIds!.length == 1 ? '' : 's'}';
    return AppCard(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Switch(
                value: rule.enabled,
                onChanged: (v) => _patchDay(key, (r) => r.copyWith(enabled: v)),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  kWeekdayLabels[key] ?? key,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: rule.enabled ? AppColors.charcoal900 : AppColors.charcoal400,
                  ),
                ),
              ),
              if (rule.enabled)
                TextButton.icon(
                  onPressed: () => _editMenu(key, rule),
                  icon: const Icon(Icons.restaurant_menu_rounded, size: 16),
                  label: Text(menuLabel),
                ),
            ],
          ),
          if (rule.enabled) ...[
            const Divider(height: 16),
            _CutoffRow(
              label: 'Order deadline',
              value: rule.orderCutoff,
              onChanged: (c) => _patchDay(key, (r) => r.copyWith(orderCutoff: c)),
            ),
            const SizedBox(height: 12),
            _CutoffRow(
              label: 'Cancellation cutoff',
              value: rule.cancelCutoff,
              onChanged: (c) => _patchDay(key, (r) => r.copyWith(cancelCutoff: c)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _saveBar() {
    return Container(
      decoration: const BoxDecoration(
        color: AppColors.cream50,
        border: Border(top: BorderSide(color: AppColors.cream200)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: SizedBox(
            height: 50,
            child: FilledButton.icon(
              onPressed: (_dirty && !_saving) ? _save : null,
              icon: _saving
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white),
                    )
                  : const Icon(Icons.save_rounded, size: 18),
              label: Text(_saving ? 'Saving…' : 'Save changes'),
            ),
          ),
        ),
      ),
    );
  }
}

// ---- cutoff editor (shared by Weekly + the calendar override sheet) ----

class _CutoffRow extends StatelessWidget {
  const _CutoffRow({required this.label, required this.value, required this.onChanged});

  final String label;
  final CutoffRule value;
  final ValueChanged<CutoffRule> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: AppColors.charcoal500,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _DaysStepper(
              value: value.daysBefore,
              onChanged: (d) => onChanged(value.copyWith(daysBefore: d)),
            ),
            const Text(
              'day(s) before, at',
              style: TextStyle(fontSize: 13, color: AppColors.charcoal600),
            ),
            _TimeButton(
              time: value.time,
              onChanged: (t) => onChanged(value.copyWith(time: t)),
            ),
          ],
        ),
      ],
    );
  }
}

class _DaysStepper extends StatelessWidget {
  const _DaysStepper({required this.value, required this.onChanged});

  static const _min = 0;
  static const _max = 30;

  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 38,
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.cream300),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _btn(Icons.remove_rounded, value > _min ? () => onChanged(value - 1) : null),
          SizedBox(
            width: 34,
            child: Center(
              child: Text('$value', style: AppTypography.mono(size: 14, weight: FontWeight.w600)),
            ),
          ),
          _btn(Icons.add_rounded, value < _max ? () => onChanged(value + 1) : null),
        ],
      ),
    );
  }

  Widget _btn(IconData icon, VoidCallback? onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Icon(
          icon,
          size: 18,
          color: onTap == null ? AppColors.charcoal300 : AppColors.charcoal700,
        ),
      ),
    );
  }
}

class _TimeButton extends StatelessWidget {
  const _TimeButton({required this.time, required this.onChanged});

  final String time;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.charcoal800,
        side: const BorderSide(color: AppColors.cream300),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        minimumSize: const Size(0, 38),
      ),
      onPressed: () async {
        final picked = await showTimePicker(
          context: context,
          initialTime: _parseHHmm(time),
        );
        if (picked != null) onChanged(_fmtHHmm(picked));
      },
      icon: const Icon(Icons.schedule_rounded, size: 16),
      label: Text(_timeLabel(time)),
    );
  }
}

// ==================== Menu chooser (full menu vs pick products) ====================

/// Result of the menu chooser: [ids] == null means "offer the full menu".
class _MenuResult {
  const _MenuResult(this.ids);
  final List<String>? ids;
}

Future<_MenuResult?> _showMenuChooser(
  BuildContext context, {
  required String title,
  required List<String>? initial,
}) {
  return showModalBottomSheet<_MenuResult>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _MenuChooserSheet(title: title, initial: initial),
  );
}

class _MenuChooserSheet extends ConsumerStatefulWidget {
  const _MenuChooserSheet({required this.title, required this.initial});
  final String title;
  final List<String>? initial;

  @override
  ConsumerState<_MenuChooserSheet> createState() => _MenuChooserSheetState();
}

class _MenuChooserSheetState extends ConsumerState<_MenuChooserSheet> {
  final _query = TextEditingController();
  late bool _full = widget.initial == null;
  late final Set<String> _selected = {...(widget.initial ?? const [])};
  // Snapshot of the selection when the sheet opened. The list floats these to the
  // top; toggling updates the checkbox but not the order, so rows don't jump
  // under your finger. Re-opening the sheet re-snapshots.
  late final Set<String> _openSelected = {..._selected};

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _toggle(String id, bool on) {
    setState(() => on ? _selected.add(id) : _selected.remove(id));
  }

  @override
  Widget build(BuildContext context) {
    final dishesAsync = ref.watch(dailyDishesProvider);

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.78,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(widget.title, style: AppTypography.display(size: 20)),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              title: const Text('Offer all daily dishes'),
              subtitle: const Text('Every dish in your Dishes catalog is available this day'),
              value: _full,
              onChanged: (v) => setState(() => _full = v),
            ),
            if (_full)
              const Expanded(
                child: Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'All your daily dishes will be offered this day.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.charcoal500),
                    ),
                  ),
                ),
              )
            else ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: TextField(
                  controller: _query,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    hintText: 'Search dishes…',
                    prefixIcon: Icon(Icons.search_rounded, size: 20),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  children: [
                    Text(
                      '${_selected.length} selected',
                      style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
                    ),
                    const Spacer(),
                    if (_selected.isNotEmpty)
                      TextButton(
                        onPressed: () => setState(_selected.clear),
                        child: const Text('Clear all'),
                      ),
                  ],
                ),
              ),
              Expanded(child: _dishList(dishesAsync)),
            ],
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: SizedBox(
                  height: 50,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(
                      context,
                      _MenuResult(_full ? null : _selected.toList()),
                    ),
                    child: const Text('Done'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dishList(AsyncValue<List<DailyDish>> dishesAsync) {
    return dishesAsync.when(
      loading: () => const SkeletonList(items: 6),
      error: (err, _) => ErrorState(
        message: err is ApiException ? err.message : "We couldn't load your daily dishes.",
        onRetry: () => ref.invalidate(dailyDishesProvider),
      ),
      data: (allDishes) {
        // Only active dishes can be scheduled. A selected-but-archived dish stays
        // in `_selected` (preserved on Done) even though it isn't listed here.
        final q = _query.text.trim().toLowerCase();
        final dishes = allDishes.where((d) {
          if (!d.isActive) return false;
          if (q.isEmpty) return true;
          return d.name.toLowerCase().contains(q) ||
              (d.description?.toLowerCase().contains(q) ?? false);
        }).toList();
        if (dishes.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                allDishes.isEmpty
                    ? 'No dishes yet. Add them under Pre-Orders → Dishes.'
                    : 'No dishes match your search.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.charcoal400),
              ),
            ),
          );
        }
        // Selected dishes float to the top (in selection-stable name order), then
        // the rest — so the day's chosen menu is visible without scrolling.
        dishes.sort((a, b) {
          final aSel = _openSelected.contains(a.id);
          final bSel = _openSelected.contains(b.id);
          if (aSel != bSel) return aSel ? -1 : 1;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
        return ListView.separated(
          padding: const EdgeInsets.only(bottom: 8),
          itemCount: dishes.length,
          separatorBuilder: (_, __) => const Divider(height: 1, color: AppColors.cream100),
          itemBuilder: (_, i) {
            final d = dishes[i];
            return CheckboxListTile(
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              value: _selected.contains(d.id),
              onChanged: (v) => _toggle(d.id, v ?? false),
              title: Text(d.name),
              subtitle: Text(
                d.description == null || d.description!.isEmpty
                    ? Formatters.money(d.sellingPrice)
                    : '${Formatters.money(d.sellingPrice)} · ${d.description}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            );
          },
        );
      },
    );
  }
}

// ==================== Calendar (per-date exceptions) ====================

class _CalendarTab extends ConsumerStatefulWidget {
  const _CalendarTab({required this.link});
  final PrivateLink? link;

  @override
  ConsumerState<_CalendarTab> createState() => _CalendarTabState();
}

class _CalendarTabState extends ConsumerState<_CalendarTab>
    with AutomaticKeepAliveClientMixin {
  late DateTime _month = DateTime(DateTime.now().year, DateTime.now().month, 1);

  @override
  bool get wantKeepAlive => true;

  ({String linkId, String from, String to}) _monthKey(String linkId) => (
        linkId: linkId,
        from: _iso(DateTime(_month.year, _month.month, 1)),
        to: _iso(DateTime(_month.year, _month.month + 1, 0)),
      );

  void _shiftMonth(int delta) =>
      setState(() => _month = DateTime(_month.year, _month.month + delta, 1));

  Future<void> _openSheet(PrivateLink link, DateTime date, DateOverride? current) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _DateOverrideSheet(
        linkId: link.id,
        date: date,
        initial: current,
        weekdayRule: _weekdayRuleFor(link, date),
      ),
    );
    if (saved == true && mounted) {
      ref.invalidate(_monthOverridesProvider(_monthKey(link.id)));
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final link = widget.link;
    if (link == null) return const _PickLinkPrompt();

    final key = _monthKey(link.id);
    final overridesAsync = ref.watch(_monthOverridesProvider(key));
    final overrides = overridesAsync.valueOrNull ?? const <String, DateOverride>{};

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        // A 7-column grid stretched across a desktop window turns each day into
        // a huge empty tile; cap it at a readable width and centre it.
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _monthHeader(),
                if (overridesAsync.isLoading)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
                if (overridesAsync.hasError && !overridesAsync.isLoading)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(
                      children: [
                        const Icon(Icons.error_outline_rounded,
                            size: 18, color: AppColors.danger),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            "Couldn't load this month's exceptions.",
                            style: TextStyle(fontSize: 13, color: AppColors.charcoal600),
                          ),
                        ),
                        TextButton(
                          onPressed: () => ref.invalidate(_monthOverridesProvider(key)),
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 12),
                const _WeekdayHeaderRow(),
                const SizedBox(height: 6),
                _grid(link, overrides),
                const SizedBox(height: 16),
                const _CalendarLegend(),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _monthHeader() {
    return Row(
      children: [
        IconButton(
          icon: const Icon(Icons.chevron_left_rounded),
          onPressed: () => _shiftMonth(-1),
        ),
        Expanded(
          child: Center(
            child: Text(
              DateFormat('MMMM yyyy').format(_month),
              style: AppTypography.display(size: 18),
            ),
          ),
        ),
        IconButton(
          icon: const Icon(Icons.chevron_right_rounded),
          onPressed: () => _shiftMonth(1),
        ),
      ],
    );
  }

  Widget _grid(PrivateLink link, Map<String, DateOverride> overrides) {
    final first = DateTime(_month.year, _month.month, 1);
    final lead = first.weekday % 7; // Sunday-first leading blanks
    final days = DateTime(_month.year, _month.month + 1, 0).day;
    final today = DateTime.now();

    // Cutoffs resolve in UTC on the server (Ghana is UTC+0), so compare against
    // UTC here too rather than the admin device's local clock.
    final nowUtc = DateTime.now().toUtc();

    final cells = <Widget>[
      for (var i = 0; i < lead; i++) const SizedBox.shrink(),
    ];
    for (var d = 1; d <= days; d++) {
      final date = DateTime(_month.year, _month.month, d);
      final dayOverride = overrides[_iso(date)];
      cells.add(
        _DayCell(
          date: date,
          state: _dayState(link, date, dayOverride, nowUtc),
          isToday: _isSameDate(date, today),
          onTap: () => _openSheet(link, date, dayOverride),
        ),
      );
    }

    return GridView.count(
      crossAxisCount: 7,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 6,
      crossAxisSpacing: 6,
      childAspectRatio: 0.86,
      children: cells,
    );
  }
}

class _WeekdayHeaderRow extends StatelessWidget {
  const _WeekdayHeaderRow();

  static const _labels = ['Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa'];

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (final l in _labels)
          Expanded(
            child: Center(
              child: Text(
                l,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.charcoal400,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Fill opacity for a closed day. Must stay far enough from `brand50` that the
/// two read as different states at a glance — see the note in [_DayCell].
const double _kClosedTint = 0.18;

/// One day of the month, showing the menu a customer actually gets. Days that
/// simply follow the weekly rota are drawn the same as customised ones — only
/// the corner marker distinguishes them — because a blank cell reads as "no
/// menu here" when in fact the rota covers every date forever.
class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.date,
    required this.state,
    required this.isToday,
    required this.onTap,
  });

  final DateTime date;
  final _DayState state;
  final bool isToday;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color bg;
    final Color fg;
    final String label;

    if (state.closed) {
      // Deliberately stronger than the old 0.08: over white that landed on
      // #FAEFEF, indistinguishable from the brand50 (#FEF3EE) used for open
      // days — fine when only exceptions were tinted, misleading now that
      // every cell carries a fill.
      bg = AppColors.danger.withValues(alpha: _kClosedTint);
      fg = AppColors.danger;
      label = 'Closed';
    } else {
      final n = state.dishCount;
      label = n == null ? 'All dishes' : '$n dish${n == 1 ? '' : 'es'}';
      if (state.deadlinePassed) {
        // The menu is still correct — it just can't be booked any more.
        bg = Colors.transparent;
        fg = AppColors.charcoal400;
      } else {
        bg = AppColors.brand50;
        fg = AppColors.brand700;
      }
    }

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(10),
          border: isToday
              ? Border.all(color: AppColors.brand400, width: 1.5)
              : Border.all(color: AppColors.cream200),
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '${date.day}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: state.pinned ? FontWeight.w700 : FontWeight.w500,
                      color: fg,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w500,
                          color: fg.withValues(alpha: 0.85),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // Pinned days no longer track the rota, so a later rota edit won't
            // reach them — worth flagging even though the menu looks identical.
            if (state.pinned)
              Positioned(
                top: 4,
                right: 4,
                child: Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: state.closed ? AppColors.danger : AppColors.brand500,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CalendarLegend extends StatelessWidget {
  const _CalendarLegend();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 16,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const _LegendSwatch(color: AppColors.brand50, label: 'Open for pre-orders'),
            const _LegendSwatch(color: Colors.transparent, label: 'Deadline passed'),
            _LegendSwatch(
              color: AppColors.danger.withValues(alpha: _kClosedTint),
              label: 'Closed',
            ),
            const _LegendDot(color: AppColors.brand500, label: 'Custom day'),
          ],
        ),
        const SizedBox(height: 10),
        const Text(
          'Every day already serves its weekday rota — days without a dot are '
          'covered automatically, however far ahead you look. Tap a day only to '
          'override that one date; it then stops following the rota.',
          style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
        ),
      ],
    );
  }
}

class _LegendSwatch extends StatelessWidget {
  const _LegendSwatch({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
            border: Border.all(color: AppColors.cream300),
          ),
        ),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(fontSize: 12, color: AppColors.charcoal600)),
      ],
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(fontSize: 12, color: AppColors.charcoal600)),
      ],
    );
  }
}

class _DateOverrideSheet extends ConsumerStatefulWidget {
  const _DateOverrideSheet({
    required this.linkId,
    required this.date,
    required this.initial,
    required this.weekdayRule,
  });

  final String linkId;
  final DateTime date;
  final DateOverride? initial;
  final DayRule weekdayRule;

  @override
  ConsumerState<_DateOverrideSheet> createState() => _DateOverrideSheetState();
}

class _DateOverrideSheetState extends ConsumerState<_DateOverrideSheet> {
  late bool _closed;
  late CutoffRule _order;
  late CutoffRule _cancel;
  late List<String>? _menu; // null == full menu
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final ov = widget.initial;
    final base = widget.weekdayRule;
    _closed = ov == null ? !base.enabled : (ov.closed == true || ov.enabled == false);
    _order = ov?.orderCutoff ?? base.orderCutoff;
    _cancel = ov?.cancelCutoff ?? base.cancelCutoff;
    _menu = ov == null
        ? base.menuProductIds
        : (ov.hasMenuKey ? ov.menuProductIds : base.menuProductIds);
  }

  Future<void> _pickMenu() async {
    final res = await _showMenuChooser(
      context,
      title: 'Menu for ${DateFormat('d MMM').format(widget.date)}',
      initial: _menu,
    );
    if (res == null || !mounted) return;
    setState(() => _menu = res.ids);
  }

  Future<void> _commit(DateOverride? override) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(preOrdersRepositoryProvider)
          .setOverride(widget.linkId, _iso(widget.date), override);
      if (!mounted) return;
      Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _saving = false;
      });
    }
  }

  void _save() {
    final override = _closed
        ? const DateOverride(closed: true, enabled: false)
        : DateOverride(
            closed: false,
            enabled: true,
            orderCutoff: _order,
            cancelCutoff: _cancel,
            menuProductIds: _menu,
            hasMenuKey: true,
          );
    _commit(override);
  }

  @override
  Widget build(BuildContext context) {
    final menuLabel = _menu == null
        ? 'Full menu'
        : '${_menu!.length} item${_menu!.length == 1 ? '' : 's'}';
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              DateFormat('EEEE, d MMMM').format(widget.date),
              style: AppTypography.display(size: 20),
            ),
            const SizedBox(height: 4),
            // Spelling out the trade-off here is what stops a tenant "filling
            // in" dates that the rota already covers: a saved override pins the
            // date, so later rota edits silently stop reaching it.
            Text(
              widget.initial == null
                  ? 'This date already follows your '
                      '${kWeekdayLabels[_weekdayKeyFor(widget.date)]} rota. Saving '
                      'pins it to this date only — later rota changes will not reach it.'
                  : 'This date is pinned and no longer follows your weekly rota. '
                      'Reset it to track the rota again.',
              style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            Container(
              decoration: BoxDecoration(
                border: Border.all(color: AppColors.cream200),
                borderRadius: BorderRadius.circular(12),
              ),
              child: SwitchListTile(
                title: const Text('Accept pre-orders'),
                subtitle: Text(_closed ? 'Closed on this date' : 'Open for pre-orders'),
                value: !_closed,
                onChanged: (v) => setState(() => _closed = !v),
              ),
            ),
            if (!_closed) ...[
              const SizedBox(height: 16),
              _CutoffRow(
                label: 'Order deadline',
                value: _order,
                onChanged: (c) => setState(() => _order = c),
              ),
              const SizedBox(height: 14),
              _CutoffRow(
                label: 'Cancellation cutoff',
                value: _cancel,
                onChanged: (c) => setState(() => _cancel = c),
              ),
              const SizedBox(height: 16),
              InkWell(
                onTap: _pickMenu,
                borderRadius: BorderRadius.circular(12),
                child: InputDecorator(
                  decoration: const InputDecoration(labelText: 'Menu offered'),
                  child: Row(
                    children: [
                      Expanded(child: Text(menuLabel)),
                      const Icon(Icons.restaurant_menu_rounded,
                          size: 18, color: AppColors.charcoal400),
                    ],
                  ),
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
            ],
            const SizedBox(height: 20),
            if (widget.initial != null) ...[
              SizedBox(
                width: double.infinity,
                height: 48,
                child: OutlinedButton.icon(
                  onPressed: _saving ? null : () => _commit(null),
                  icon: const Icon(Icons.restart_alt_rounded, size: 18),
                  label: const Text('Reset to weekday default'),
                ),
              ),
              const SizedBox(height: 10),
            ],
            SizedBox(
              width: double.infinity,
              height: 50,
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: Text(_saving ? 'Saving…' : 'Save'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ==================== Duplicate week ====================

class _DuplicateTab extends ConsumerStatefulWidget {
  const _DuplicateTab({required this.link});
  final PrivateLink? link;

  @override
  ConsumerState<_DuplicateTab> createState() => _DuplicateTabState();
}

class _DuplicateTabState extends ConsumerState<_DuplicateTab>
    with AutomaticKeepAliveClientMixin {
  late DateTime _fromWeek;
  late DateTime _toWeek;
  bool _working = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    final thisSunday = _snapToSunday(DateTime.now());
    _fromWeek = thisSunday;
    _toWeek = thisSunday.add(const Duration(days: 7));
  }

  Future<void> _pickWeek({required bool isFrom}) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: isFrom ? _fromWeek : _toWeek,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      helpText: isFrom ? 'Copy FROM week' : 'Copy TO week',
    );
    if (picked == null) return;
    setState(() {
      final sunday = _snapToSunday(picked);
      if (isFrom) {
        _fromWeek = sunday;
      } else {
        _toWeek = sunday;
      }
    });
  }

  Future<void> _duplicate() async {
    final link = widget.link;
    if (link == null || _working) return;
    setState(() => _working = true);
    try {
      final copied = await ref
          .read(preOrdersRepositoryProvider)
          .duplicateWeek(link.id, _iso(_fromWeek), _iso(_toWeek));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Copied $copied day(s) to the week of ${Formatters.date(_toWeek)}',
          ),
        ),
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (widget.link == null) return const _PickLinkPrompt();
    final sameWeek = _iso(_fromWeek) == _iso(_toWeek);

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      children: [
        const Text(
          "Copy a whole week of this link's daily menus (each day's dishes, "
          'open/closed state and cutoffs) onto another week. Both weeks run '
          'Sunday to Saturday.',
          style: TextStyle(color: AppColors.charcoal500),
        ),
        const SizedBox(height: 20),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _weekField(label: 'Copy FROM week', sunday: _fromWeek, isFrom: true),
              const SizedBox(height: 14),
              _weekField(label: 'Copy TO week', sunday: _toWeek, isFrom: false),
              if (sameWeek) ...[
                const SizedBox(height: 10),
                const Text(
                  'Pick a different target week.',
                  style: TextStyle(fontSize: 12, color: AppColors.danger),
                ),
              ],
              const SizedBox(height: 20),
              SizedBox(
                height: 50,
                child: FilledButton.icon(
                  onPressed: (_working || sameWeek) ? null : _duplicate,
                  icon: _working
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(
                              strokeWidth: 2.4, color: Colors.white),
                        )
                      : const Icon(Icons.copy_all_rounded, size: 18),
                  label: Text(_working ? 'Copying…' : 'Duplicate week'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _weekField({
    required String label,
    required DateTime sunday,
    required bool isFrom,
  }) {
    return InputDecorator(
      decoration: InputDecoration(labelText: label, helperText: _weekSpan(sunday)),
      child: InkWell(
        onTap: () => _pickWeek(isFrom: isFrom),
        child: Row(
          children: [
            Expanded(child: Text(Formatters.date(sunday))),
            const Icon(Icons.event_rounded, size: 18, color: AppColors.charcoal500),
          ],
        ),
      ),
    );
  }
}
