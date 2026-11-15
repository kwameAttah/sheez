import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../roles/data/roles_repository.dart';
import '../data/meal_attendance.dart';
import '../data/meal_programmes_models.dart';
import '../data/meal_programmes_repository.dart';
import 'meal_programmes_page.dart';

/// Who ate and who did not: a day, a week, a month or any dates, for one
/// programme, one meal and one class if wanted. Read-only.
///
/// A single day is a roll call (who did not eat, first). A longer stretch is
/// the school register: a row per child, a square per day the canteen served.

enum ReportPeriod { day, week, month, custom }

const _amber = Color(0xFF9A6B14);
const _muted = TextStyle(fontSize: 13, color: AppColors.charcoal500);
final _dayFmt = DateFormat('EEEE d MMMM');
final _shortFmt = DateFormat('EEE d MMM');

DateTime _d(DateTime x) => DateTime(x.year, x.month, x.day);

/// The dates a period covers around [anchor].
({DateTime from, DateTime to}) reportRange(ReportPeriod period, DateTime anchor, {DateTimeRange? custom}) {
  final a = _d(anchor);
  return switch (period) {
    ReportPeriod.day => (from: a, to: a),
    ReportPeriod.week => (from: a.subtract(Duration(days: a.weekday - 1)), to: a.add(Duration(days: 7 - a.weekday))),
    ReportPeriod.month => (from: DateTime(a.year, a.month, 1), to: DateTime(a.year, a.month + 1, 0)),
    ReportPeriod.custom => (from: _d(custom?.start ?? a), to: _d(custom?.end ?? a)),
  };
}

/// The report as a CSV that opens in Excel: a few lines saying what it is, then
/// a row per person with a column per day meals were served.
String attendanceCsv(AttendanceReport r, {String meal = 'All meals'}) {
  String q(Object? v) {
    final s = '${v ?? ''}';
    return RegExp(r'[",\n]').hasMatch(s) ? '"${s.replaceAll('"', '""')}"' : s;
  }

  final counted = [for (var i = 0; i < r.days.length; i++) if (r.days[i].kind.counted) i];
  final out = StringBuffer()
    ..writeln([q('Programme'), q('${r.institutionName} · ${r.programmeName}')].join(','))
    ..writeln([q('Period'), q('${r.from} to ${r.to}')].join(','))
    ..writeln([q('Meal'), q(meal)].join(','))
    ..writeln([q(r.isSchool ? 'Class' : 'Department'), q(r.group ?? 'All')].join(','))
    ..writeln([q('Meals eaten'), q('${r.totals.served} of ${r.totals.expected}${r.totals.rate == null ? '' : ' (${r.totals.rate}%)'}')].join(','))
    ..writeln([q('Days counted'), q('${r.countedDays}${r.noMealDays > 0 ? ' (${r.noMealDays} with no meals recorded, not counted)' : ''}')].join(','))
    ..writeln()
    ..writeln([
      'Name',
      r.isSchool ? 'Class' : 'Department',
      'Meals eaten',
      'Meals expected',
      'Missed',
      'Rate %',
      'Last ate',
      if (r.hasMarks) for (final i in counted) r.days[i].date,
    ].map(q).join(','));
  for (final p in r.persons) {
    out.writeln([
      p.name,
      p.group,
      p.served,
      p.expected,
      p.missed,
      p.rate ?? '',
      p.lastAte ?? '',
      if (r.hasMarks)
        for (final i in counted)
          switch (p.marks![i]) {
            AttendanceMark.ate => 'Ate',
            AttendanceMark.some => 'Some',
            AttendanceMark.missed => 'Did not eat',
            AttendanceMark.notOnList => 'Not on the list',
            AttendanceMark.notCounted => '',
          },
    ].map(q).join(','));
  }
  return out.toString();
}

