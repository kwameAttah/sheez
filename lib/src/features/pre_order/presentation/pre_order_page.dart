import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../storefront/presentation/storefront_theme.dart';
import '../application/pre_order_providers.dart';
import '../data/pre_order_models.dart';
import 'month_availability_calendar.dart';
import 'pre_order_checkout_view.dart';
import 'pre_order_confirmation_view.dart';
import 'pre_order_menu_view.dart';
import 'pre_order_tracking_view.dart';

/// Entry point for the link-only pre-ordering customer page at `/p/:slug/:token`.
///
/// Owns the top-level view machine (calendar → menu → checkout → confirmation →
/// tracking) — a faithful port of the React `PrivateOrderPage.tsx`. No auth: the
/// store is the `:slug` and the unguessable `:token` in the URL. `?track=CODE`
/// deep-links straight to tracking; `?payref=REF` returns from a Paystack
/// redirect (verify, then open tracking).
class PreOrderPage extends ConsumerStatefulWidget {
  const PreOrderPage({
    super.key,
    required this.slug,
    required this.token,
    this.trackCode,
    this.payRef,
  });

  final String slug;
  final String token;

  /// `?track=CODE` deep-link → open directly in tracking.
  final String? trackCode;

  /// `?payref=REF` → returning from a Paystack redirect; verify + open tracking.
  final String? payRef;

  @override
  ConsumerState<PreOrderPage> createState() => _PreOrderPageState();
}

enum _View { calendar, menu, checkout, confirmation, tracking }

class _PreOrderPageState extends ConsumerState<PreOrderPage> {
  late final PreOrderCreds _creds;
  late _View _view;

  /// The visible calendar month, `YYYY-MM`.
  String _month = _currentUtcMonth();

  /// The chosen pre-order day, UTC `YYYY-MM-DD` (null until one is picked).
  String? _selectedDate;

  /// The just-placed order/batch (for the confirmation view) + payment state.
  /// Exactly one of these is set: [_confirmedOrder] for a single day,
  /// [_confirmedBatch] for a multi-day checkout.
  PreOrderResponse? _confirmedOrder;
  PreOrderBatchResponse? _confirmedBatch;
  bool _paymentPending = false;

  /// The code the tracking view opens with (deep link / Paystack return / a
  /// "Track this order" tap).
  String _trackingCode = '';

  bool _payRefHandled = false;

