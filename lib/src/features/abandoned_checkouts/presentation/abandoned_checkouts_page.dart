import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/money_text.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/abandoned_checkout.dart';
import '../../roles/data/roles_repository.dart';
import '../data/abandoned_checkouts_repository.dart';

/// ABANDONED CHECKOUTS — the shop's recovery board for online orders where the
/// customer picked "pay online" and the money never arrived.
///
/// Those orders are hidden from the POS, the kitchen, delivery and the
/// cashier's alarm on purpose, so nobody cooks food nobody paid for. The cost
/// is that the shop had no signal at all: one store lost 18 of 25 online orders
/// over six days while checkout was broken, and every staff screen looked
/// quiet. This page is that signal, plus somewhere to work the follow-up.
class AbandonedCheckoutsPage extends ConsumerWidget {
  const AbandonedCheckoutsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final board = ref.watch(abandonedCheckoutsProvider);
    final view = ref.watch(abandonedBoardViewProvider);
    final hideCancelled = ref.watch(abandonedHideCancelledProvider);

    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(abandonedCheckoutsProvider);
        await ref.read(abandonedCheckoutsProvider.future);
      },
      child: AsyncValueView<AbandonedCheckoutBoard>(
        value: board,
        onRetry: () => ref.invalidate(abandonedCheckoutsProvider),
        data: (data) {
          final hidden = hideCancelled
              ? (data.counts[RecoveryStage.cancelled] ?? 0)
              : 0;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Header(board: data, view: view, hidden: hidden),
              Expanded(
                child: data.orders.isEmpty
                    ? const _AllClear()
                    // Everything left is hidden: two empty columns would read as
                    // "no orders", which is the opposite of the truth.
                    : data.total - hidden == 0
                    ? _OnlyHidden(count: hidden)
                    : view == BoardView.kanban
                    ? _KanbanBoard(board: data, hideCancelled: hideCancelled)
                    : _BoardTable(board: data, hideCancelled: hideCancelled),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({
    required this.board,
    required this.view,
    required this.hidden,
  });

  final AbandonedCheckoutBoard board;
  final BoardView view;

  /// How many cancelled cards the hide toggle is currently keeping off screen.
  final int hidden;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final toggle = SegmentedButton<BoardView>(
      showSelectedIcon: false,
      style: const ButtonStyle(visualDensity: VisualDensity.compact),
      segments: const [
        ButtonSegment(
          value: BoardView.kanban,
          icon: Icon(Icons.view_kanban_outlined, size: 18),
          label: Text('Board'),
        ),
        ButtonSegment(
          value: BoardView.table,
          icon: Icon(Icons.table_rows_outlined, size: 18),
          label: Text('Table'),
        ),
      ],
      selected: {view},
      onSelectionChanged: (s) =>
          ref.read(abandonedBoardViewProvider.notifier).state = s.first,
    );
    final title = Text(
      'Abandoned checkouts',
      style: AppTypography.display(size: 26),
    );

    // Offered once there is something to hide — and kept on screen while the
    // preference is ON, so it can never become the switch you can't switch back.
    final cancelled = board.counts[RecoveryStage.cancelled] ?? 0;
    final hiding = hidden > 0;
    final hideToggle = (cancelled > 0 || hiding)
        ? FilterChip(
            selected: hiding,
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            avatar: Icon(
              hiding
                  ? Icons.visibility_off_rounded
                  : Icons.visibility_outlined,
              size: 16,
              color: hiding ? AppColors.brand700 : AppColors.charcoal500,
            ),
            label: const Text('Hide cancelled'),
            onSelected: (v) =>
                ref.read(abandonedHideCancelledProvider.notifier).state = v,
          )
        : null;

    // Shown count follows what is actually on screen; the money never does —
    // `openValue` already excludes written-off orders, so it is the same figure
    // either way.
    final shown = board.total - hidden;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
      child: LayoutBuilder(
        builder: (context, c) {
          // On a phone the title and the toggle can't share a line without the
          // title breaking mid-phrase, so stack them instead.
          final narrow = c.maxWidth < 520;
          final controls = Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (hideToggle != null) hideToggle,
              toggle,
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (narrow)
                title
              else
                Row(
                  children: [
                    Expanded(child: title),
                    controls,
                  ],
                ),
              const SizedBox(height: 4),
              if (board.orders.isEmpty)
                const Text(
                  'Customers who started paying online and did not finish.',
                  style: TextStyle(color: AppColors.charcoal500),
                )
              else
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  children: [
                    Text(
                      '$shown ${shown == 1 ? 'order' : 'orders'} never paid for ·',
                      style: const TextStyle(color: AppColors.charcoal500),
                    ),
                    MoneyText(board.openValue, size: 14),
                    const Text(
                      'still worth chasing',
                      style: TextStyle(color: AppColors.charcoal500),
                    ),
                    if (hiding)
                      Text(
                        '· $hidden cancelled hidden',
                        style: const TextStyle(color: AppColors.charcoal400),
                      ),
                  ],
                ),
              if (narrow) ...[
                const SizedBox(height: 12),
                Align(alignment: Alignment.centerLeft, child: controls),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _AllClear extends StatelessWidget {
  const _AllClear();

  @override
  Widget build(BuildContext context) {
    return const EmptyState(
      title: 'Nothing abandoned',
      message:
          'Every customer who started paying online finished. Orders that '
          'stall at payment land here so you can call them back.',
      icon: Icons.check_circle_outline_rounded,
    );
  }
}

/// Nothing left to chase — everything on the board is a cancelled card the
/// cashier chose to hide. Says so, and offers the way back, so the page can't be
/// mistaken for "no abandoned checkouts".
class _OnlyHidden extends ConsumerWidget {
  const _OnlyHidden({required this.count});

  final int count;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.visibility_off_rounded,
              size: 40,
              color: AppColors.charcoal400,
            ),
            const SizedBox(height: 12),
            Text('Nothing left to chase', style: AppTypography.display(size: 20)),
            const SizedBox(height: 6),
            Text(
              count == 1
                  ? '1 cancelled checkout is hidden.'
                  : '$count cancelled checkouts are hidden.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.charcoal500),
            ),
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: () => ref
                  .read(abandonedHideCancelledProvider.notifier)
                  .state = false,
              icon: const Icon(Icons.visibility_outlined, size: 18),
              label: const Text('Show them'),
            ),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────────── Kanban ─────────────────────────────

class _KanbanBoard extends StatelessWidget {
  const _KanbanBoard({required this.board, required this.hideCancelled});

  final AbandonedCheckoutBoard board;
  final bool hideCancelled;

  /// Narrowest a column can get before its cards stop being readable — the
  /// figure the old fixed "three columns need 820" threshold worked out to, now
  /// that the column count can change.
  static const _minColumn = 252.0;

  @override
  Widget build(BuildContext context) {
    // Hiding drops the whole Cancelled column, not just its cards: an empty
    // column the cashier deliberately silenced is still clutter. Moving a card
    // there stays available from the card's ⋮ menu.
    final stages = [
      for (final s in RecoveryStage.values)
        if (!(hideCancelled && s == RecoveryStage.cancelled)) s,
    ];
    return LayoutBuilder(
      builder: (context, c) {
        const gap = 12.0;
        final gaps = gap * (stages.length - 1);
        final available = c.maxWidth - 40 - gaps;
        // Columns need real width. Below that, scroll them sideways at a
        // readable width rather than squeezing cards into unreadable slivers.
        final fits = available >= _minColumn * stages.length;
        final columnWidth = fits ? available / stages.length : 300.0;
        // Vertical scroll on the OUTSIDE: the columns are as tall as their
        // cards, which on a phone is taller than the screen. Nested the other
        // way round the inner scroller would get an unbounded cross axis.
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: fits
                ? const NeverScrollableScrollPhysics()
                : const BouncingScrollPhysics(),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < stages.length; i++) ...[
                  if (i > 0) const SizedBox(width: gap),
                  SizedBox(
                    width: columnWidth,
                    child: _KanbanColumn(
                      stage: stages[i],
                      cards: board.inStage(stages[i]),
                      count: board.counts[stages[i]] ?? 0,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _KanbanColumn extends ConsumerStatefulWidget {
  const _KanbanColumn({
    required this.stage,
    required this.cards,
    required this.count,
  });

  final RecoveryStage stage;
  final List<AbandonedCheckout> cards;
  final int count;

  @override
  ConsumerState<_KanbanColumn> createState() => _KanbanColumnState();
}

class _KanbanColumnState extends ConsumerState<_KanbanColumn> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final tone = _stageTone(widget.stage);
    return DragTarget<AbandonedCheckout>(
      onWillAcceptWithDetails: (d) => d.data.stage != widget.stage,
      onAcceptWithDetails: (d) {
        setState(() => _hovering = false);
        moveStage(context, ref, d.data, widget.stage);
      },
      onMove: (_) {
        if (!_hovering) setState(() => _hovering = true);
      },
      onLeave: (_) => setState(() => _hovering = false),
      builder: (context, candidate, __) {
        return AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          constraints: const BoxConstraints(minHeight: 160),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: _hovering
                ? tone.withValues(alpha: 0.06)
                : AppColors.cream100,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: _hovering ? tone : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 4, 6, 10),
                child: Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: tone,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      widget.stage.label,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${widget.count}',
                      style: const TextStyle(
                        color: AppColors.charcoal500,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.cards.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 10, 6, 18),
                  child: Text(
                    widget.stage == RecoveryStage.newLead
                        ? 'Nothing new.'
                        : 'Drag a card here.',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.charcoal400,
                    ),
                  ),
                )
              else
                for (final card in widget.cards)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _DraggableCard(card: card),
                  ),
            ],
          ),
        );
      },
    );
  }
}

class _DraggableCard extends StatelessWidget {
  const _DraggableCard({required this.card});

  final AbandonedCheckout card;

  @override
  Widget build(BuildContext context) {
    final child = _CheckoutCard(card: card);
    return LongPressDraggable<AbandonedCheckout>(
      data: card,
      delay: const Duration(milliseconds: 120),
      feedback: Material(
        color: Colors.transparent,
        child: Opacity(opacity: 0.9, child: SizedBox(width: 280, child: child)),
      ),
      childWhenDragging: Opacity(opacity: 0.35, child: child),
      child: child,
    );
  }
}

class _CheckoutCard extends ConsumerWidget {
  const _CheckoutCard({required this.card});

  final AbandonedCheckout card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final o = card.order;
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  o.orderNumber,
                  style: AppTypography.mono(size: 13, weight: FontWeight.w700),
                ),
              ),
              _AgeLabel(at: o.createdAt),
              _CardMenu(card: card),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            o.customer?.name ?? 'Walk-up customer',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          if ((o.customer?.phone ?? '').isNotEmpty)
            Text(
              o.customer!.phone!,
              style: AppTypography.mono(size: 12, color: AppColors.charcoal500),
            ),
          const SizedBox(height: 8),
          Text(
            _itemSummary(card),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: AppColors.charcoal600),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              MoneyText(o.total, size: 15),
              const Spacer(),
              if (card.autoCancelled)
                const StatusChip('Auto-cancelled', tone: StatusTone.neutral),
            ],
          ),
          if ((card.note ?? '').isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppColors.cream100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                card.note!,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.charcoal700,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          ],
          if ((o.customer?.phone ?? '').isNotEmpty) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                _ContactButton.call(phone: o.customer!.phone!),
                const SizedBox(width: 4),
                _ContactButton.whatsapp(phone: o.customer!.phone!),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ───────────────────────────── Table ─────────────────────────────