/// The report as a PDF: what it covers, by class, and everyone (with the
/// register squares when the stretch is a month or less).
Future<Uint8List> attendancePdf(AttendanceReport r, {String meal = 'All meals'}) async {
  final counted = [for (var i = 0; i < r.days.length; i++) if (r.days[i].kind.counted) i];
  final grid = r.hasMarks && counted.isNotEmpty && counted.length <= 31;
  final ateBg = PdfColor.fromInt(AppColors.sage100.toARGB32());
  final missedBg = PdfColor.fromInt(AppColors.brand100.toARGB32());
  final doc = pw.Document(title: '${r.programmeName} meal report');
  final head = pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9);
  const cell = pw.TextStyle(fontSize: 8.5);
  doc.addPage(
    pw.MultiPage(
      pageFormat: grid && counted.length > 10 ? PdfPageFormat.a4.landscape : PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      build: (_) => [
        pw.Text(r.institutionName, style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
        pw.Text('${r.programmeName}: who ate', style: pw.TextStyle(font: pw.Font.timesBold(), fontSize: 20)),
        pw.SizedBox(height: 4),
        pw.Text(
          '${r.from} to ${r.to} · $meal${r.group == null ? '' : ' · ${r.group}'} · '
          '${r.totals.served} of ${r.totals.expected} meals eaten${r.totals.rate == null ? '' : ' (${r.totals.rate}%)'} · '
          '${r.countedDays} days counted${r.noMealDays > 0 ? ', ${r.noMealDays} with no meals recorded' : ''}',
          style: const pw.TextStyle(fontSize: 10),
        ),
        pw.SizedBox(height: 14),
        if (r.groups.length > 1) ...[
          pw.Text(r.isSchool ? 'By class' : 'By department', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          pw.TableHelper.fromTextArray(
            headerStyle: head,
            cellStyle: cell,
            headers: [r.isSchool ? 'Class' : 'Department', 'People', 'Meals eaten', 'Missed', 'Rate'],
            data: [for (final g in r.groups) [g.group, '${g.people}', '${g.served} of ${g.expected}', '${g.missed}', g.rate == null ? '' : '${g.rate}%']],
          ),
          pw.SizedBox(height: 14),
        ],
        pw.Text('Everyone, most missed first', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 4),
        pw.TableHelper.fromTextArray(
          headerStyle: head,
          cellStyle: cell,
          cellAlignments: {for (var c = 2; c < 6 + (grid ? counted.length : 0); c++) c: pw.Alignment.center},
          headers: [
            'Name',
            r.isSchool ? 'Class' : 'Dept',
            if (grid) for (final i in counted) DateFormat('d/M').format(r.days[i].day),
            'Eaten',
            'Missed',
            'Rate',
            'Last ate',
          ],
          data: [
            for (final p in r.persons)
              [
                p.name,
                p.group,
                if (grid)
                  for (final i in counted)
                    switch (p.marks![i]) {
                      AttendanceMark.ate => 'Y',
                      AttendanceMark.some => '½',
                      AttendanceMark.missed => 'X',
                      _ => '',
                    },
                '${p.served}/${p.expected}',
                '${p.missed}',
                p.rate == null ? '' : '${p.rate}%',
                p.lastAte ?? '',
              ],
          ],
          cellDecoration: grid
              ? (index, data, rowNum) => data == 'Y'
                  ? pw.BoxDecoration(color: ateBg)
                  : data == 'X'
                      ? pw.BoxDecoration(color: missedBg)
                      : const pw.BoxDecoration()
              : null,
        ),
        pw.SizedBox(height: 8),
        if (grid) pw.Text('Y ate · X did not eat · ½ some of the meals · blank: not on the list that day', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
      ],
    ),
  );
  return doc.save();
}

class MealReportsPage extends ConsumerStatefulWidget {
  const MealReportsPage({super.key, this.programmeId, this.today});

  /// Open on this programme (from a programme's "Who ate" button).
  final String? programmeId;

  /// Today, for tests. Defaults to the device's date.
  final DateTime? today;

  @override
  ConsumerState<MealReportsPage> createState() => _MealReportsPageState();
}

class _MealReportsPageState extends ConsumerState<MealReportsPage> {
  late final DateTime _today = _d(widget.today ?? DateTime.now());
  late String? _programmeId = widget.programmeId;
  ReportPeriod _period = ReportPeriod.week;
  late DateTime _anchor = _today;
  DateTimeRange? _custom;
  String? _slotId;
  String? _group;
  bool _everyone = false;
  AttendanceReport? _last;

  ({DateTime from, DateTime to}) get _range => reportRange(_period, _anchor, custom: _custom);

  String get _rangeLabel {
    final r = _range;
    return switch (_period) {
      ReportPeriod.day => r.from == _today ? 'Today' : _dayFmt.format(r.from),
      ReportPeriod.week => 'Week of ${DateFormat('d MMM').format(r.from)}',
      ReportPeriod.month => DateFormat('MMMM yyyy').format(r.from),
      ReportPeriod.custom => '${_shortFmt.format(r.from)} to ${_shortFmt.format(r.to)}',
    };
  }

  bool get _canGoForward => _period != ReportPeriod.custom && _shifted(1).from.isBefore(_today.add(const Duration(days: 1)));

  ({DateTime from, DateTime to}) _shifted(int dir) {
    final a = switch (_period) {
      ReportPeriod.day => _anchor.add(Duration(days: dir)),
      ReportPeriod.week => _anchor.add(Duration(days: 7 * dir)),
      ReportPeriod.month => DateTime(_anchor.year, _anchor.month + dir, 1),
      ReportPeriod.custom => _anchor,
    };
    return reportRange(_period, a);
  }

  void _shift(int dir) => setState(() {
        _anchor = switch (_period) {
          ReportPeriod.day => _anchor.add(Duration(days: dir)),
          ReportPeriod.week => _anchor.add(Duration(days: 7 * dir)),
          ReportPeriod.month => DateTime(_anchor.year, _anchor.month + dir, 1),
          ReportPeriod.custom => _anchor,
        };
      });

  Future<void> _pickCustom() async {
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: _today,
      initialDateRange: _custom ?? DateTimeRange(start: _range.from, end: _range.to.isAfter(_today) ? _today : _range.to),
    );
    if (r != null) {
      setState(() {
        _custom = r;
        _period = ReportPeriod.custom;
      });
    }
  }

  Future<void> _pickDay() async {
    final d = await showDatePicker(context: context, initialDate: _anchor.isAfter(_today) ? _today : _anchor, firstDate: DateTime(2024), lastDate: _today);
    if (d != null) {
      setState(() {
        _period = ReportPeriod.day;
        _anchor = d;
      });
    }
  }

  void _openDay(String date) => setState(() {
        _period = ReportPeriod.day;
        _anchor = DateTime.parse(date);
      });

  String _mealName(AttendanceReport r) =>
      _slotId == null ? (r.slots.length == 1 ? r.slots.first.name : 'All meals') : (r.slots.where((s) => s.id == _slotId).firstOrNull?.name ?? 'Meal');

  Future<void> _export(AttendanceReport r, String kind) async {
    try {
      final base = '${r.programmeName}-${r.from}-to-${r.to}'.replaceAll(RegExp(r'[^A-Za-z0-9-]+'), '-');
      if (kind == 'csv') {
        // A byte-order mark so Excel reads the names as UTF-8.
        final bytes = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(attendanceCsv(r, meal: _mealName(r)))]);
        await Share.shareXFiles([XFile.fromData(bytes, name: '$base.csv', mimeType: 'text/csv')], fileNameOverrides: ['$base.csv']);
      } else {
        final bytes = await attendancePdf(r, meal: _mealName(r));
        await Share.shareXFiles([XFile.fromData(bytes, name: '$base.pdf', mimeType: 'application/pdf')], fileNameOverrides: ['$base.pdf']);
      }
    } catch (e) {
      if (mounted) mpShowError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(permissionsProvider).can('meal_programmes.view')) {
      return const Scaffold(
        body: EmptyState(
          icon: Icons.lock_outline_rounded,
          title: 'You do not have access to meal reports',
          message: 'Ask the store owner to give your role access on the Roles page.',
        ),
      );
    }
    final institutions = ref.watch(mpInstitutionsProvider);
    final programmes = [
      for (final i in institutions.valueOrNull ?? const <MpInstitution>[])
        for (final p in i.programmes)
          if (!p.isDraft) p,
    ];
    final selected = programmes.where((p) => p.id == _programmeId).firstOrNull ??
        programmes.where((p) => p.isLive).firstOrNull ??
        programmes.firstOrNull;
    AsyncValue<AttendanceReport>? report;
    if (selected != null) {
      final r = _range;
      final now = ref.watch(mealAttendanceProvider((
        programmeId: selected.id,
        from: mpIsoDate(r.from),
        to: mpIsoDate(r.to),
        slotId: _slotId,
        group: _group,
      )));
      report = now;
      final v = now.valueOrNull;
      if (v != null) _last = v;
    }
    final shown = report?.valueOrNull ?? (_last?.programmeId == selected?.id ? _last : null);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Meal reports'),
        actions: [
          if (shown != null)
            PopupMenuButton<String>(
              key: const Key('report-export'),
              tooltip: 'Download',
              icon: const Icon(Icons.download_rounded),
              onSelected: (k) => _export(shown, k),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'csv', child: Text('For Excel (CSV)')),
                PopupMenuItem(value: 'pdf', child: Text('PDF to print')),
              ],
            ),
        ],
      ),
      body: SafeArea(
        child: institutions.isLoading && programmes.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : selected == null
                ? const EmptyState(
                    icon: Icons.fact_check_outlined,
                    title: 'No programme to report on yet',
                    message: 'Reports appear once a programme has gone live and meals are served.',
                  )
                : Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1180),
                      child: ListView(
                        key: const Key('report-list'),
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                        children: [
                          _controls(programmes, selected, shown),
                          if (report != null && report.isLoading) const LinearProgressIndicator(minHeight: 2) else const SizedBox(height: 2),
                          const SizedBox(height: 12),
                          if (shown == null && report?.hasError == true)
                            Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                children: [
                                  Text(mpErrorText(report!.error!), textAlign: TextAlign.center),
                                  TextButton(onPressed: () => ref.invalidate(mealAttendanceProvider), child: const Text('Try again')),
                                ],
                              ),
                            )
                          else if (shown == null)
                            const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator()))
                          else if (shown.singleDay)
                            ..._dayView(shown)
                          else
                            ..._rangeView(shown),
                        ],
                      ),
                    ),
                  ),
      ),
    );
  }

  Widget _controls(List<MpProgramme> programmes, MpProgramme selected, AttendanceReport? r) {
    final slots = r?.slots ?? selected.slots.map((s) => (id: s.id, name: s.name)).toList();
    final groups = r?.allGroups ?? const <String>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (programmes.length > 1)
          PopupMenuButton<String>(
            key: const Key('report-programme'),
            tooltip: 'Choose a programme',
            onSelected: (id) => setState(() {
              _programmeId = id;
              _slotId = null;
              _group = null;
            }),
            itemBuilder: (_) => [
              for (final p in programmes) PopupMenuItem(value: p.id, child: Text('${p.institutionName} · ${p.name}')),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      '${selected.institutionName} · ${selected.name}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                  ),
                  const Icon(Icons.expand_more_rounded),
                ],
              ),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text('${selected.institutionName} · ${selected.name}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SegmentedButton<ReportPeriod>(
              key: const Key('report-period'),
              showSelectedIcon: false,
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              segments: const [
                ButtonSegment(value: ReportPeriod.day, label: Text('Day')),
                ButtonSegment(value: ReportPeriod.week, label: Text('Week')),
                ButtonSegment(value: ReportPeriod.month, label: Text('Month')),
                ButtonSegment(value: ReportPeriod.custom, label: Text('Dates')),
              ],
              selected: {_period},
              onSelectionChanged: (s) {
                final p = s.first;
                if (p == ReportPeriod.custom) {
                  _pickCustom();
                } else {
                  setState(() => _period = p);
                }
              },
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_period != ReportPeriod.custom)
                  IconButton(key: const Key('report-back'), tooltip: 'Earlier', onPressed: () => _shift(-1), icon: const Icon(Icons.chevron_left_rounded)),
                TextButton(
                  key: const Key('report-range'),
                  onPressed: _period == ReportPeriod.day ? _pickDay : _pickCustom,
                  child: Text(_rangeLabel, style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                if (_period != ReportPeriod.custom)
                  IconButton(
                    key: const Key('report-forward'),
                    tooltip: 'Later',
                    onPressed: _canGoForward ? () => _shift(1) : null,
                    icon: const Icon(Icons.chevron_right_rounded),
                  ),
              ],
            ),
          ],
        ),
        if (slots.length > 1 || groups.length > 1) ...[
          const SizedBox(height: 4),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                if (slots.length > 1) ...[
                  for (final s in [null, ...slots])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        key: Key('report-slot-${s?.id ?? 'all'}'),
                        showCheckmark: false,
                        label: Text(s?.name ?? 'All meals'),
                        selected: _slotId == s?.id,
                        onSelected: (_) => setState(() => _slotId = s?.id),
                      ),
                    ),
                  const SizedBox(width: 10),
                ],
                if (groups.length > 1)
                  for (final g in [null, ...groups])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        key: Key('report-group-${g ?? 'all'}'),
                        showCheckmark: false,
                        label: Text(g ?? (selected.isSchool ? 'All classes' : 'All departments')),
                        selected: _group == g,
                        onSelected: (_) => setState(() => _group = g),
                      ),
                    ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  // ── One day: a roll call ────────────────────────────────────────────────

  List<Widget> _dayView(AttendanceReport r) {
    final day = r.days.first;
    final meal = _mealName(r).toLowerCase();
    if (!day.kind.counted) {
      final why = switch (day.kind) {
        AttendanceDayKind.notYet => 'Nobody has been served yet today.',
        AttendanceDayKind.noMeals => 'No meal was recorded for anyone on this day, so it is not counted: a holiday, or the canteen was shut.',
        AttendanceDayKind.off => '${DateFormat('EEEE').format(day.day)} is not one of ${r.programmeName}\'s serving days.',
        AttendanceDayKind.outside => '${r.programmeName} was not running on this day.',
        _ => 'This day has not come yet.',
      };
      return [
        _Hero(headline: day.kind.note, detail: '${_dayFmt.format(day.day)}. $why', served: 0, expected: 0),
      ];
    }
    final ate = r.persons.where((p) => p.served > 0).toList()..sort((a, b) => a.name.compareTo(b.name));
    final missed = r.persons.where((p) => p.served == 0).toList()
      ..sort((a, b) => a.group.compareTo(b.group) != 0 ? a.group.compareTo(b.group) : a.name.compareTo(b.name));
    final people = r.isSchool ? 'children' : 'people';
    return [
      _Hero(
        headline: '${ate.length} of ${r.persons.length} ate${meal == 'all meals' ? '' : ' $meal'}',
        detail: '${_dayFmt.format(day.day)}. ${missed.isEmpty ? 'Everyone on the list ate.' : '${missed.length} did not.'}',
        served: day.served,
        expected: day.expected,
      ),
      const SizedBox(height: 16),
      LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 760;
          final left = _NameList(
            key: const Key('report-missed'),
            title: 'Did not eat (${missed.length})',
            tone: AppColors.brand600,
            empty: 'Nobody. Every one of the $people on the list ate.',
            rows: [
              for (final p in missed)
                (p.name, p.group, null),
            ],
          );
          final right = _NameList(
            key: const Key('report-ate'),
            title: 'Ate (${ate.length})',
            tone: AppColors.sage600,
            empty: 'Nobody yet.',
            rows: [for (final p in ate) (p.name, p.group, p.served < p.expected ? 'some' : null)],
          );
          return wide
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: left), const SizedBox(width: 16), Expanded(child: right)])
              : Column(children: [left, const SizedBox(height: 16), right]);
        },
      ),
    ];
  }

  // ── A stretch of days: the register ─────────────────────────────────────

  List<Widget> _rangeView(AttendanceReport r) {
    final t = r.totals;
    final meal = _mealName(r).toLowerCase();
    final headline = t.rate == null ? 'No meals recorded' : '${t.rate}% of ${meal == 'all meals' ? 'meals' : meal} eaten';
    final detail = t.rate == null
        ? '${_shortFmt.format(DateTime.parse(r.from))} to ${_shortFmt.format(DateTime.parse(r.to))}: nothing was served on a serving day in this period.'
        : '${t.served} of ${t.expected} over ${r.countedDays} ${r.countedDays == 1 ? 'day' : 'days'} served. '
            '${t.missed} missed'
            '${r.noMealDays > 0 ? '. ${r.noMealDays} ${r.noMealDays == 1 ? 'day with no meals recorded is' : 'days with no meals recorded are'} not counted' : ''}.';
    final sorted = [...r.persons];
    final topMissed = sorted.where((p) => p.missed > 0).toList();
    return [
      _Hero(headline: headline, detail: detail, served: t.served, expected: t.expected),
      const SizedBox(height: 14),
      _DayBars(report: r, onDay: _openDay),
      if (r.groups.length > 1) ...[
        const SizedBox(height: 14),
        _ByGroup(report: r, onGroup: (g) => setState(() => _group = g)),
      ],
      const SizedBox(height: 14),
      if (r.hasMarks && r.countedDays > 0)
        _Register(report: r)
      else if (r.persons.isNotEmpty)
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                topMissed.isEmpty ? 'Everyone ate every meal' : 'Most missed',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              for (final p in (_everyone ? sorted : sorted.take(12))) _PersonLine(p: p),
              if (!_everyone && sorted.length > 12)
                TextButton(key: const Key('report-everyone'), onPressed: () => setState(() => _everyone = true), child: Text('Show all ${sorted.length}')),
            ],
          ),
        ),
    ];
  }
}

