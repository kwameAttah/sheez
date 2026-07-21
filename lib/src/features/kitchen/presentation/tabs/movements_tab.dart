import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/utils/formatters.dart';
import '../../../../core/widgets/async_value_view.dart';
import '../../../../models/kitchen.dart';
import '../../data/kitchen_repository.dart';

/// The kitchen ledger: every ingredient that entered or left, newest first.
///
/// Answers "what happened in my kitchen, and when" on one screen — a sale that
/// took its recipe's ingredients, a delivery counted in, or waste written off.
/// Sales that could not be covered are flagged: those went through anyway
/// (the money path never blocks), so this is where running dry becomes visible.
class MovementsTab extends ConsumerWidget {
  const MovementsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final movements = ref.watch(kitchenMovementsProvider);
    final days = ref.watch(movementsRangeProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _rangeBar(ref, days),
        Expanded(
          child: AsyncValueView<MovementsFeed>(
            value: movements,
            onRetry: () => ref.invalidate(kitchenMovementsProvider),
            isEmpty: (d) => d.items.isEmpty,
            empty: _emptyFor(ref, days),
            data: (feed) => RefreshIndicator(
              onRefresh: () async =>
                  ref.invalidate(kitchenMovementsProvider),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 96),
                children: [
                  _summary(feed),
                  ..._withDayHeaders(feed.items),
                  if (feed.hasMore) _loadMore(ref, feed),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Today is the default, so an empty tab is the common first impression —
  /// point at the wider ranges instead of leaving a dead end.
  Widget _emptyFor(WidgetRef ref, MovementRange range) => EmptyState(
        title: range == MovementRange.today
            ? 'Nothing moved today yet'
            : 'Nothing moved in this range',
        message: range == MovementRange.today
            ? 'Sales, deliveries and waste appear here the moment they happen.'
            : 'Try a wider range, or check back after the next sale.',
        icon: Icons.receipt_long_outlined,
        action: range == MovementRange.quarter
            ? null
            : TextButton(
                onPressed: () => ref
                    .read(movementsRangeProvider.notifier)
                    .state = range == MovementRange.today
                    ? MovementRange.week
                    : MovementRange.quarter,
                child: Text(range == MovementRange.today
                    ? 'Show the last 7 days'
                    : 'Show the last 3 months'),
              ),
      );

  Widget _loadMore(WidgetRef ref, MovementsFeed feed) => Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Center(
          child: feed.loadingMore
              ? const Padding(
                  padding: EdgeInsets.all(8),
                  child: SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : OutlinedButton(
                  onPressed: () =>
                      ref.read(kitchenMovementsProvider.notifier).loadMore(),
                  child: const Text('Load older movements'),
                ),
        ),
      );

  // ---- range selector ----------------------------------------------------

  Widget _rangeBar(WidgetRef ref, MovementRange selected) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final range in MovementRange.values)
              ChoiceChip(
                label: Text(range.label),
                selected: selected == range,
                selectedColor: AppColors.brand500.withValues(alpha: .15),
                onSelected: (_) =>
                    ref.read(movementsRangeProvider.notifier).state = range,
              ),
          ],
        ),
      );

  // ---- summary strip -----------------------------------------------------