class _BoardTable extends ConsumerWidget {
  const _BoardTable({required this.board, required this.hideCancelled});

  final AbandonedCheckoutBoard board;
  final bool hideCancelled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = hideCancelled
        ? board.orders
              .where((o) => o.stage != RecoveryStage.cancelled)
              .toList()
        : board.orders;
    return LayoutBuilder(
      builder: (context, c) {
        // The table needs a BOUNDED width: its rows use Expanded, and a
        // horizontal scroll view hands its child unbounded width, which makes
        // flex children throw. So resolve the width here — the natural one when
        // there's room, a fixed 860 (and sideways scrolling) when there isn't.
        final width = c.maxWidth - 40 > 860 ? c.maxWidth - 40 : 860.0;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: width,
              child: AppCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: const BoxDecoration(
                        color: AppColors.cream100,
                        borderRadius: BorderRadius.vertical(
                          top: Radius.circular(20),
                        ),
                      ),
                      child: const Row(
                        children: [
                          _Th('Order', width: _wOrder),
                          _gap,
                          _Th('Customer', flex: 2),
                          _gap,
                          _Th('Ordered', flex: 3),
                          _gap,
                          _Th('Total', width: _wTotal, alignEnd: true),
                          _gap,
                          _Th('Abandoned', width: _wAge),
                          _gap,
                          _Th('Stage', width: _wStage),
                          _Th('', width: _wMenu),
                        ],
                      ),
                    ),
                    for (var i = 0; i < rows.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      _TableRow(card: rows[i]),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// Column widths, shared by the header and the rows so the two can never drift
// out of alignment. `_gap` sits between cells — without it a right-aligned
// total butts straight up against the next column's text.
const double _wOrder = 110;
const double _wTotal = 100;
const double _wAge = 110;
const double _wStage = 120;
const double _wMenu = 44;
const _gap = SizedBox(width: 14);

class _Th extends StatelessWidget {
  const _Th(this.label, {this.flex, this.width, this.alignEnd = false});

  final String label;
  final int? flex;
  final double? width;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    final text = Text(
      label,
      textAlign: alignEnd ? TextAlign.right : TextAlign.left,
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: AppColors.charcoal600,
      ),
    );
    if (width != null) return SizedBox(width: width, child: text);
    return Expanded(flex: flex ?? 1, child: text);
  }
}

class _TableRow extends ConsumerWidget {
  const _TableRow({required this.card});