/// The headline: one sentence in the display face, and the share eaten as a bar.
class _Hero extends StatelessWidget {
  const _Hero({required this.headline, required this.detail, required this.served, required this.expected});
  final String headline;
  final String detail;
  final int served;
  final int expected;

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const Key('report-hero'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(headline, style: Theme.of(context).textTheme.displaySmall?.copyWith(color: AppColors.charcoal900)),
        const SizedBox(height: 4),
        Text(detail, style: const TextStyle(fontSize: 14.5, color: AppColors.charcoal600, height: 1.35)),
        if (expected > 0) ...[
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 10,
              child: Row(
                children: [
                  Expanded(flex: max(served, 0), child: Container(color: AppColors.sage500)),
                  Expanded(flex: max(expected - served, 0), child: Container(color: AppColors.brand200)),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _NameList extends StatelessWidget {
  const _NameList({super.key, required this.title, required this.tone, required this.rows, required this.empty});
  final String title;
  final Color tone;
  final List<(String, String, String?)> rows;
  final String empty;

  @override
  Widget build(BuildContext context) => AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: tone)),
            const SizedBox(height: 6),
            if (rows.isEmpty) Text(empty, style: _muted),
            for (final (name, group, note) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    Expanded(child: Text(name, style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis)),
                    if (note != null) Padding(padding: const EdgeInsets.only(right: 8), child: Text(note, style: const TextStyle(fontSize: 12, color: _amber))),
                    Text(group, style: _muted),
                  ],
                ),
              ),
          ],
        ),
      );
}