  Widget _summary(MovementsFeed feed) {
    final rows = feed.items;
    final used = rows.where((m) => m.type == MovementType.used).length;
    final received = rows.where((m) => m.type == MovementType.received).length;
    final waste = rows.where((m) => m.type == MovementType.waste).length;
    final short = rows.where((m) => m.hasShortfall).length;

    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _summaryPill('$used sold', AppColors.brand500),
              _summaryPill('$received received', AppColors.success),
              if (waste > 0) _summaryPill('$waste waste', AppColors.danger),
              if (short > 0)
                _summaryPill('$short came up short', AppColors.warning),
            ],
          ),
          // With more pages behind it these counts describe what's loaded, not
          // the whole range — say so rather than quietly under-reporting.
          if (feed.hasMore)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Counts cover the movements loaded so far.',
                style: TextStyle(fontSize: 11, color: AppColors.charcoal500),
              ),
            ),
        ],
      ),
    );
  }

  Widget _summaryPill(String label, Color tone) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: tone.withValues(alpha: .10),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: tone.withValues(alpha: .30)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: Color.alphaBlend(
                tone.withValues(alpha: .85), AppColors.charcoal950),
          ),
        ),
      );

  // ---- day grouping ------------------------------------------------------

  List<Widget> _withDayHeaders(List<KitchenMovement> rows) {
    final out = <Widget>[];
    String? lastDay;
    for (final m in rows) {
      final day = m.at == null ? '—' : DateFormat('EEEE, d MMMM y').format(m.at!);
      if (day != lastDay) {
        out.add(Padding(
          padding: EdgeInsets.only(top: lastDay == null ? 2 : 16, bottom: 6),
          child: Text(
            day,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.charcoal600,
            ),
          ),
        ));
        lastDay = day;
      }
      out.add(Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: _movementCard(m),
      ));
    }
    return out;
  }

  // ---- one movement ------------------------------------------------------

  Widget _movementCard(KitchenMovement m) {
    final tone = switch (m.type) {
      MovementType.used => AppColors.brand500,
      MovementType.received => AppColors.success,
      MovementType.waste => AppColors.danger,
    };
    final stripe = m.hasShortfall ? AppColors.warning : tone;

    // A Material, not a coloured Container: the card wraps an ExpansionTile,
    // and a DecoratedBox with a background colour between that tile and its
    // nearest Material swallows the tap ripple.
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.charcoal100),
      ),
      clipBehavior: Clip.antiAlias,
      // A Stack, not a stretch Row: inside a ListView the cross axis is
      // unbounded, so CrossAxisAlignment.stretch has no height to stretch the
      // stripe to and the whole card collapses to nothing. The stripe is
      // positioned against the tile's own height instead.
      child: Stack(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 3),
            child: Theme(
              // The default divider lines fight the card border.
              data: ThemeData(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                childrenPadding:
                    const EdgeInsets.fromLTRB(12, 0, 12, 10),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                title: Text(
                  m.title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppColors.charcoal900,
                  ),
                ),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _typeChip(m.type, tone),
                      if (m.source != null) _sourceChip(m.source!),
                      if (m.reference.isNotEmpty)
                        Text(
                          m.reference,
                          style: AppTypography.mono(
                            size: 11,
                            color: AppColors.charcoal500,
                          ),
                        ),
                      if (m.hasShortfall) _shortChip(m.shortCount),
                      if (m.reversed) _plainChip('voided'),
                    ],
                  ),
                ),
                trailing: m.at == null
                    ? null
                    : Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            DateFormat('HH:mm:ss').format(m.at!),
                            style: AppTypography.mono(
                              size: 12,
                              color: AppColors.charcoal700,
                            ),
                          ),
                          Text(
                            _ago(m.at!),
                            style: const TextStyle(
                              fontSize: 10,
                              color: AppColors.charcoal400,
                            ),
                          ),
                        ],
                      ),
                children: [_lines(m)],
              ),
            ),
          ),
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 3,
            child: ColoredBox(color: stripe),
          ),
        ],
      ),
    );
  }

  Widget _lines(KitchenMovement m) {
    final isUsed = m.type == MovementType.used;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(height: 1, color: AppColors.charcoal100),
        const SizedBox(height: 6),
        Row(
          children: [
            const Expanded(child: _ColLabel('Ingredient')),
            if (isUsed) ...[
              const SizedBox(width: 54, child: _ColLabel('Needed', end: true)),
              const SizedBox(width: 46, child: _ColLabel('Taken', end: true)),
              const SizedBox(width: 46, child: _ColLabel('Short', end: true)),
            ] else
              const SizedBox(width: 92, child: _ColLabel('Quantity', end: true)),
          ],
        ),
        const SizedBox(height: 2),
        for (final l in m.lines)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 5),
            decoration: BoxDecoration(
              color: l.isShort
                  ? AppColors.warning.withValues(alpha: .08)
                  : Colors.transparent,
              border: Border(
                bottom: BorderSide(color: AppColors.charcoal50),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    l.name,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight:
                          l.isShort ? FontWeight.w700 : FontWeight.w400,
                      color: l.isShort
                          ? AppColors.charcoal900
                          : AppColors.charcoal700,
                    ),
                  ),
                ),
                if (isUsed) ...[
                  SizedBox(width: 54, child: _num(_qty(l.needed))),
                  SizedBox(width: 46, child: _num(_qty(l.taken))),
                  SizedBox(
                    width: 46,
                    child: _num(
                      l.isShort ? _qty(l.short) : '—',
                      tone: l.isShort ? AppColors.warning : null,
                    ),
                  ),
                ] else
                  SizedBox(
                    width: 92,
                    child: _num(
                      '${_qty(l.quantity)}${l.unit == null ? '' : ' ${l.unit!.toLowerCase()}'}',
                    ),
                  ),
              ],
            ),
          ),
        if (m.hasShortfall)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'The sale still went through — the kitchen simply had none on '
              'file. Receive stock to bring these back to a true count.',
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.charcoal500,
                height: 1.4,
              ),
            ),
          ),
      ],
    );
  }

  // ---- small pieces ------------------------------------------------------

  Widget _num(String text, {Color? tone}) => Text(
        text,
        textAlign: TextAlign.right,
        style: AppTypography.mono(
          size: 12,
          weight: tone == null ? FontWeight.w400 : FontWeight.w700,
          color: tone ?? AppColors.charcoal700,
        ),
      );

  static String _qty(double? v) {
    if (v == null) return '—';
    return v == v.roundToDouble()
        ? v.toInt().toString()
        : Formatters.number(v);
  }

  Widget _typeChip(MovementType type, Color tone) {
    final label = switch (type) {
      MovementType.used => 'USED',
      MovementType.received => 'RECEIVED',
      MovementType.waste => 'WASTE',
    };
    return _chip(label, tone.withValues(alpha: .12),
        Color.alphaBlend(tone.withValues(alpha: .9), AppColors.charcoal950));
  }

  Widget _sourceChip(String source) {
    final online = source == 'ONLINE';
    final tone = online ? AppColors.info : AppColors.charcoal500;
    return _chip(online ? 'Online' : 'POS', tone.withValues(alpha: .10), tone);
  }

  Widget _shortChip(int count) => _chip(
        '⚠ $count short',
        AppColors.warning.withValues(alpha: .16),
        Color.alphaBlend(
            AppColors.warning.withValues(alpha: .85), AppColors.charcoal950),
      );

  Widget _plainChip(String label) =>
      _chip(label, AppColors.charcoal100, AppColors.charcoal600);

  Widget _chip(String label, Color bg, Color fg) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            letterSpacing: .02,
            color: fg,
          ),
        ),
      );

  static String _ago(DateTime at) {
    final d = DateTime.now().difference(at);
    if (d.inMinutes < 1) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes}m ago';
    if (d.inHours < 24) return '${d.inHours}h ago';
    if (d.inDays == 1) return 'yesterday';
    if (d.inDays < 30) return '${d.inDays}d ago';
    return Formatters.date(at);
  }
}

class _ColLabel extends StatelessWidget {
  const _ColLabel(this.text, {this.end = false});
  final String text;
  final bool end;

  @override
  Widget build(BuildContext context) => Text(
        text.toUpperCase(),
        textAlign: end ? TextAlign.right : TextAlign.left,
        style: const TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          letterSpacing: .08,
          color: AppColors.charcoal400,
        ),
      );
}
