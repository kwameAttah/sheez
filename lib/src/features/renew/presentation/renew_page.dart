import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../sms/presentation/paystack_checkout_page.dart';
import '../data/renew_repository.dart';

const double _kMaxContent = 520;

/// The public renewal page at `/renew/:token` — where the grace-period SMS
/// lands.
///
/// It is one screen with one button on purpose. The person opening it is a shop
/// owner who got a text saying their till is about to stop working; they are on
/// a phone, probably on mobile data, and every extra step is a shop that does
/// not renew. So: what is owed, what happens if they don't, pay.
///
/// No auth — the unguessable token is the gate (see `renewal-link.service.ts`).
/// The page never shows anything about the shop except its name and its bill.
class RenewPage extends ConsumerStatefulWidget {
  const RenewPage({super.key, required this.token, this.payRef});

  final String token;

  /// Paystack sends the payer back here with `?reference=` — we verify it on
  /// arrival so the page shows the renewal applied without anyone tapping again.
  final String? payRef;

  @override
  ConsumerState<RenewPage> createState() => _RenewPageState();
}

class _RenewPageState extends ConsumerState<RenewPage> {
  bool _busy = false;
  String? _pendingReference;
  String? _error;
  bool _verifiedOnArrival = false;

  @override
  void initState() {
    super.initState();
    // Returning from Paystack. Verify immediately: the webhook usually gets
    // there first, but a payer on a slow connection must still see "done".
    final ref0 = widget.payRef;
    if (ref0 != null && ref0.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _verify(ref0));
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _verify(String reference) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _verifiedOnArrival = true;
    });
    try {
      await ref.read(renewRepositoryProvider).verify(widget.token, reference);
      ref.invalidate(renewStatusProvider(widget.token));
      if (mounted) setState(() => _pendingReference = null);
      _snack('Payment received — thank you!');
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack("We couldn't confirm that payment yet. Try \"I've paid\" in a moment.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pay(RenewStatus status) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final init = await ref.read(renewRepositoryProvider).checkout(widget.token);
      if (!mounted) return;
      if (kIsWeb) {
        // Same tab: a popup blocker on a mid-range Android browser is the
        // difference between a renewal and a support call.
        final ok = await launchUrl(
          Uri.parse(init.authorizationUrl),
          webOnlyWindowName: '_self',
        );
        if (!mounted) return;
        setState(() {
          _busy = false;
          if (ok) {
            _pendingReference = init.reference;
          } else {
            _error = 'Could not open the payment page.';
          }
        });
        return;
      }
      final paid = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => PaystackCheckoutPage(
            authorizationUrl: init.authorizationUrl,
            callbackUrl: AppConfig.renewUrl(widget.token),
          ),
        ),
      );
      if (!mounted) return;
      if (paid == true) {
        await _verify(init.reference);
      } else {
        setState(() => _pendingReference = init.reference);
        _snack('Payment cancelled.');
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(renewStatusProvider(widget.token));
    return Scaffold(
      backgroundColor: AppColors.cream100,
      body: SafeArea(
        child: Column(
          children: [
            const _BrandBar(),
            Expanded(
              child: async.when(
                loading: () => const Center(
                  child: SizedBox(
                      width: 26,
                      height: 26,
                      child: CircularProgressIndicator(strokeWidth: 2.5)),
                ),
                error: (err, _) => _LinkProblem(
                  message: err is ApiException
                      ? err.message
                      : "We couldn't open this renewal link right now. Check "
                          'your connection and try again.',
                  onRetry: () => ref.invalidate(renewStatusProvider(widget.token)),
                ),
                data: (s) => _Body(
                  status: s,
                  busy: _busy,
                  error: _error,
                  pendingReference: _pendingReference,
                  verifiedOnArrival: _verifiedOnArrival,
                  onPay: () => _pay(s),
                  onVerify: () {
                    final r = _pendingReference;
                    if (r != null) _verify(r);
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BrandBar extends StatelessWidget {
  const _BrandBar();

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.cream50,
        border: Border(
            bottom: BorderSide(color: Colors.black.withValues(alpha: 0.05))),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _kMaxContent),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Image.asset('assets/go-foodbase-logo.png',
                    height: 28, fit: BoxFit.contain),
                TextButton(
                  onPressed: () => context.go('/login'),
                  child: const Text('Sign in',
                      style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.charcoal600)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({
    required this.status,
    required this.busy,
    required this.error,
    required this.pendingReference,
    required this.verifiedOnArrival,
    required this.onPay,
    required this.onVerify,
  });

  final RenewStatus status;
  final bool busy;
  final String? error;
  final String? pendingReference;
  final bool verifiedOnArrival;
  final VoidCallback onPay;
  final VoidCallback onVerify;

  String get _planWord => status.isTrial ? 'trial' : 'subscription';

  /// The one line that has to land. Three different situations, three different
  /// things a person needs to hear — collapsing them into one generic "renew
  /// now" would lose the only information that makes it urgent.
  ({String title, String body, Color tone}) get _headline {
    if (status.current) {
      return (
        title: "You're all set",
        body: status.expiresAt != null
            ? 'Your $_planWord runs to ${Formatters.date(status.expiresAt!)}. '
                'Nothing else to do.'
            : 'Your subscription is active. Nothing else to do.',
        tone: AppColors.success,
      );
    }
    if (status.blocked) {
      return (
        title: 'Access is paused',
        body: 'Your $_planWord ended'
            '${status.expiresAt != null ? ' on ${Formatters.date(status.expiresAt!)}' : ''}'
            ' and the app is paused. Renew below and it comes straight back on.',
        tone: AppColors.danger,
      );
    }
    final days = status.graceEndsAt?.difference(DateTime.now()).inDays;
    final whenPaused = status.graceEndsAt != null
        ? (days != null && days <= 0
            ? 'today'
            : 'on ${Formatters.date(status.graceEndsAt!)}')
        : 'soon';
    return (
      title: 'Your $_planWord has ended',
      body: 'Access will be paused $whenPaused. Renew now to keep the till, '
          'orders and reports running.',
      tone: days != null && days <= 1 ? AppColors.danger : AppColors.warning,
    );
  }

  @override
  Widget build(BuildContext context) {
    final h = _headline;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _kMaxContent),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(status.storeName,
                  style: AppTypography.display(size: 24)),
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: AppColors.cream50,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: h.tone.withValues(alpha: 0.35)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                            status.current
                                ? Icons.check_circle_rounded
                                : Icons.error_outline_rounded,
                            size: 20,
                            color: h.tone),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(h.title,
                              style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: h.tone)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(h.body,
                        style: const TextStyle(
                            fontSize: 14,
                            height: 1.45,
                            color: AppColors.charcoal700)),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              if (!status.current) ...[
                if (status.canPay)
                  _AmountCard(status: status)
                else
                  // No price on the line means the checkout would refuse. Say
                  // that plainly instead of opening a payment that 400s.
                  const _Notice(
                    icon: Icons.info_outline_rounded,
                    text: 'We need to confirm your renewal price before you can '
                        'pay online. Please contact goFoodBase support.',
                  ),
                const SizedBox(height: 16),
                if (error != null) ...[
                  _Notice(
                      icon: Icons.error_outline_rounded,
                      text: error!,
                      tone: AppColors.danger),
                  const SizedBox(height: 12),
                ],
                if (status.canPay)
                  FilledButton(
                    onPressed: busy ? null : onPay,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.brand600,
                      minimumSize: const Size(0, 52),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                      textStyle: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    child: busy
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(
                                strokeWidth: 2.4, color: Colors.white))
                        : Text('Pay ${_money(status)}'),
                  ),
                // Web opens Paystack in the same tab, so a payer who comes back
                // by the browser's Back button has no `?reference=`. This is
                // their way to settle it without paying twice.
                if (pendingReference != null && !verifiedOnArrival) ...[
                  const SizedBox(height: 10),
                  OutlinedButton(
                    onPressed: busy ? null : onVerify,
                    style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 46),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12))),
                    child: const Text("I've paid — check again"),
                  ),
                ],
                const SizedBox(height: 14),
                const Text(
                  'Paid securely by Paystack. Your access is restored as soon '
                  'as the payment goes through.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
                ),
              ] else
                FilledButton(
                  onPressed: () => context.go('/login'),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.brand600,
                    minimumSize: const Size(0, 50),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text('Open goFoodBase'),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static String _money(RenewStatus s) =>
      Formatters.money((s.amountCents ?? 0) / 100);
}

class _AmountCard extends StatelessWidget {
  const _AmountCard({required this.status});
  final RenewStatus status;

  @override
  Widget build(BuildContext context) {
    final months = status.termMonths;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        color: AppColors.cream50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.charcoal100),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Renewal',
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.charcoal500)),
                const SizedBox(height: 3),
                Text('$months month${months == 1 ? '' : 's'} of goFoodBase',
                    style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.charcoal900)),
              ],
            ),
          ),
          Text(Formatters.money((status.amountCents ?? 0) / 100),
              style: AppTypography.display(size: 22)),
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.text, this.tone});
  final IconData icon;
  final String text;
  final Color? tone;

  @override
  Widget build(BuildContext context) {
    final c = tone ?? AppColors.charcoal600;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: c),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text,
                style: TextStyle(fontSize: 13.5, height: 1.4, color: c)),
          ),
        ],
      ),
    );
  }
}

class _LinkProblem extends StatelessWidget {
  const _LinkProblem({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _kMaxContent),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.link_off_rounded,
                  size: 34, color: AppColors.charcoal400),
              const SizedBox(height: 12),
              Text(message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 14.5,
                      height: 1.45,
                      color: AppColors.charcoal700)),
              const SizedBox(height: 16),
              OutlinedButton(onPressed: onRetry, child: const Text('Try again')),
            ],
          ),
        ),
      ),
    );
  }
}
