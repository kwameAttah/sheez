import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../models/accounting.dart';

/// Shared building blocks for the Accounting screens. On screen, finance keeps
/// the existing FoodBase look (cream background, terracotta, serif titles,
/// rounded cards, tabular numerals) — PRD 6.8.

class AccountingPage extends StatelessWidget {
  const AccountingPage({
    super.key,
    required this.title,
    this.subtitle,
    this.actions = const [],
    this.primaryAction,
    required this.child,
    this.floatingActionButton,
    this.bottom,
  });

  final String title;
  final String? subtitle;

  /// Compact (icon) actions, always beside the title.
  final List<Widget> actions;

  /// A labelled button: beside the title on wide screens, under it on phones
  /// so the title never gets squeezed into a sliver.
  final Widget? primaryAction;
  final Widget child;
  final Widget? floatingActionButton;
  final Widget? bottom;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: floatingActionButton,
      bottomNavigationBar: bottom,
      body: LayoutBuilder(
        builder: (context, c) {
          final narrow = c.maxWidth < 600;
          final heading = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: AppTypography.display(size: narrow ? 24 : 26)),
              if (subtitle != null) ...[
                const SizedBox(height: 4),
                Text(subtitle!, style: const TextStyle(fontSize: 13, color: AppColors.charcoal500)),
              ],
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(narrow ? 16 : 20, 16, 12, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: heading),
                        if (primaryAction != null && !narrow)
                          Padding(
                            padding: const EdgeInsets.only(left: 8, top: 4),
                            child: primaryAction,
                          ),
                        ...actions,
                      ],
                    ),
                    if (primaryAction != null && narrow)
                      Padding(padding: const EdgeInsets.only(top: 10), child: primaryAction),
                  ],
                ),
              ),
              Expanded(child: child),
            ],
          );
        },
      ),
    );
  }
}

/// Money in pesewas, right-aligned tabular figures, negatives in brackets.
class CentsText extends StatelessWidget {
  const CentsText(
    this.cents, {
    super.key,
    this.size = 14,
    this.weight = FontWeight.w500,
    this.color = AppColors.charcoal900,
    this.blankZero = false,
  });

  final int cents;
  final double size;
  final FontWeight weight;
  final Color color;

  /// Statements show a dash for zero; operational lists show 0.00.
  final bool blankZero;

  @override
  Widget build(BuildContext context) {
    return Text(
      blankZero && cents == 0 ? '–' : formatCents(cents),
      textAlign: TextAlign.right,
      style: AppTypography.mono(size: size, weight: weight, color: color),
    );
  }
}

class Panel extends StatelessWidget {
  const Panel({super.key, required this.child, this.padding = const EdgeInsets.all(16)});
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    // A Material (not a coloured Container) so ListTiles inside keep their ink.
    return Material(
      color: Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.cream200),
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

/// A KPI tile: label, number never truncated, optional tap-through.
class KpiTile extends StatelessWidget {
  const KpiTile({
    super.key,
    required this.label,
    required this.value,
    this.caption,
    this.color = AppColors.charcoal900,
    this.icon,
    this.onTap,
  });

  final String label;
  final String value;
  final String? caption;
  final Color color;
  final IconData? icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.cream200),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 16, color: color),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Text(
                      label,
                      style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(value, style: AppTypography.display(size: 24).copyWith(color: color)),
              ),
              if (caption != null) ...[
                const SizedBox(height: 4),
                Text(caption!, style: const TextStyle(fontSize: 12, color: AppColors.charcoal500)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

void showAccountingError(BuildContext context, Object e) {
  final msg = e is ApiException ? e.detailedMessage : 'Something went wrong: $e';
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
}

void showAccountingMessage(BuildContext context, String msg) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
}

/// Ask for a required reason/comment (rejecting, reversing, reopening).
Future<String?> askForText(
  BuildContext context, {
  required String title,
  required String label,
  String confirm = 'Confirm',
  String? help,
}) async {
  final ctrl = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (help != null) ...[
              Text(help, style: const TextStyle(color: AppColors.charcoal600)),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: ctrl,
              autofocus: true,
              maxLines: 3,
              minLines: 1,
              onChanged: (_) => set(() {}),
              decoration: InputDecoration(labelText: label),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: ctrl.text.trim().length >= 3 ? () => Navigator.pop(ctx, true) : null,
            child: Text(confirm),
          ),
        ],
      ),
    ),
  );
  return ok == true ? ctrl.text.trim() : null;
}

/// Searchable account chooser (by code or name).
Future<LedgerAccount?> pickAccount(
  BuildContext context,
  List<LedgerAccount> accounts, {
  Set<String>? types,
  String title = 'Choose an account',
}) {
  final options = accounts
      .where((a) => a.isActive && (types == null || types.contains(a.type)))
      .toList();
  return showDialog<LedgerAccount>(
    context: context,
    builder: (ctx) {
      var q = '';
      return StatefulBuilder(
        builder: (ctx, set) {
          final shown = options
              .where(
                (a) =>
                    q.isEmpty ||
                    a.code.startsWith(q) ||
                    a.name.toLowerCase().contains(q.toLowerCase()),
              )
              .toList();
          return AlertDialog(
            title: Text(title),
            contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            content: SizedBox(
              width: 420,
              height: 460,
              child: Column(
                children: [
                  TextField(
                    autofocus: true,
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search_rounded),
                      hintText: 'Search by code or name',
                    ),
                    onChanged: (v) => set(() => q = v.trim()),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (_, i) {
                        final a = shown[i];
                        return ListTile(
                          dense: true,
                          title: Text('${a.code}  ${a.name}'),
                          subtitle: Text('${accountTypeLabel(a.type)} · ${a.group}'),
                          onTap: () => Navigator.pop(ctx, a),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
          );
        },
      );
    },
  );
}

/// Pick a month (YYYY-MM) from the last three years.
Future<String?> pickMonth(BuildContext context, String current) {
  final now = DateTime.now();
  final months = [for (var i = 0; i < 36; i++) DateTime(now.year, now.month - i, 1)];
  const names = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
  return showDialog<String>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Choose a month'),
      children: [
        SizedBox(
          width: 320,
          height: 420,
          child: ListView(
            children: [
              for (final m in months)
                ListTile(
                  selected: periodLabelKey(m) == current,
                  title: Text('${names[m.month - 1]} ${m.year}'),
                  onTap: () => Navigator.pop(ctx, periodLabelKey(m)),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

String periodLabelKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';

/// "2026-11" → "November 2026".
String periodName(String period) {
  const names = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
  final parts = period.split('-');
  if (parts.length != 2) return period;
  final m = int.tryParse(parts[1]) ?? 1;
  return '${names[(m - 1).clamp(0, 11)]} ${parts[0]}';
}

/// "2026-11-03" → "03 Nov 2026" (PRD 6.0 date format).
String niceDate(String ymd) {
  const short = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final p = ymd.split('-');
  if (p.length != 3) return ymd;
  final m = int.tryParse(p[1]) ?? 1;
  return '${p[2]} ${short[(m - 1).clamp(0, 11)]} ${p[0]}';
}

/// Shown on any accounting page before the books are set up.
class NotSetUpState extends StatelessWidget {
  const NotSetUpState({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.menu_book_outlined, size: 44, color: AppColors.brand500),
            const SizedBox(height: 12),
            const Text(
              'Your books are not set up yet.',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => context.go('/accounting'),
              child: const Text('Go to set-up'),
            ),
          ],
        ),
      ),
    );
  }
}

bool isNotSetUpError(Object e) => e is ApiException && e.code == 'ACCOUNTING_NOT_SET_UP';
