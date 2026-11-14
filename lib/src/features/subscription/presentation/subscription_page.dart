import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../../../models/subscription.dart';
import '../../auth/application/auth_controller.dart';
import '../../sms/presentation/paystack_checkout_page.dart';
import '../data/subscription_repository.dart';
import '../../settings/presentation/settings_shell.dart';

/// Paystack sends the customer back here after checkout. On web the page also
/// carries the "I've paid" fallback, so landing back on it is all that's needed.
final _callbackUrl = '${AppConfig.publicSiteBaseUrl}/settings/subscription';

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

String _fmtDate(DateTime? d) =>
    d == null ? '—' : '${d.day} ${_months[d.month - 1]} ${d.year}';

String _money(double v, [String currency = 'GHS']) =>
    '$currency ${v.toStringAsFixed(2)}';

/// The tenant-facing subscription page: status + dates, the configured
/// warning/grace state, and "extend by paying" through the central Paystack
/// gateway. Dates, prices and enforcement are managed by platform staff in
/// Admin → System → Subscription; this page is read-and-pay-only.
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

  /// The email Paystack requires: the signed-in user's, or one typed into a
  /// small prompt when the account has none on file.
  Future<String?> _resolveEmail() async {
    final onFile =
        ref.read(authControllerProvider).valueOrNull?.user?.email ?? '';
    if (onFile.trim().isNotEmpty) return onFile.trim();

    final controller = TextEditingController();
    final email = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Email for the receipt'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.emailAddress,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'you@example.com'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (email == null || email.isEmpty || !email.contains('@')) return null;
    return email;
  }

  Future<void> _pay() async {
    if (_busy) return;
    final email = await _resolveEmail();
    if (email == null) return;
    setState(() => _busy = true);
    try {
      final init = await ref.read(subscriptionRepositoryProvider).startCheckout(
            email: email,
            callbackUrl: _callbackUrl,
          );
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
      await ref.read(subscriptionRepositoryProvider).verify(ref0);
      ref.invalidate(subscriptionSummaryProvider);
      if (mounted) setState(() => _pendingReference = null);
      _snack('Payment confirmed — thank you!');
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
      appBar: settingsAppBar('Subscription'),
      body: AsyncValueView<SubscriptionSummary>(
        value: summary,
        onRetry: () => ref.invalidate(subscriptionSummaryProvider),
        data: (s) => _content(s),
      ),
    );
  }

  Widget _content(SubscriptionSummary s) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
      children: [
        if (s.needsAttention) ...[
          _attentionBanner(s),
          const SizedBox(height: 12),
        ],
        _statusCard(s),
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
        const SizedBox(height: 20),
        Text(
          s.isTrial ? 'Activate your subscription' : 'Extend your subscription',
          style: AppTypography.display(size: 18),
        ),
        const SizedBox(height: 8),
        _paySection(s),
        if (s.payments.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text('Payment history', style: AppTypography.display(size: 18)),
          const SizedBox(height: 8),
          for (final p in s.payments) _paymentCard(p),
        ],
      ],
    );
  }

  Widget _attentionBanner(SubscriptionSummary s) {
    final danger = s.inGrace || s.blocked;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: danger ? const Color(0xFFF8E3E3) : const Color(0xFFFDF3E0),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            danger ? Icons.error_outline_rounded : Icons.schedule_rounded,
            size: 20,
            color: danger ? AppColors.danger : AppColors.brand600,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.bannerMessage,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.charcoal700,
                  ),
                ),
                if (s.inGrace && s.graceEndsAt != null)
                  Text(
                    'Access pauses on ${_fmtDate(s.graceEndsAt)} unless renewed.',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal500),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusCard(SubscriptionSummary s) {
    final (tone, label) = s.blocked
        ? (StatusTone.danger, 'Paused')
        : s.onExtension && s.inGrace
            ? (StatusTone.danger, 'Payment outstanding')
            : s.inGrace
            ? (StatusTone.danger, 'Expired — grace period')
            : s.warningActive
                ? (StatusTone.brand, s.isTrial ? 'Trial ending' : 'Renewal due')
                : switch (s.status) {
                    'ACTIVE' => (StatusTone.success, 'Active'),
                    'TRIAL' => (StatusTone.info, 'Trial'),
                    'SUSPENDED' => (StatusTone.danger, 'Suspended'),
                    _ => (StatusTone.neutral, s.status),
                  };

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              StatusChip(label, tone: tone),
              const SizedBox(width: 8),
              if (s.testMode)
                const StatusChip('TEST MODE', tone: StatusTone.brand),
            ],
          ),
          if (s.perBranch && s.branchName != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                const Icon(Icons.storefront_outlined,
                    size: 15, color: AppColors.charcoal500),
                const SizedBox(width: 6),
                Text(
                  'Branch: ${s.branchName}',
                  style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.charcoal600),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Text(
            s.planName ?? (s.isTrial ? 'Free trial' : 'Subscription'),
            style: AppTypography.display(size: 20),
          ),
          if (!s.isTrial)
            Text(
              s.billingCycle == 'ANNUAL' ? 'Billed annually' : 'Billed monthly',
              style: const TextStyle(
                  fontSize: 12, color: AppColors.charcoal500),
            ),
          const SizedBox(height: 12),
          if (s.isTrial)
            _row('Trial ends', _fmtDate(s.trialEndsAt ?? s.expiresAt))
          else ...[
            _row('Current period started', _fmtDate(s.currentPeriodStart)),
            _row('Renews / ends', _fmtDate(s.currentPeriodEnd ?? s.expiresAt)),
          ],
          if (s.daysLeft != null)
            _row(
              s.daysLeft! >= 0 ? 'Days left' : 'Expired',
              s.daysLeft! >= 0
                  ? '${s.daysLeft}'
                  : '${-s.daysLeft!} day${s.daysLeft == -1 ? '' : 's'} ago',
            ),
          // An extension on credit: access continues, but it is not paid for.
          if (s.onExtension) ...[
            const Divider(height: 20),
            _row('Extended until', _fmtDate(s.graceEndsAt ?? s.extension!.until)),
            if (s.owing != null) ...[
              _row('Unpaid since', _fmtDate(s.owing!.since)),
              _row(
                'Amount due',
                s.owing!.amount != null
                    ? '${_money(s.owing!.amount!)} '
                        '(${s.owing!.months} month${s.owing!.months == 1 ? '' : 's'})'
                    : '${s.owing!.months} month${s.owing!.months == 1 ? '' : 's'}',
              ),
            ],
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

  Widget _paySection(SubscriptionSummary s) {
    if (!s.canPay) {
      return const AppCard(
        child: Text(
          'Renewal prices haven\'t been set for this store yet — '
          'please contact support to renew.',
          style: TextStyle(color: AppColors.charcoal500),
        ),
      );
    }
    // On an extension that already owes, pay what clears it — the server
    // charges exactly this (`renewMonths`); otherwise the minimum term.
    final owes = s.onExtension && s.owing != null;
    final verb = owes ? 'Pay' : (s.isTrial ? 'Subscribe' : 'Extend');
    final term = '${s.renewMonths} month${s.renewMonths == 1 ? '' : 's'}';
    final price = s.renewPrice ?? s.minTermPrice ?? s.monthlyPrice;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            owes
                ? 'This pays for your subscription from '
                    '${_fmtDate(s.owing!.since)}, the time you have used since '
                    'it ended, and clears the outstanding payment. Payments go '
                    'through GoFoodBase\'s secure Paystack checkout.'
                : 'Payments go through GoFoodBase\'s secure Paystack checkout and '
                    'extend your access immediately.',
            style: const TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _busy ? null : _pay,
              child: Text(
                price != null
                    ? '$verb $term — ${_money(price)}'
                    : '$verb $term',
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _paymentCard(SubscriptionPayment p) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AppCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.description,
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${_fmtDate(p.paidAt)} · covers until ${_fmtDate(p.periodEnd)}',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.charcoal500),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  _money(p.amount, p.currency),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                if (p.isTest)
                  const Text(
                    'TEST',
                    style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.brand600),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