  final AbandonedCheckout card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final o = card.order;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          SizedBox(
            width: _wOrder,
            child: Text(
              o.orderNumber,
              style: AppTypography.mono(size: 12, weight: FontWeight.w700),
            ),
          ),
          _gap,
          Expanded(
            flex: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  o.customer?.name ?? 'Walk-up customer',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if ((o.customer?.phone ?? '').isNotEmpty)
                  Text(
                    o.customer!.phone!,
                    style: AppTypography.mono(
                      size: 11,
                      color: AppColors.charcoal500,
                    ),
                  ),
              ],
            ),
          ),
          _gap,
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _itemSummary(card),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
                if ((card.note ?? '').isNotEmpty)
                  Text(
                    card.note!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.charcoal500,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
              ],
            ),
          ),
          _gap,
          SizedBox(
            width: _wTotal,
            child: Align(
              alignment: Alignment.centerRight,
              child: MoneyText(o.total, size: 13),
            ),
          ),
          _gap,
          SizedBox(
            width: _wAge,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _AgeLabel(at: o.createdAt),
                if (card.autoCancelled)
                  const Text(
                    'auto-cancelled',
                    style: TextStyle(
                      fontSize: 10,
                      color: AppColors.charcoal400,
                    ),
                  ),
              ],
            ),
          ),
          _gap,
          SizedBox(
            width: _wStage,
            // A chip is an unbreakable pill — it overflows a fixed cell rather
            // than wrapping. Shrink it instead, so a longer stage label or a
            // large system text size can't paint stripes across the row.
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: StatusChip(
                card.stage.label,
                tone: _stageChipTone(card.stage),
              ),
            ),
          ),
          SizedBox(
            width: _wMenu,
            child: _CardMenu(card: card),
          ),
        ],
      ),
    );
  }
}

