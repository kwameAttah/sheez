import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/app_colors.dart';
import '../data/meal_company.dart';
import 'meal_programmes_page.dart' show mpErrorText;

/// An employee's own meal-ordering page (`/meal-order/{token}`). No sign-in:
/// the private link is the key, and it shows only that one person's choices.
/// No prices and no colleagues.
class MealOrderPage extends ConsumerStatefulWidget {
  const MealOrderPage({super.key, required this.token});
  final String token;
  @override
  ConsumerState<MealOrderPage> createState() => _MealOrderPageState();
}

class _MealOrderPageState extends ConsumerState<MealOrderPage> {
  /// What the person has picked on this screen, before the server has it back.
  final Map<String, String?> _mine = {};
  final Set<String> _saving = {};
  String? _error;

  Future<void> _choose(OrderDay day, OrderSlot slot, String? dishId) async {
    final key = '${day.date}|${slot.slotId}';
    final before = _mine.containsKey(key) ? _mine[key] : slot.dishId;
    setState(() {
      _mine[key] = dishId;
      _saving.add(key);
      _error = null;
    });
    try {
      await ref.read(mealCompanyRepositoryProvider).choose(widget.token, date: day.date, slotId: slot.slotId, dishId: dishId);
    } catch (e) {
      // Put it back: the screen must never show a choice the kitchen does not have.
      if (mounted) {
        setState(() {
          _mine[key] = before;
          _error = mpErrorText(e);
        });
      }
    } finally {
      if (mounted) setState(() => _saving.remove(key));
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = ref.watch(orderPageProvider(widget.token));
    return Scaffold(
      backgroundColor: AppColors.cream50,
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: page.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.link_off_rounded, size: 40, color: AppColors.charcoal400),
                    const SizedBox(height: 12),
                    Text(mpErrorText(e), textAlign: TextAlign.center),
                  ],
                ),
              ),
              data: (d) => ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text('Hello ${d.name}', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 2),
                  Text('${d.institutionName} · ${d.programmeName}', style: const TextStyle(color: AppColors.charcoal500)),
                  const SizedBox(height: 4),
                  const Text('Choose your meal for each day. You can change it until ordering closes.',
                      style: TextStyle(color: AppColors.charcoal500)),
                  if (_error != null)
                    Container(
                      key: const Key('order-error'),
                      margin: const EdgeInsets.only(top: 12),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: const Color(0xFFF8E3E3), borderRadius: BorderRadius.circular(10)),
                      child: Text(_error!, style: const TextStyle(color: AppColors.danger)),
                    ),
                  const SizedBox(height: 12),
                  if (d.days.isEmpty) const Text('There are no meals to order for at the moment.'),
                  for (final day in d.days) _dayCard(day),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _dayCard(OrderDay day) {
    final date = DateTime.tryParse(day.date);
    final title = date == null ? day.date : DateFormat('EEEE d MMMM').format(date);
    final closes = day.closesAt == null ? '' : DateFormat('EEE d MMM, HH:mm').format(day.closesAt!);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.cream100),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          Text(day.closed ? 'Ordering has closed' : 'Order by $closes',
              style: TextStyle(fontSize: 13, color: day.closed ? AppColors.danger : AppColors.charcoal500)),
          for (final slot in day.slots) ...[
            const SizedBox(height: 8),
            if (day.slots.length > 1) Text(slot.name, style: const TextStyle(fontWeight: FontWeight.w600)),
            _choices(day, slot),
          ],
        ],
      ),
    );
  }

  Widget _choices(OrderDay day, OrderSlot slot) {
    final key = '${day.date}|${slot.slotId}';
    final chosen = _mine.containsKey(key) ? _mine[key] : slot.dishId;
    final busy = _saving.contains(key);
    if (day.closed) {
      final name = day.dishes.where((x) => x.id == chosen).map((x) => x.name).firstOrNull;
      return Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(name == null ? 'You did not order.' : 'You ordered: $name', style: const TextStyle(fontWeight: FontWeight.w500)),
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final dish in day.dishes)
          ChoiceChip(
            key: Key('order-${day.date}-${dish.id}'),
            label: Text(dish.name),
            selected: chosen == dish.id,
            onSelected: busy ? null : (on) => _choose(day, slot, on ? dish.id : null),
          ),
        if (chosen != null)
          ActionChip(
            label: const Text('No meal'),
            onPressed: busy ? null : () => _choose(day, slot, null),
          ),
      ],
    );
  }
}
