import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../models/enums.dart';
import '../../../models/store_settings.dart';
import '../../auth/application/auth_controller.dart';
import 'settings_shell.dart';

/// Settings → Payments & billing: money in (how customers pay, payouts) and
/// money out (the plan, the SMS wallet), plus the Expenses module switch.
class BillingSettingsPage extends ConsumerWidget {
  const BillingSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isAdmin =
        ref.watch(authControllerProvider).valueOrNull?.user?.isAdmin ?? false;
    return SettingsAreaPage(
      title: isAdmin ? 'Payments & billing' : 'Billing & wallet',
      builder: (s, discard) => _BillingForm(settings: s, onDiscard: discard),
    );
  }
}

class _BillingForm extends ConsumerStatefulWidget {
  const _BillingForm({required this.settings, required this.onDiscard});
  final StoreSettings settings;
  final VoidCallback onDiscard;

  @override
  ConsumerState<_BillingForm> createState() => _BillingFormState();
}

class _BillingFormState extends ConsumerState<_BillingForm>
    with SettingsAreaFormState {
  late bool _financeModule = widget.settings.financeModuleEnabled;

  @override
  void initState() {
    super.initState();
    captureBaseline();
  }

  @override
  Map<String, Object?> buildPatch() => {'financeModuleEnabled': _financeModule};

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).valueOrNull?.user;
    final isAdmin = user?.isAdmin ?? false;
    // Platform staff land on the staff version of the Payouts page (the same
    // widget, switching on role) — a shortcut, not a second UI.
    final isPlatformStaff = user?.role == UserRole.systemAdmin;
    // No dead switch: when platform staff turned the Finance module off for
    // this store, its enable toggle is hidden too.
    final financeAvailable = ref.watch(defaultOnFlagProvider('finance_module'));

    return SettingsAreaBody(
      intro: isAdmin
          ? 'How your customers pay you, how that money reaches you, and what '
                'you pay for goFoodBase.'
          : 'Your goFoodBase plan and your SMS wallet.',
      dirty: dirty,
      saving: saving,
      justSaved: justSaved,
      onSave: save,
      onDiscard: widget.onDiscard,
      children: [
        if (isAdmin)
          SettingsSection(
            title: 'Getting paid',
            children: [
              const SettingsLinkTile(
                icon: Icons.credit_card_rounded,
                title: 'Payments',
                subtitle: 'How customers pay, for each kind of order',
                path: '/settings/payments',
              ),
              SettingsLinkTile(
                icon: Icons.payments_rounded,
                title: 'Payouts',
                subtitle: isPlatformStaff
                    ? 'Balance, payout history and the momo account money is sent to'
                    : 'What you have been paid, what is still coming, and the '
                          'momo account it goes to',
                path: '/settings/payouts',
              ),
            ],
          ),
        const SettingsSection(
          title: 'Your plan',
          children: [
            SettingsLinkTile(
              icon: Icons.workspace_premium_rounded,
              title: 'Subscription & billing',
              subtitle: 'Plan, renewal status and payments',
              path: '/settings/subscription',
            ),
            SettingsLinkTile(
              icon: Icons.account_balance_wallet_outlined,
              title: 'Wallet',
              subtitle: 'Balance, service prices and top-up',
              path: '/settings/wallet',
            ),
          ],
        ),
        if (financeAvailable)
          SettingsSection(
            title: 'Expenses',
            children: [
              SettingsSwitch(
                title: 'Expenses module',
                subtitle: 'Track expenses, daily cash, budgets and vendors.',
                value: _financeModule,
                onChanged: (v) {
                  _financeModule = v;
                  changed();
                },
              ),
            ],
          ),
      ],
    );
  }
}