// ───────────────────────────── Shared pieces ─────────────────────────────

class _AgeLabel extends StatelessWidget {
  const _AgeLabel({required this.at});

  final DateTime at;

  @override
  Widget build(BuildContext context) {
    final d = DateTime.now().difference(at);
    final label = d.inMinutes < 60
        ? '${d.inMinutes}m ago'
        : d.inHours < 24
        ? '${d.inHours}h ago'
        : '${d.inDays}d ago';
    return Text(
      label,
      style: const TextStyle(fontSize: 11, color: AppColors.charcoal400),
    );
  }
}

/// The one menu, shared by the card and the table row, so the two views can
/// never offer different actions.
class _CardMenu extends ConsumerWidget {
  const _CardMenu({required this.card});

  final AbandonedCheckout card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canManage = ref
        .watch(permissionsProvider)
        .can('abandoned_checkouts.manage');
    if (!canManage) return const SizedBox(width: 24);

    return PopupMenuButton<String>(
      tooltip: 'Actions',
      icon: const Icon(
        Icons.more_vert_rounded,
        size: 18,
        color: AppColors.charcoal400,
      ),
      padding: EdgeInsets.zero,
      onSelected: (value) {
        if (value == 'note') {
          editNote(context, ref, card);
        } else if (value == 'release') {
          confirmRelease(context, ref, card);
        } else {
          moveStage(context, ref, card, RecoveryStage.fromWire(value));
        }
      },
      itemBuilder: (context) => [
        for (final s in RecoveryStage.values)
          PopupMenuItem(
            value: s.wire,
            enabled: s != card.stage,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  s == card.stage
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 16,
                  color: _stageTone(s),
                ),
                const SizedBox(width: 10),
                Flexible(child: Text('Move to ${s.label}')),
              ],
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'note',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.sticky_note_2_outlined, size: 16),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  (card.note ?? '').isEmpty ? 'Add a note' : 'Edit note',
                ),
              ),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'release',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                card.canSendToPos
                    ? Icons.point_of_sale_rounded
                    : Icons.visibility_rounded,
                size: 16,
                color: AppColors.brand600,
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  card.canSendToPos
                      ? 'Accept — send to POS'
                      : 'Accept — make visible',
                  style: const TextStyle(
                    color: AppColors.brand700,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Call / WhatsApp the customer. Best-effort: a desktop till may have no
/// handler, and the number stays on screen either way.
class _ContactButton extends StatelessWidget {
  const _ContactButton._({
    required this.phone,
    required this.icon,
    required this.label,
    required this.whatsapp,
  });

  factory _ContactButton.call({required String phone}) => _ContactButton._(
    phone: phone,
    icon: Icons.call_rounded,
    label: 'Call',
    whatsapp: false,
  );

  factory _ContactButton.whatsapp({required String phone}) => _ContactButton._(
    phone: phone,
    icon: Icons.chat_rounded,
    label: 'WhatsApp',
    whatsapp: true,
  );

  final String phone;
  final IconData icon;
  final String label;
  final bool whatsapp;

  Future<void> _open() async {
    final digits = phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (digits.isEmpty) return;
    try {
      await launchUrl(
        whatsapp
            ? Uri.parse('https://wa.me/${digits.replaceAll('+', '')}')
            : Uri(scheme: 'tel', path: digits),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      // No dialer / browser handler — the number is shown above.
    }
  }

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: _open,
      icon: Icon(icon, size: 15),
      label: Text(label, style: const TextStyle(fontSize: 12)),
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: AppColors.charcoal600,
      ),
    );
  }
}

