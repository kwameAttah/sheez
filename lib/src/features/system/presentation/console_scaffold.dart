import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../application/acting_tenant_controller.dart';
import 'tenant_picker.dart';

/// Shared chrome for every System-console section page.
///
/// The console is an internal operator surface living inside a warm consumer
/// POS app, so each page states three things plainly: where you are (serif
/// title + one-line subtitle), that this is back-office ("Internal" marker),
/// and — for store-scoped pages — which store a change will land on (the
/// [StoreContextBar], the console's signature element). Content scrolls in the
/// slot below a fixed header, matching how the tenant app's pages behave.
class ConsolePage extends ConsumerWidget {
  const ConsolePage({
    super.key,
    required this.title,
    required this.subtitle,
    required this.child,
    this.storeScoped = false,
    this.actions = const [],
  });

  final String title;
  final String subtitle;
  final Widget child;

  /// Whether this section acts on ONE store. When true a [StoreContextBar]
  /// pins under the header and the body is gated until a store is picked —
  /// platform staff have no home store, so there is nothing to show otherwise.
  final bool storeScoped;

  /// Optional header-right actions (e.g. a refresh button).
  final List<Widget> actions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final acting = ref.watch(actingTenantControllerProvider).valueOrNull;

    return ColoredBox(
      color: AppColors.cream100,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Header(title: title, subtitle: subtitle, actions: actions),
          if (storeScoped)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: StoreContextBar(acting: acting),
            ),
          Expanded(
            child: storeScoped && acting == null
                ? const _ChooseStoreBody()
                : child,
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    required this.subtitle,
    required this.actions,
  });

  final String title;
  final String subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        style: AppTypography.display(size: 26),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 12),
                    const _InternalBadge(),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: const TextStyle(
                      fontSize: 13.5, color: AppColors.charcoal500),
                ),
              ],
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

/// The operator-console identity cue: a small dark pill marking every page as
/// back-office. Deliberately charcoal (not brand terracotta) so it reads as
/// system chrome against the warm content — a restrained nod to the fact that
/// none of this is visible to stores.
class _InternalBadge extends StatelessWidget {
  const _InternalBadge();

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Platform staff only — never visible to stores',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: AppColors.charcoal950,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.shield_outlined,
                size: 12, color: AppColors.cream200),
            const SizedBox(width: 5),
            Text(
              'INTERNAL',
              style: AppTypography.mono(
                size: 10,
                weight: FontWeight.w700,
                color: AppColors.cream100,
              ).copyWith(letterSpacing: 0.8),
            ),
          ],
        ),
      ),
    );
  }
}

/// Which store the store-scoped pages act on — pinned under the header so a
/// config change is never applied to the wrong store by mistake. When acting
/// it shows the store; when not, it invites the operator to pick one.
class StoreContextBar extends ConsumerWidget {
  const StoreContextBar({super.key, required this.acting});

  final ActingTenant? acting;

  void _pick(BuildContext context) => showDialog<void>(
        context: context,
        builder: (_) => const TenantPickerDialog(),
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (acting == null) {
      return _Shell(
        background: AppColors.cream200,
        border: AppColors.cream400,
        leading: const Icon(Icons.storefront_outlined,
            size: 20, color: AppColors.cream900),
        title: 'No store selected',
        subtitle: 'Pick a store to manage its setup, billing and more.',
        action: FilledButton.icon(
          onPressed: () => _pick(context),
          icon: const Icon(Icons.search_rounded, size: 18),
          label: const Text('Choose store'),
        ),
      );
    }

    final initial =
        acting!.name.isEmpty ? '?' : acting!.name.characters.first.toUpperCase();
    return _Shell(
      background: AppColors.brand50,
      border: AppColors.brand200,
      leading: CircleAvatar(
        radius: 16,
        backgroundColor: AppColors.brand600,
        child: Text(initial,
            style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 14)),
      ),
      overline: 'MANAGING',
      title: acting!.name,
      subtitle: acting!.slug.isEmpty ? 'Acting on this store' : acting!.slug,
      action: OutlinedButton.icon(
        onPressed: () => _pick(context),
        icon: const Icon(Icons.sync_alt_rounded, size: 16),
        label: const Text('Change'),
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.brand700,
          side: const BorderSide(color: AppColors.brand300),
        ),
      ),
    );
  }
}

class _Shell extends StatelessWidget {
  const _Shell({
    required this.background,
    required this.border,
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.action,
    this.overline,
  });

  final Color background;
  final Color border;
  final Widget leading;
  final String? overline;
  final String title;
  final String subtitle;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          leading,
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (overline != null)
                  Text(
                    overline!,
                    style: AppTypography.mono(
                      size: 10,
                      weight: FontWeight.w700,
                      color: AppColors.brand700,
                    ).copyWith(letterSpacing: 0.8),
                  ),
                Text(
                  title,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w700),
                ),
                Text(
                  subtitle,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          action,
        ],
      ),
    );
  }
}

/// A single figure for a [ConsoleStatRow].
class ConsoleStat {
  const ConsoleStat({required this.label, required this.value, this.accent});
  final String label;
  final String value;
  final Color? accent;
}

/// A responsive row of summary stat cards, shown above a console list. Wraps to
/// two-per-row when the content area is narrow.
class ConsoleStatRow extends StatelessWidget {
  const ConsoleStatRow(this.stats, {super.key});
  final List<ConsoleStat> stats;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 6),
      child: LayoutBuilder(
        builder: (context, c) {
          // 4 cards on wide, 2 across on narrow, so nothing squishes.
          final perRow = c.maxWidth >= 720 ? stats.length : 2;
          const gap = 12.0;
          final w = (c.maxWidth - gap * (perRow - 1)) / perRow;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final s in stats) SizedBox(width: w, child: _Card(s)),
            ],
          );
        },
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card(this.stat);
  final ConsoleStat stat;

  @override
  Widget build(BuildContext context) {
    final accent = stat.accent ?? AppColors.charcoal900;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 13),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.cream300),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 6,
                height: 6,
                decoration:
                    BoxDecoration(color: accent, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  stat.label.toUpperCase(),
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                    color: AppColors.charcoal500,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            stat.value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.display(size: 22, color: accent),
          ),
        ],
      ),
    );
  }
}

class _ChooseStoreBody extends StatelessWidget {
  const _ChooseStoreBody();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.storefront_outlined,
                size: 44, color: AppColors.charcoal300),
            const SizedBox(height: 12),
            const Text(
              'Choose a store to manage',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            const SizedBox(
              width: 320,
              child: Text(
                'Use the bar above, or open the Stores section to pick one '
                'from the full list with billing status.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: AppColors.charcoal500),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
