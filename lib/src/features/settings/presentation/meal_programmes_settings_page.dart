import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/enums.dart';
import '../../accounting/data/accounting_repository.dart';
import '../../auth/application/auth_controller.dart';
import '../../meal_programmes/data/meal_checkin.dart';
import '../../meal_programmes/presentation/check_in_pages.dart';
import '../../roles/data/roles_repository.dart';
import '../../sms/data/sms_repository.dart';
import 'settings_shell.dart';

/// Settings → Meal programmes: everything a store sets up once for the module
/// to work, in one place. The check-in method is chosen right here (the same
/// [CheckInMethodPicker] as `/meal-check-in`); the rest is set elsewhere and
/// this page says where it stands and links to it:
///   - who can use it (the five permissions, OWNER-only until granted),
///   - payment slips by WhatsApp (Chat on + a number connected),
///   - the books (posting needs Accounting and a Finance Manager's switch),
///   - prices, meal times and the cut-off, which belong to each programme.
class MealProgrammesSettingsPage extends ConsumerWidget {
  const MealProgrammesSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entitled = ref.watch(mealProgrammesEntitledProvider);
    final perms = ref.watch(permissionsProvider);
    final isAdmin = ref.watch(authControllerProvider).valueOrNull?.user?.isAdmin ?? false;