// ───────────────────────────── Actions ─────────────────────────────

String _itemSummary(AbandonedCheckout card) {
  final items = card.order.items;
  if (items.isEmpty) return 'No items';
  return items
      .map((i) => '${Formatters.number(i.quantity)}× ${i.productName}')
      .join(', ');
}

Color _stageTone(RecoveryStage stage) => switch (stage) {
  RecoveryStage.newLead => AppColors.brand500,
  RecoveryStage.contacted => AppColors.info,
  RecoveryStage.cancelled => AppColors.charcoal400,
};

StatusTone _stageChipTone(RecoveryStage stage) => switch (stage) {
  RecoveryStage.newLead => StatusTone.brand,
  RecoveryStage.contacted => StatusTone.info,
  RecoveryStage.cancelled => StatusTone.neutral,
};

Future<void> moveStage(
  BuildContext context,
  WidgetRef ref,
  AbandonedCheckout card,
  RecoveryStage stage,
) async {
  if (stage == card.stage) return;
  final messenger = ScaffoldMessenger.of(context);
  try {
    await ref
        .read(abandonedCheckoutsRepositoryProvider)
        .update(card.id, stage: stage);
    ref.invalidate(abandonedCheckoutsProvider);
    messenger.showSnackBar(
      SnackBar(content: Text('${card.order.orderNumber} → ${stage.label}')),
    );
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(_message(e))));
  }
}