/// One bar per day: its height is how many were expected, the green part how
/// many ate. A day that did not count is a short grey stub, labelled.
class _DayBars extends StatelessWidget {
  const _DayBars({required this.report, required this.onDay});
  final AttendanceReport report;
  final ValueChanged<String> onDay;

  @override
  Widget build(BuildContext context) {
    final days = trimFuture(report.days);
    // Long stretches by week, so a term still fits on a phone.
    final weekly = days.length > 62;
    final bars = <({String key, String label, String sub, int served, int expected, AttendanceDayKind kind})>[];
    if (weekly) {
      final byWeek = <DateTime, List<AttendanceDay>>{};
      for (final d in days) {
        final w = d.day.subtract(Duration(days: d.day.weekday - 1));
        (byWeek[w] ??= []).add(d);
      }
      for (final e in byWeek.entries) {
        final s = e.value.fold<int>(0, (n, d) => n + d.served);
        final x = e.value.fold<int>(0, (n, d) => n + d.expected);
        bars.add((
          key: mpIsoDate(e.key),
          label: DateFormat('d MMM').format(e.key),
          sub: '',
          served: s,
          expected: x,
          kind: e.value.any((d) => d.kind.counted) ? AttendanceDayKind.served : AttendanceDayKind.noMeals,
        ));
      }
    } else {
      for (final d in days) {
        bars.add((key: d.date, label: DateFormat('E').format(d.day).substring(0, 1), sub: '${d.day.day}', served: d.served, expected: d.expected, kind: d.kind));
      }
    }
    final top = bars.fold<int>(1, (n, b) => max(n, b.expected));
    return AppCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(weekly ? 'Week by week' : 'Day by day', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          if (!weekly) const Text('Tap a day to see who did not eat.', style: _muted),
          const SizedBox(height: 10),
          SizedBox(
            height: 172,
            child: LayoutBuilder(
              builder: (context, box) {
                final w = max(box.maxWidth / bars.length, weekly ? 22.0 : 18.0);
                final row = Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (final b in bars)
                      SizedBox(
                        width: w,
                        child: Tooltip(
                          message: b.kind.counted
                              ? '${weekly ? 'Week of ${b.label}' : _shortFmt.format(DateTime.parse(b.key))}: ${b.served} of ${b.expected} ate'
                              : '${_shortFmt.format(DateTime.parse(b.key))}: ${b.kind.note}',
                          child: InkWell(
                            key: Key('report-day-${b.key}'),
                            onTap: weekly || !b.kind.counted ? null : () => onDay(b.key),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                if (b.kind.counted) ...[
                                  Text('${b.expected - b.served}', style: TextStyle(fontSize: 10, color: b.expected > b.served ? AppColors.brand600 : Colors.transparent)),
                                  Container(
                                    width: max(w * 0.62, 6),
                                    height: 108 * b.expected / top,
                                    decoration: BoxDecoration(color: AppColors.brand100, borderRadius: BorderRadius.circular(4)),
                                    alignment: Alignment.bottomCenter,
                                    child: Container(
                                      height: b.expected == 0 ? 0 : 108 * b.served / top,
                                      decoration: BoxDecoration(color: AppColors.sage500, borderRadius: BorderRadius.circular(4)),
                                    ),
                                  ),
                                ] else
                                  Container(
                                    width: max(w * 0.62, 6),
                                    height: 6,
                                    decoration: BoxDecoration(color: AppColors.charcoal100, borderRadius: BorderRadius.circular(3)),
                                  ),
                                const SizedBox(height: 4),
                                Text(b.label, maxLines: 1, overflow: TextOverflow.clip, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: b.kind.counted ? AppColors.charcoal700 : AppColors.charcoal300)),
                                if (b.sub.isNotEmpty)
                                  Text(b.sub, style: TextStyle(fontSize: 10, color: b.kind.counted ? AppColors.charcoal500 : AppColors.charcoal300)),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                );
                return w * bars.length > box.maxWidth ? SingleChildScrollView(scrollDirection: Axis.horizontal, child: row) : row;
              },
            ),
          ),
          const SizedBox(height: 6),
          const Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              _Key(color: AppColors.sage500, label: 'Ate'),
              _Key(color: AppColors.brand100, label: 'Did not eat'),
              _Key(color: AppColors.charcoal100, label: 'No meals recorded, or not a serving day'),
            ],
          ),
        ],
      ),
    );
  }
}

