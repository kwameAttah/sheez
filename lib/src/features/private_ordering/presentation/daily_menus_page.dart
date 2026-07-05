import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/skeletons.dart';
import '../data/private_ordering_repository.dart';

/// Copies one week of a private-ordering link's daily menus (each day's dishes,
/// open/closed state and cutoffs) onto another week. Ported from the web app's
/// "Duplicate week" action in
/// `../client/src/features/private-orders/PrivateOrdersCalendarPage.tsx`.
///
/// Both weeks run Sunday–Saturday; whatever date the user picks is snapped back
/// to that week's Sunday before being sent to the API as a plain `YYYY-MM-DD`.
class DailyMenusPage extends ConsumerStatefulWidget {
  const DailyMenusPage({super.key});

  @override
  ConsumerState<DailyMenusPage> createState() => _DailyMenusPageState();
}

class _DailyMenusPageState extends ConsumerState<DailyMenusPage> {
  String? _linkId;
  late DateTime _fromWeek;
  late DateTime _toWeek;
  bool _working = false;

  @override
  void initState() {
    super.initState();
    final thisSunday = _snapToSunday(DateTime.now());
    _fromWeek = thisSunday;
    _toWeek = thisSunday.add(const Duration(days: 7));
  }

  // Dart weekday: Mon=1 … Sun=7, so `weekday % 7` is the number of days back to
  // the week's Sunday (0 when the date is already a Sunday).
  static DateTime _snapToSunday(DateTime d) {
    final date = DateTime(d.year, d.month, d.day);
    return date.subtract(Duration(days: date.weekday % 7));
  }

  static String _iso(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

  // "Sun 06 Jul – Sat 12 Jul" for the Sun–Sat week starting at [sunday].
  static String _weekSpan(DateTime sunday) {
    final fmt = DateFormat('EEE dd MMM');
    return '${fmt.format(sunday)} – '
        '${fmt.format(sunday.add(const Duration(days: 6)))}';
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
    final linkId = _linkId;
    if (linkId == null || _working) return;
    setState(() => _working = true);
    try {
      final copied = await ref
          .read(privateOrderingRepositoryProvider)
          .duplicateWeek(linkId, _iso(_fromWeek), _iso(_toWeek));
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
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Auto-select the sole active link once it loads (when nothing is chosen
    // yet), and drop a stale selection if the chosen link disappears on refresh.
    ref.listen<AsyncValue<List<PrivateLinkSummary>>>(privateLinksProvider,
        (_, next) {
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

    final linksAsync = ref.watch(privateLinksProvider);
    final sameWeek = _iso(_fromWeek) == _iso(_toWeek);

    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(privateLinksProvider);
        await ref.read(privateLinksProvider.future);
      },
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('Daily Menus', style: AppTypography.display(size: 26)),
          const SizedBox(height: 4),
          const Text(
            "Copy a whole week of a link's daily menus (each day's dishes, "
            'open/closed state and cutoffs) onto another week. Both weeks run '
            'Sunday to Saturday.',
            style: TextStyle(color: AppColors.charcoal500),
          ),
          const SizedBox(height: 20),
          AppCard(
            child: linksAsync.when(
              loading: () => const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: SkeletonField(),
              ),
              error: (err, _) => ErrorState(
                message: err is ApiException
                    ? err.message
                    : "We couldn't load your private-ordering links.",
                onRetry: () => ref.invalidate(privateLinksProvider),
              ),
              data: (links) => links.isEmpty
                  ? const EmptyState(
                      icon: Icons.link_off_rounded,
                      title: 'No private-ordering links yet',
                      message: 'Create a private-ordering link before copying '
                          'its weekly menus.',
                    )
                  : _form(links, sameWeek),
            ),
          ),
        ],
      ),
    );
  }

  Widget _form(List<PrivateLinkSummary> links, bool sameWeek) {
    final hasLink = _linkId != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InputDecorator(
          decoration: const InputDecoration(labelText: 'Private-ordering link'),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              isExpanded: true,
              value: links.any((l) => l.id == _linkId) ? _linkId : null,
              hint: const Text('Select a link'),
              items: [
                for (final l in links)
                  DropdownMenuItem(
                    value: l.id,
                    child: Text(l.isActive ? l.name : '${l.name} (inactive)'),
                  ),
              ],
              onChanged: (v) => setState(() => _linkId = v),
            ),
          ),
        ),
        const SizedBox(height: 16),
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
            onPressed: (_working || !hasLink || sameWeek) ? null : _duplicate,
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
    );
  }

  Widget _weekField({
    required String label,
    required DateTime sunday,
    required bool isFrom,
  }) {
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        helperText: _weekSpan(sunday),
      ),
      child: InkWell(
        onTap: () => _pickWeek(isFrom: isFrom),
        child: Row(
          children: [
            Expanded(child: Text(Formatters.date(sunday))),
            const Icon(Icons.event_rounded,
                size: 18, color: AppColors.charcoal500),
          ],
        ),
      ),
    );
  }
}