Future<void> editNote(
  BuildContext context,
  WidgetRef ref,
  AbandonedCheckout card,
) async {
  final controller = TextEditingController(text: card.note ?? '');
  final saved = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Follow-up note'),
      content: TextField(
        controller: controller,
        autofocus: true,
        maxLines: 3,
        maxLength: 500,
        decoration: const InputDecoration(
          hintText: 'e.g. Rang — will collect and pay at 6pm',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, controller.text),
          child: const Text('Save'),
        ),
      ],
    ),
  );
  if (saved == null || !context.mounted) return;

  final messenger = ScaffoldMessenger.of(context);
  try {
    await ref
        .read(abandonedCheckoutsRepositoryProvider)
        .update(card.id, note: saved);
    ref.invalidate(abandonedCheckoutsProvider);
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(_message(e))));
  }
}

/// Accepting an unpaid order is the one action here with real consequences, so
/// it says plainly that no money has been taken and where the order will show
/// up. Everything else on this page is bookkeeping.
Future<void> confirmRelease(
  BuildContext context,
  WidgetRef ref,
  AbandonedCheckout card,
) async {
  final toPos = card.canSendToPos;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(toPos ? 'Send to the POS?' : 'Make this order visible?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${card.order.orderNumber} · ${card.order.customer?.name ?? 'Walk-up customer'}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          Text(
            toPos
                ? 'This order has NOT been paid for. It will appear on the '
                      'cashier\'s Online Orders tab and go to the kitchen, and the '
                      'register will collect the full amount when it is settled.'
                : 'This pre-order has NOT been paid for. It will appear on the '
                      'Private Orders page and on its delivery day like any other '
                      'pre-order. Payment is still outstanding.',
            style: const TextStyle(color: AppColors.charcoal600, height: 1.35),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Expanded(child: Text('Amount to collect')),
              const SizedBox(width: 12),
              MoneyText(card.order.total, size: 16),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(toPos ? 'Send to POS' : 'Make visible'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;

  final messenger = ScaffoldMessenger.of(context);
  try {
    await ref.read(abandonedCheckoutsRepositoryProvider).release(card.id);
    ref.invalidate(abandonedCheckoutsProvider);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          toPos
              ? '${card.order.orderNumber} is now on the POS — collect ${Formatters.money(card.order.total)}.'
              : '${card.order.orderNumber} is now visible in Private Orders.',
        ),
      ),
    );
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(_message(e))));
  }
}

String _message(Object e) =>
    e is ApiException ? e.message : 'Something went wrong. Try again.';