class _Key extends StatelessWidget {
  const _Key({required this.color, required this.label, this.outlined = false});
  final Color color;
  final String label;
  final bool outlined;
  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: outlined ? AppColors.brand50 : color,
              border: outlined ? Border.all(color: color, width: 1.5) : null,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          const SizedBox(width: 5),
          Flexible(child: Text(label, style: const TextStyle(fontSize: 12, color: AppColors.charcoal600))),
        ],
      );
}

class _ByGroup extends StatelessWidget {
  const _ByGroup({required this.report, required this.onGroup});
  final AttendanceReport report;
  final ValueChanged<String> onGroup;

  @override
  Widget build(BuildContext context) => AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(report.isSchool ? 'By class' : 'By department', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            for (final g in report.groups)
              InkWell(
                key: Key('report-by-${g.group}'),
                onTap: () => onGroup(g.group),
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 110,
                        child: Text(g.group, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                      ),
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: (g.rate ?? 0) / 100,
                            minHeight: 8,
                            backgroundColor: AppColors.brand100,
                            color: AppColors.sage500,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 120,
                        child: Text(
                          '${g.rate ?? 0}%  ·  ${g.missed} missed',
                          textAlign: TextAlign.right,
                          style: const TextStyle(fontSize: 13, color: AppColors.charcoal600),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
}

class _PersonLine extends StatelessWidget {
  const _PersonLine({required this.p});
  final AttendancePerson p;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(p.name, style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
                  Text('${p.group}${p.lastAte == null ? ' · has not eaten in this period' : ' · last ate ${_shortFmt.format(DateTime.parse(p.lastAte!))}'}', style: _muted, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
            Text('${p.served} of ${p.expected}', style: const TextStyle(fontWeight: FontWeight.w600)),
            SizedBox(
              width: 74,
              child: Text(p.missed == 0 ? 'none missed' : '${p.missed} missed', textAlign: TextAlign.right, style: TextStyle(fontSize: 12.5, color: p.missed == 0 ? AppColors.sage600 : AppColors.brand600)),
            ),
          ],
        ),
      );
}

/// The register: a row per person, a square per day the canteen served. Days
/// that did not count are thin grey columns, so the week still reads as a week.
class _Register extends StatelessWidget {
  const _Register({required this.report});
  final AttendanceReport report;

  static const double rowH = 38;
  static const double gapCol = 8;

  @override
  Widget build(BuildContext context) {
    final r = report;
    // Days still to come are left off the end: a register is what happened.
    final shown = trimFuture(r.days);
    final counted = shown.where((d) => d.kind.counted).length;
    final gaps = shown.length - counted;
    return AppCard(
      key: const Key('report-register'),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: LayoutBuilder(
        builder: (context, box) {
          final narrow = box.maxWidth < 520;
          final wide = box.maxWidth >= 760;
          final nameW = narrow ? 104.0 : 190.0;
          final tallyW = narrow ? 44.0 : 56.0;
          final room = box.maxWidth - nameW - tallyW - 8;
          // Squares shrink a little on a phone so a school week fits without scrolling.
          final cell = counted == 0 ? 26.0 : ((room - gaps * gapCol) / counted).clamp(21.0, 26.0);
          final widths = [for (final d in shown) d.kind.counted ? cell : gapCol];
          final gridW = widths.fold<double>(0, (a, b) => a + b);
          final header = SizedBox(
            height: 34,
            child: Row(
              children: [
                for (var i = 0; i < shown.length; i++)
                  SizedBox(
                    width: widths[i],
                    child: shown[i].kind.counted
                        ? Column(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              Text(DateFormat('E').format(shown[i].day).substring(0, 1), style: const TextStyle(fontSize: 10, color: AppColors.charcoal400)),
                              Text('${shown[i].day.day}', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.charcoal700)),
                            ],
                          )
                        : null,
                  ),
              ],
            ),
          );
          final grid = Column(
            children: [
              header,
              for (final p in r.persons)
                SizedBox(
                  width: gridW,
                  height: rowH,
                  child: CustomPaint(painter: _RowPainter(marks: p.marks!.take(shown.length).toList(), widths: widths, square: min(18, cell - 6))),
                ),
            ],
          );
          String missedDays(AttendancePerson p) {
            final out = <String>[];
            for (var i = 0; i < shown.length; i++) {
              final m = p.marks![i];
              if (m == AttendanceMark.missed) out.add(_shortFmt.format(shown[i].day));
              if (m == AttendanceMark.some) out.add('${_shortFmt.format(shown[i].day)} (some)');
            }
            return out.isEmpty ? 'Ate every day served' : 'Missed ${out.join(', ')}';
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('The register', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const Text('Most missed first.', style: _muted),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: nameW,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 34),
                        for (final p in r.persons)
                          SizedBox(
                            height: rowH,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                                Text(p.group, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11.5, color: AppColors.charcoal500)),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  SizedBox(
                    width: min(gridW, max(room, 0)),
                    child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: grid),
                  ),
                  SizedBox(
                    width: tallyW,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        const SizedBox(height: 34),
                        for (final p in r.persons)
                          SizedBox(
                            height: rowH,
                            child: Center(
                              child: Text(
                                '${p.served}/${p.expected}',
                                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: p.missed == 0 ? AppColors.sage600 : AppColors.brand600),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  // On a wide screen the space beside the squares names the days missed.
                  if (wide)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(left: 18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 34),
                            for (final p in r.persons)
                              SizedBox(
                                height: rowH,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    missedDays(p),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 12.5, color: p.missed == 0 ? AppColors.sage600 : AppColors.charcoal600),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              const Wrap(
                spacing: 14,
                runSpacing: 4,
                children: [
                  _Key(color: AppColors.sage500, label: 'Ate'),
                  _Key(color: AppColors.brand500, label: 'Did not eat', outlined: true),
                  _Key(color: AppColors.sage200, label: 'Some of the meals'),
                  _Key(color: AppColors.cream200, label: 'Not counted'),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

/// [days] without the run of days still to come at the end.
List<AttendanceDay> trimFuture(List<AttendanceDay> days) {
  var end = days.length;
  while (end > 1 && days[end - 1].kind == AttendanceDayKind.future) {
    end--;
  }
  return days.sublist(0, end);
}

class _RowPainter extends CustomPainter {
  _RowPainter({required this.marks, required this.widths, this.square = 18});
  final List<AttendanceMark> marks;
  final List<double> widths;
  final double square;

  @override
  void paint(Canvas canvas, Size size) {
    final ate = Paint()..color = AppColors.sage500;
    final some = Paint()..color = AppColors.sage200;
    final missFill = Paint()..color = AppColors.brand50;
    final missLine = Paint()
      ..color = AppColors.brand500
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final band = Paint()..color = AppColors.cream200;
    final dot = Paint()..color = AppColors.charcoal200;
    final rule = Paint()..color = AppColors.charcoal100;
    canvas.drawRect(Rect.fromLTWH(0, size.height - 0.5, size.width, 0.5), rule);
    var x = 0.0;
    for (var i = 0; i < marks.length && i < widths.length; i++) {
      final w = widths[i];
      final c = Offset(x + w / 2, size.height / 2);
      final sq = RRect.fromRectAndRadius(Rect.fromCenter(center: c, width: square, height: square), const Radius.circular(4));
      switch (marks[i]) {
        case AttendanceMark.ate:
          canvas.drawRRect(sq, ate);
        case AttendanceMark.some:
          canvas.drawRRect(sq, some);
          canvas.drawRRect(sq.deflate(0.75), missLine..color = AppColors.sage500);
          missLine.color = AppColors.brand500;
        case AttendanceMark.missed:
          canvas.drawRRect(sq, missFill);
          canvas.drawRRect(sq.deflate(0.75), missLine);
        case AttendanceMark.notOnList:
          canvas.drawCircle(c, 1.6, dot);
        case AttendanceMark.notCounted:
          canvas.drawRect(Rect.fromLTWH(x + 1.5, 0, w - 3, size.height), band);
      }
      x += w;
    }
  }

  @override
  bool shouldRepaint(_RowPainter old) => old.marks != marks || old.widths != widths || old.square != square;
}