  @override
  void initState() {
    super.initState();
    _creds = PreOrderCreds(slug: widget.slug, token: widget.token);

    final track = widget.trackCode;
    if (track != null && track.isNotEmpty) {
      _trackingCode = track;
      _view = _View.tracking;
    } else {
      _view = _View.calendar;
    }

    final payRef = widget.payRef;
    if (payRef != null && payRef.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _handlePayRef(payRef),
      );
    }
  }

  /// Verify a Paystack redirect return, then open the order in tracking. The
  /// reference format is `ORD-{code}-{timestamp}` (the code is the 2nd segment).
  Future<void> _handlePayRef(String payRef) async {
    if (_payRefHandled) return;
    _payRefHandled = true;
    // Multi-day batch reference is `ORDB-{batchId}-{ts}`; single is `ORD-{code}-{ts}`.
    final isBatch = payRef.startsWith('ORDB-');
    var code = '';
    try {
      final verify = await ref
          .read(preOrderRepositoryProvider(_creds))
          .verifyPayment(payRef);
      if (isBatch) {
        final orders = verify.batch?.orders ?? const [];
        // Open the first order; its siblings show under it on the tracking page.
        code = orders.isNotEmpty ? orders.first.trackingCode : '';
      }
    } catch (_) {
      // The webhook reconciles it server-side; still open tracking.
    }
    if (!isBatch) {
      final parts = payRef.split('-');
      code = parts.length > 1 ? parts[1] : '';
    }
    if (!mounted) return;
    setState(() {
      _trackingCode = code;
      _view = _View.tracking;
    });
  }

  void _go(_View v) => setState(() => _view = v);

  /// Picking a day opens its menu; other days' baskets are kept — the cart is
  /// keyed by date, so a customer can order for several days in one checkout.
  void _selectDate(String date) {
    setState(() {
      _selectedDate = date;
      _view = _View.menu;
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(preOrderBrandPaletteProvider(_creds));
    final configAsync = ref.watch(preOrderConfigProvider(_creds));

    return BrandScope(
      palette: palette,
      child: Scaffold(
        backgroundColor: Sf.cream50,
        body: SafeArea(
          child: configAsync.when(
            loading: () => Center(
              child: CircularProgressIndicator(
                valueColor: AlwaysStoppedAnimation(palette.brand500),
              ),
            ),
            error: (_, __) => const _UnavailableScreen(),
            data: _body,
          ),
        ),
      ),
    );
  }

  Widget _body(PreOrderConfig config) {
    return Column(
      children: [
        _Header(
          config: config,
          showBack:
              _view == _View.menu ||
              _view == _View.checkout ||
              _view == _View.tracking,
          onBack: () =>
              _go(_view == _View.checkout ? _View.menu : _View.calendar),
          trackingActive: _view == _View.tracking,
          onToggleTrack: () =>
              _go(_view == _View.tracking ? _View.calendar : _View.tracking),
        ),
        Expanded(
          // Tenant background image shows through on the calendar landing only:
          // the menu/checkout/confirmation/tracking subviews all paint their own
          // opaque cream roots over the backdrop.
          child: SfBackdrop(
            imageUrl: config.store.storefrontBackgroundUrl,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              switchInCurve: Curves.easeOut,
              child: KeyedSubtree(
                key: ValueKey(_view),
                child: _current(config),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _current(PreOrderConfig config) {
    final symbol = config.store.currencySymbol;
    switch (_view) {
      case _View.calendar:
        return _calendarView();
      case _View.menu:
        final date = _selectedDate;
        if (date == null) return _calendarView();
        return PreOrderMenuView(
          creds: _creds,
          date: date,
          symbol: symbol,
          onViewCart: () => _go(_View.checkout),
          onChangeDate: () => _go(_View.calendar),
        );
      case _View.checkout:
        return PreOrderCheckoutView(
          creds: _creds,
          config: config,
          onBack: () => _go(_View.menu),
          onAddDay: () => _go(_View.calendar),
          onConfirmed: (order, batch, {required bool paymentPending}) {
            setState(() {
              _confirmedOrder = order;
              _confirmedBatch = batch;
              _paymentPending = paymentPending;
              _view = _View.confirmation;
            });
          },
        );
      case _View.confirmation:
        final batch = _confirmedBatch;
        if (batch != null) {
          return PreOrderBatchConfirmationView(
            batch: batch,
            symbol: symbol,
            paymentPending: _paymentPending,
            onTrack: (code) => setState(() {
              _trackingCode = code;
              _view = _View.tracking;
            }),
            onOrderAnother: () => setState(() {
              _confirmedBatch = null;
              _confirmedOrder = null;
              _view = _View.calendar;
            }),
          );
        }
        final order = _confirmedOrder;
        if (order == null) return _calendarView();
        return PreOrderConfirmationView(
          order: order,
          symbol: symbol,
          paymentPending: _paymentPending,
          onTrack: (code) => setState(() {
            _trackingCode = code;
            _view = _View.tracking;
          }),
          onOrderAnother: () => setState(() {
            _confirmedOrder = null;
            _confirmedBatch = null;
            _view = _View.calendar;
          }),
        );
      case _View.tracking:
        return PreOrderTrackingView(
          creds: _creds,
          initialCode: _trackingCode,
          symbol: symbol,
        );
    }
  }

  Widget _calendarView() => _CalendarView(
    creds: _creds,
    month: _month,
    selectedDate: _selectedDate,
    onSelectDate: _selectDate,
    onMonthChange: (m) => setState(() => _month = m),
    onCheckout: () => _go(_View.checkout),
  );
}

// ---------------------------------------------------------------------------
// Header
// ---------------------------------------------------------------------------

class _Header extends StatelessWidget {
  const _Header({
    required this.config,
    required this.showBack,
    required this.onBack,
    required this.trackingActive,
    required this.onToggleTrack,
  });

  final PreOrderConfig config;
  final bool showBack;
  final VoidCallback onBack;
  final bool trackingActive;
  final VoidCallback onToggleTrack;

  String get _monogram {
    final words = config.store.name
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return '?';
    if (words.length == 1) {
      final w = words.first;
      return (w.length >= 2 ? w.substring(0, 2) : w).toUpperCase();
    }
    return '${words[0][0]}${words[1][0]}'.toUpperCase();
  }

  Widget _monogramBox(BrandPalette brand) => Container(
    width: 38,
    height: 38,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      gradient: brand.gradient,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(_monogram, style: Sf.display(15, color: Colors.white)),
  );

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final logo = config.store.logo;
    return Container(
      decoration: const BoxDecoration(
        color: Sf.surface,
        border: Border(bottom: BorderSide(color: Sf.cream200)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: ConstrainedBox(
          // Match the menu's content cap so the header content shares the
          // same left/right edges as the banner, search, and grid below.
          constraints: const BoxConstraints(maxWidth: Sf.contentMaxWidth),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Row(
              children: [
                if (showBack) ...[
                  InkWell(
                    onTap: onBack,
                    borderRadius: BorderRadius.circular(10),
                    child: const Padding(
                      padding: EdgeInsets.all(4),
                      child: Icon(
                        Icons.arrow_back_rounded,
                        size: 22,
                        color: Sf.ink700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                if (logo != null && logo.isNotEmpty)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.network(
                      logo,
                      width: 38,
                      height: 38,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => _monogramBox(brand),
                    ),
                  )
                else
                  _monogramBox(brand),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        config.store.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Sf.display(16, height: 1.1),
                      ),
                      Text(
                        '${config.linkName} · Pre-orders',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Sf.body(11.5, color: Sf.ink400),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                _TrackToggle(
                  label: trackingActive ? 'Order food' : 'Track order',
                  onTap: onToggleTrack,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TrackToggle extends StatelessWidget {
  const _TrackToggle({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Sf.radiusInput),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Sf.radiusInput),
            border: Border.all(color: Sf.cream300),
          ),
          child: Text(
            label,
            style: Sf.body(12.5, weight: FontWeight.w700, color: Sf.ink700),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Calendar view
// ---------------------------------------------------------------------------

class _CalendarView extends ConsumerWidget {
  const _CalendarView({
    required this.creds,
    required this.month,
    required this.selectedDate,
    required this.onSelectDate,
    required this.onMonthChange,
    required this.onCheckout,
  });

  final PreOrderCreds creds;
  final String month;
  final String? selectedDate;
  final ValueChanged<String> onSelectDate;
  final ValueChanged<String> onMonthChange;
  final VoidCallback onCheckout;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(
      preOrderAvailabilityProvider((creds: creds, month: month)),
    );
    final cart = ref.watch(preOrderCartProvider);
    // No opaque root: the landing calendar sits directly on the page backdrop
    // (tenant background image via SfBackdrop, or the plain cream50 Scaffold).
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 28),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.event_note_rounded,
                      size: 18,
                      color: Sf.ink600,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        cart.isEmpty
                            ? 'Pick a day — you can order for several days at once'
                            : 'Pick another day, or continue to checkout',
                        style: Sf.body(14, color: Sf.ink600),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                MonthAvailabilityCalendar(
                  days: async.valueOrNull ?? const [],
                  month: month,
                  selected: _parseYmd(selectedDate),
                  badges: cart.badges,
                  onSelectDate: onSelectDate,
                  onMonthChange: onMonthChange,
                  isLoading: async.isLoading,
                ),
                if (!cart.isEmpty) ...[
                  const SizedBox(height: 16),
                  _CalendarCheckoutButton(
                    dayCount: cart.orderedDates.length,
                    itemCount: cart.totalItemCount,
                    onTap: onCheckout,
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// "Continue to checkout" shown under the calendar once the basket has items.
class _CalendarCheckoutButton extends StatelessWidget {
  const _CalendarCheckoutButton({
    required this.dayCount,
    required this.itemCount,
    required this.onTap,
  });

  final int dayCount;
  final int itemCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: brand.gradient,
            borderRadius: BorderRadius.circular(18),
            boxShadow: brand.ctaShadow,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  'Continue to checkout · $itemCount item${itemCount == 1 ? '' : 's'}'
                  '${dayCount > 1 ? ' · $dayCount days' : ''}',
                  style: Sf.body(
                    14.5,
                    weight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 6),
                const Icon(
                  Icons.chevron_right_rounded,
                  size: 22,
                  color: Colors.white,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Terminal "link unavailable" screen
// ---------------------------------------------------------------------------

class _UnavailableScreen extends StatelessWidget {
  const _UnavailableScreen();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.link_off_rounded, size: 46, color: Sf.ink400),
              const SizedBox(height: 14),
              Text(
                'This link is not available',
                textAlign: TextAlign.center,
                style: Sf.display(20),
              ),
              const SizedBox(height: 8),
              Text(
                'The ordering link you followed is invalid or has been switched '
                'off. Please contact the store for a new link.',
                textAlign: TextAlign.center,
                style: Sf.body(14, color: Sf.ink600, height: 1.5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// UTC date helpers
// ---------------------------------------------------------------------------

String _pad2(int n) => n.toString().padLeft(2, '0');

String _currentUtcMonth() {
  final now = DateTime.now().toUtc();
  return '${now.year}-${_pad2(now.month)}';
}

/// Parse a `YYYY-MM-DD` string into a UTC-fielded [DateTime] for the calendar's
/// selection comparison (which compares Y-M-D fields). Null-safe.
DateTime? _parseYmd(String? ymd) {
  if (ymd == null) return null;
  final parts = ymd.split('-');
  if (parts.length < 3) return null;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return null;
  return DateTime.utc(y, m, d);
}
