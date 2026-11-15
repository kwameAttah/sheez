import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../roles/data/roles_repository.dart';
import '../data/meal_company.dart';
import '../data/meal_programmes_models.dart';
import 'meal_programmes_page.dart';

/// Meal programmes, step 7: the dashboard. Orders, meals served, amount billed,
/// money received and revenue earned are different numbers, each under its own
/// label with what it means. They are never added together.
class MealDashboardPage extends ConsumerStatefulWidget {
  const MealDashboardPage({super.key});
  @override
  ConsumerState<MealDashboardPage> createState() => _MealDashboardPageState();
}

class _MealDashboardPageState extends ConsumerState<MealDashboardPage> {
  late DateTime _to = DateTime.now();
  late DateTime _from = DateTime(_to.year, _to.month, 1);

  ({String from, String to}) get _key => (from: mpIsoDate(_from), to: mpIsoDate(_to));

  Future<void> _pickRange() async {
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime.now().subtract(const Duration(days: 730)),
      lastDate: DateTime.now(),
      initialDateRange: DateTimeRange(start: _from, end: _to),
    );
    if (r != null) {
      setState(() {
        _from = r.start;
        _to = r.end;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(permissionsProvider).can('meal_programmes.finance')) {
      return const Scaffold(
        body: EmptyState(
          icon: Icons.lock_outline_rounded,
          title: 'You do not have access to the meal dashboard',
          message: 'Ask the store owner to give your role access on the Roles page.',
        ),
      );
    }
    final dash = ref.watch(mealDashboardProvider(_key));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Meal dashboard'),
      ),
      body: SafeArea(
        child: AsyncValueView<MealDashboard>(
          value: dash,
          onRetry: () => ref.invalidate(mealDashboardProvider(_key)),
          data: (d) => Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 980),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  // In the page, not the app bar: it does not fit beside the title on a phone.
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      key: const Key('dash-period'),
                      onPressed: _pickRange,
                      icon: const Icon(Icons.date_range_rounded, size: 18),
                      label: Text('${_key.from} to ${_key.to}'),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (d.programmes.isEmpty)
                    const EmptyState(title: 'No live programme yet', message: 'Figures appear here once a programme has gone live.'),
                  if (d.waiting > 0) _Waiting(d: d),
                  if (d.programmes.any((p) => !p.company))
                    _Group(title: 'Schools and guardians', tiles: [
                      _Fig('Money received', mpMoney(d.g('receivedCents')), 'Payments confirmed in this period'),
                      _Fig('Revenue earned', mpMoney(d.g('earnedCents')), 'Meals actually served in this period'),
                      _Fig('Paid ahead, not yet eaten', mpMoney(d.g('heldCents')), 'Held for children now. Not income yet'),
                      _Fig('Owed by guardians', mpMoney(d.g('owedCents')), 'Meals eaten and not yet paid for', warn: d.g('owedCents') > 0),
                      if (d.g('refundsHeldCents') > 0)
                        _Fig('Refunds waiting to be paid', mpMoney(d.g('refundsHeldCents')), 'Approved, money not yet sent'),
                    ]),
                  if (d.programmes.any((p) => p.company))
                    _Group(title: 'Companies', tiles: [
                      _Fig('Meals ordered', '${d.c('orderedMeals')}', 'Orders placed for this period'),
                      _Fig('Meals collected', '${d.c('collectedMeals')}', 'Actually handed over'),
                      _Fig('Revenue earned', mpMoney(d.c('earnedCents')), 'Meals collected, at their price'),
                      _Fig('Billed', mpMoney(d.c('billedCents')), 'Statements issued in this period'),
                      _Fig('Money received', mpMoney(d.c('receivedCents')), 'Company payments in this period'),
                      _Fig('Still owed', mpMoney(d.c('outstandingCents')), 'On all statements, as of now', warn: d.c('outstandingCents') > 0),
                    ]),
                  if (d.programmes.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text('Today, ${d.date}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 6),
                    for (final p in d.programmes) _ProgrammeToday(p: p),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Fig {
  const _Fig(this.label, this.value, this.means, {this.warn = false});
  final String label;
  final String value;
  final String means;
  final bool warn;
}

class _Group extends StatelessWidget {
  const _Group({required this.title, required this.tiles});
  final String title;
  final List<_Fig> tiles;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            Wrap(
              spacing: 16,
              runSpacing: 14,
              children: [
                for (final t in tiles)
                  SizedBox(
                    width: 200,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(t.label, style: const TextStyle(fontSize: 13, color: AppColors.charcoal600)),
                        Text(t.value,
                            style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: t.warn ? AppColors.danger : null)),
                        Text(t.means, style: const TextStyle(fontSize: 12, color: AppColors.charcoal400)),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Waiting extends StatelessWidget {
  const _Waiting({required this.d});
  final MealDashboard d;

  @override
  Widget build(BuildContext context) {
    final items = <(String, int)>[
      ('Payment slips to check', d.w('slipsWaiting')),
      ('Refunds to approve', d.w('refundsAwaitingApproval')),
      ('Refunds to pay out', d.w('refundsAwaitingPayment')),
      ('Transfers to approve', d.w('transfersAwaitingApproval')),
      ('Company questions open', d.w('disputesOpen')),
    ].where((x) => x.$2 > 0).toList();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        key: const Key('dash-waiting'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: const Color(0xFFFBF1DD), borderRadius: BorderRadius.circular(14)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Waiting on someone', style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF9A6B14))),
            const SizedBox(height: 4),
            for (final i in items) Text('${i.$2} · ${i.$1}'),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(onPressed: () => context.go('/meal-payments'), child: const Text('Open meal payments')),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProgrammeToday extends StatelessWidget {
  const _ProgrammeToday({required this.p});
  final DashProgramme p;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${p.institutionName} · ${p.name}', style: const TextStyle(fontWeight: FontWeight.w700)),
            if (p.slots.isEmpty) const Text('Not serving today.', style: TextStyle(color: AppColors.charcoal500)),
            for (final s in p.slots)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  p.company
                      ? '${s.name}: ${s.served} of ${s.eligible} collected'
                      : '${s.name}: ${s.served} of ${s.eligible} served · ${s.paidAndAte} paid and ate · '
                          '${s.unpaidAndAte} ate on credit · ${s.paidAndAbsent} paid, not served · ${s.noPaymentNoMeal} no payment, no meal',
                ),
              ),
            const SizedBox(height: 4),
            Text(
              p.company
                  ? 'This period: ${p.orderedMeals} ordered · ${p.mealsServed} collected · earned ${mpMoney(p.earnedCents)} · owed ${mpMoney(p.outstandingCents)}'
                  : 'This period: ${p.mealsServed} meals · earned ${mpMoney(p.earnedCents)} · held ${mpMoney(p.heldCents)} · owed ${mpMoney(p.owedCents)}',
              style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
            ),
          ],
        ),
      ),
    );
  }
}
