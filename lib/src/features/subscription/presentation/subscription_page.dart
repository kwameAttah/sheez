import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/subscription.dart';
import '../../sms/presentation/paystack_checkout_page.dart';
import '../data/subscription_repository.dart';

const _callbackUrl = 'https://gofoodbase.web.app/paystack/callback';

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

String _fmtDate(DateTime? d) =>
    d == null ? '—' : '${d.day} ${_months[d.month - 1]} ${d.year}';

String _money(double v, [String currency = 'GHS']) =>
    '$currency ${v.toStringAsFixed(2)}';

class SubscriptionPage extends ConsumerStatefulWidget {
  const SubscriptionPage({super.key});

  @override
  ConsumerState<SubscriptionPage> createState() => _SubscriptionPageState();
}

class _SubscriptionPageState extends ConsumerState<SubscriptionPage> {
  bool _busy = false;
  String? _pendingReference; // web: set after opening the checkout tab

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _startPayment(Future<PaystackInit> Function() initFn) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final init = await initFn();
      if (!mounted) return;
      if (kIsWeb) {
        final ok = await launchUrl(
          Uri.parse(init.authorizationUrl),
          webOnlyWindowName: '_blank',
        );
        if (!mounted) return;
        setState(() {
          _busy = false;
          if (ok) {
            _pendingReference = init.reference;
          } else {
            _snack('Could not open the Paystack checkout.');
          }
        });
        if (ok) {
          _snack('Complete the payment in the new tab, then tap "I\'ve paid".');
        }
        return;
      }
      final paid = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => PaystackCheckoutPage(
            authorizationUrl: init.authorizationUrl,
            callbackUrl: _callbackUrl,
          ),
        ),
      );
      if (!mounted) return;
      if (paid == true) {
        await ref.read(subscriptionRepositoryProvider).verify(init.reference);
        ref.invalidate(subscriptionSummaryProvider);
        _snack('Payment received — thank you!');
      } else {
        _snack('Payment cancelled.');
      }
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verifyPending() async {
    final ref0 = _pendingReference;
    if (ref0 == null || _busy) return;
    setState(() => _busy = true);
    try {
      final ok = await ref.read(subscriptionRepositoryProvider).verify(ref0);
      ref.invalidate(subscriptionSummaryProvider);
      _snack(ok ? 'Payment confirmed — thank you!' : 'Payment not completed yet.');
      if (ok && mounted) setState(() => _pendingReference = null);
    } on ApiException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final summary = ref.watch(subscriptionSummaryProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Subscription')),
      body: AsyncValueView<SubscriptionSummary>(
        value: summary,
        onRetry: () => ref.invalidate(subscriptionSummaryProvider),
        data: (s) => _content(s),
      ),
    );
  }

  Widget _content(SubscriptionSummary s) {
    final sub = s.subscription;
    final outstanding = s.outstandingInvoices;
    final activePlans = s.plans.where((p) => p.isActive).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
      children: [
        _statusCard(sub),
        if (_pendingReference != null) ...[
          const SizedBox(height: 12),
          AppCard(
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Finishing a payment? Confirm it once Paystack is done.',
                    style: TextStyle(fontSize: 13),
                  ),
                ),
                FilledButton(
                  onPressed: _busy ? null : _verifyPending,
                  child: const Text("I've paid"),
                ),
              ],
            ),
          ),
        ],
        if (outstanding.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text('Outstanding invoices', style: AppTypography.display(size: 18)),
          const SizedBox(height: 8),
          for (final inv in outstanding) _invoiceCard(inv),
        ],
        const SizedBox(height: 20),
        Text(
          sub.isTrial ? 'Choose a plan' : 'Renew or change plan',
          style: AppTypography.display(size: 18),
        ),
        const SizedBox(height: 8),
        if (activePlans.isEmpty)
          const AppCard(
            child: Text(
              'No plans are available right now. Please contact support.',
              style: TextStyle(color: AppColors.charcoal500),
            ),
          )
        else
          for (final p in activePlans) _planCard(p),
      ],
    );
  }

  Widget _statusCard(TenantSubscription sub) {
    final (tone, label) = switch (sub.status) {
      'active' => (StatusTone.success, 'Active'),
      'trial' => (StatusTone.info, 'Trial'),
      'suspended' => (StatusTone.danger, 'Suspended'),
      _ => (StatusTone.neutral, sub.status),
    };
    final pastDue = sub.subscriptionStatus == 'PAST_DUE' ||
        sub.subscriptionStatus == 'EXPIRED';

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              StatusChip(label, tone: tone),
              const SizedBox(width: 8),
              if (pastDue)
                const StatusChip('Payment due', tone: StatusTone.danger),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            sub.plan ?? 'No plan',
            style: AppTypography.display(size: 20),
          ),
          if (sub.billingCycle != null)
            Text(
              sub.billingCycle == 'ANNUAL' ? 'Billed annually' : 'Billed monthly',
              style: const TextStyle(
                  fontSize: 12, color: AppColors.charcoal500),
            ),
          const SizedBox(height: 12),
          if (sub.isTrial) ...[
            _row('Trial started', _fmtDate(sub.trialStart)),
            _row('Trial ends', _fmtDate(sub.trialEndsAt)),
          ] else ...[
            _row('Current period started', _fmtDate(sub.currentPeriodStart)),
            _row('Renews / ends', _fmtDate(sub.currentPeriodEnd)),
          ],
          if (sub.nextPaymentDate != null)
            _row('Next charge', _fmtDate(sub.nextPaymentDate)),
          if (sub.needsRenewal || sub.trialEndingSoon) ...[
            const SizedBox(height: 8),
            Text(
              sub.trialEndingSoon
                  ? 'Your trial is ending soon — pick a plan below to keep your account active.'
                  : 'Action needed — renew below to keep your account active.',
              style: const TextStyle(
                  fontSize: 12.5,
                  color: AppColors.danger,
                  fontWeight: FontWeight.w500),
            ),
          ],
        ],
      ),
    );
  }

  Widget _row(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: const TextStyle(
                  fontSize: 13, color: AppColors.charcoal500)),
          Text(value,
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _invoiceCard(TenantInvoice inv) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(inv.invoiceNumber,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                if (inv.isOverdue)
                  const StatusChip('Overdue', tone: StatusTone.danger),
              ],
            ),
            const SizedBox(height: 4),
            if (inv.planName != null)
              Text(inv.planName!,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500)),
            _row('Amount due', _money(inv.balance, inv.currency)),
            _row('Due', inv.dueDate.isEmpty ? '—' : inv.dueDate),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _busy
                    ? null
                    : () => _startPayment(
                          () => ref
                              .read(subscriptionRepositoryProvider)
                              .payInvoice(
                                invoiceId: inv.id,
                                callbackUrl: _callbackUrl,
                              ),
                        ),
                child: Text('Pay ${_money(inv.balance, inv.currency)}'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _planCard(SubPlanOption p) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Row(
              children: [
                if (p.priceMonthly != null && p.priceMonthly! > 0)
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => _subscribe(p.id, 'MONTHLY'),
                      child: Text('${_money(p.priceMonthly!)} / mo'),
                    ),
                  ),
                if (p.priceMonthly != null &&
                    p.priceMonthly! > 0 &&
                    p.priceAnnual != null &&
                    p.priceAnnual! > 0)
                  const SizedBox(width: 12),
                if (p.priceAnnual != null && p.priceAnnual! > 0)
                  Expanded(
                    child: FilledButton(
                      onPressed: _busy
                          ? null
                          : () => _subscribe(p.id, 'ANNUAL'),
                      child: Text('${_money(p.priceAnnual!)} / yr'),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _subscribe(String planId, String cycle) {
    _startPayment(
      () => ref.read(subscriptionRepositoryProvider).startCheckout(
            planId: planId,
            billingCycle: cycle,
            callbackUrl: _callbackUrl,
          ),
    );
  }
}