    Widget body;
    if (!entitled) {
      body = const EmptyState(
        icon: Icons.school_outlined,
        title: 'Meal programmes isn’t switched on for this store',
        message: 'Ask the goFoodBase team to switch it on.',
      );
    } else if (!perms.can('meal_programmes.view')) {
      body = const EmptyState(
        icon: Icons.lock_outline_rounded,
        title: 'You do not have access to meal programmes',
        message: 'Ask the store owner to give your role access on the Roles page.',
      );
    } else {
      body = ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
        children: [
          Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: kSettingsFormMaxWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'What to set up once so you can feed schools and companies: how people check in, '
                    'who on your team can do what, payment slips by WhatsApp, and your books.',
                    style: _muted,
                  ),
                  const SizedBox(height: 16),
                  const SettingsSection(
                    title: 'How people check in',
                    description: 'How the person collecting a meal is found at the serving point.',
                    children: [_CheckInSection()],
                  ),
                  const SizedBox(height: 16),
                  SettingsSection(
                    title: 'Who can use it',
                    description: 'Owners and admins can do everything. Everyone else sees only what their role '
                        'has been given, so the person serving lunch never sees parents’ payments.',
                    children: [
                      _PermissionsSection(showHolders: isAdmin),
                      const SettingsLinkTile(
                        icon: Icons.admin_panel_settings_outlined,
                        title: 'Roles',
                        subtitle: 'Give a role one of these',
                        path: '/roles',
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const SettingsSection(
                    title: 'Payment slips by WhatsApp',
                    description: 'When a parent sends a payment slip to your WhatsApp number, it waits under '
                        'Meal payments for someone to check against your statement.',
                    children: [_WhatsappSection()],
                  ),
                  const SizedBox(height: 16),
                  const SettingsSection(
                    title: 'In the books',
                    description: 'Whether meal payments, meals and refunds are posted to your accounts.',
                    children: [_BooksSection()],
                  ),
                  const SizedBox(height: 16),
                  const SettingsSection(
                    title: 'Prices, meal times and ordering',
                    description: 'Set on each programme, because every school and company has its own deal.',
                    children: [
                      SettingsLinkTile(
                        icon: Icons.school_outlined,
                        title: 'Meal programmes',
                        subtitle: 'Prices, meal times, the ordering cut-off, who pays and serving on credit',
                        path: '/meal-programmes',
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }
    return Scaffold(appBar: settingsAppBar('Meal programmes'), body: body);
  }
}

const _muted = TextStyle(fontSize: 13, height: 1.4, color: AppColors.charcoal500);

/// One line of status: a coloured mark and a sentence.
class _Status extends StatelessWidget {
  const _Status(this.ok, this.text, {this.detail});

  /// true = set up, false = needs doing, null = not applicable / unknown.
  final bool? ok;
  final String text;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final (icon, color) = switch (ok) {
      true => (Icons.check_circle_rounded, AppColors.success),
      false => (Icons.error_outline_rounded, AppColors.warning),
      null => (Icons.info_outline_rounded, AppColors.charcoal400),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                if (detail != null) ...[
                  const SizedBox(height: 2),
                  Text(detail!, style: _muted),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CheckInSection extends ConsumerWidget {
  const _CheckInSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AsyncValueView<CheckInMethod>(
      value: ref.watch(checkInMethodProvider),
      onRetry: () => ref.invalidate(checkInMethodProvider),
      data: (current) => CheckInMethodPicker(current: current),
    );
  }
}

/// The module's five permissions, in plain words, and (for an admin, who can
/// read the role matrix) which roles hold each right now.
class _PermissionsSection extends ConsumerWidget {
  const _PermissionsSection({required this.showHolders});
  final bool showHolders;

  static const keys = <(String, String, String)>[
    ('meal_programmes.serve', 'Serve meals', 'The serving list only: find a person and serve.'),
    ('meal_programmes.view', 'See programmes', 'Schools, companies, members and parents.'),
    ('meal_programmes.manage', 'Run programmes',
        'Set up programmes and members, upload lists, change how people check in, undo a meal served by mistake.'),
    ('meal_programmes.finance', 'Check payments',
        'Payment slips, receipts, parents’ statements, company bills and the meal dashboard.'),
    ('meal_programmes.approve', 'Approve',
        'Transfers between children, refunds and reversing a payment. Best given to a second person.'),
  ];

  static const roles = [UserRole.owner, UserRole.manager, UserRole.cashier, UserRole.kitchen, UserRole.driver];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final held = <String, List<String>>{};
    var loading = false;
    if (showHolders) {
      for (final r in roles) {
        final p = ref.watch(rolePermissionsProvider(r.wire));
        if (p.isLoading && !p.hasValue) loading = true;
        for (final k in p.valueOrNull ?? const <String>{}) {
          held.putIfAbsent(k, () => []).add(r.label);
        }
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (key, title, what) in keys)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(what, style: _muted),
                if (showHolders) ...[
                  const SizedBox(height: 2),
                  Text(
                    loading
                        ? 'Checking roles…'
                        : (held[key]?.isNotEmpty ?? false)
                            ? 'Given to: ${held[key]!.join(', ')}'
                            : 'Not given to any role yet',
                    key: Key('mp-perm-$key'),
                    style: TextStyle(
                      fontSize: 12.5,
                      color: (held[key]?.isNotEmpty ?? false) ? AppColors.success : AppColors.warning,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class _WhatsappSection extends ConsumerWidget {
  const _WhatsappSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chatOn = ref.watch(whatsappInboxEntitledProvider);
    final cfg = ref.watch(smsConfigProvider);
    final connected = cfg.valueOrNull?.whatsappConnected ?? false;
    final number = cfg.valueOrNull?.whatsappConnectedNumber;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Status(
          chatOn,
          chatOn ? 'Chat is switched on' : 'Chat isn’t switched on for this store',
          detail: chatOn ? null : 'Ask the goFoodBase team. Until then, payments are recorded by hand under Meal payments.',
        ),
        _Status(
          cfg.isLoading && !cfg.hasValue ? null : connected,
          cfg.isLoading && !cfg.hasValue
              ? 'Checking your WhatsApp number…'
              : connected
                  ? 'WhatsApp connected${(number ?? '').isEmpty ? '' : ': $number'}'
                  : 'No WhatsApp number connected',
          detail: connected
              ? 'The goFoodBase team also points the number at Chat once (Connect incoming).'
              : 'Connect the shop’s number under Customer notifications.',
        ),
        const SettingsLinkTile(
          icon: Icons.chat_outlined,
          title: 'Customer notifications',
          subtitle: 'Connect the shop’s WhatsApp number',
          path: '/settings/customer-notifications',
        ),
      ],
    );
  }
}

class _BooksSection extends ConsumerWidget {
  const _BooksSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(financeAccountingEntitledProvider)) {
      return const _Status(
        null,
        'Accounting isn’t switched on for this store',
        detail: 'Meal payments and balances stay in Meal payments and the meal dashboard.',
      );
    }
    final status = ref.watch(mealPostingStatusProvider);
    final enabled = status.valueOrNull?['enabled'] == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Status(
          status.isLoading && !status.hasValue ? null : enabled,
          status.isLoading && !status.hasValue
              ? 'Checking…'
              : enabled
                  ? 'Posting to the books'
                  : 'Not posting to the books yet',
          detail: enabled
              ? 'Payments, meals, refunds and company bills post automatically.'
              : 'A Finance Manager switches it on once, under Accounting → Settings.',
        ),
        const SettingsLinkTile(
          icon: Icons.menu_book_outlined,
          title: 'Accounting settings',
          subtitle: 'Post meal programmes to the books',
          path: '/accounting/settings',
        ),
      ],
    );
  }
}
