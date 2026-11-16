import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/app_colors.dart';
import '../data/meal_serving.dart';
import 'qr_scan_station.dart';

/// The terminal serving station: a live monitor of who the fingerprint or face
/// terminal has checked in.
///
/// Under this method nobody is served from the tablet in the normal run: the
/// terminal at the door tells the server, and this screen only has to show it.
/// So the station refreshes the list by itself every few seconds, shows the
/// count, and announces each new arrival with the same green flash the QR and
/// card stations answer with. The name list underneath is still how someone
/// the terminal did not recognise gets their meal.
///
/// "Live" is the truth about the last refresh: when one fails the station says
/// it is not updating, so a quiet screen is never mistaken for a quiet queue.
class TerminalMonitorStation extends StatefulWidget {
  const TerminalMonitorStation({
    super.key,
    required this.register,
    required this.failed,
    required this.onRefresh,
    this.offReason,
    this.every = const Duration(seconds: 8),
    this.source = 'the terminal',
  });

  /// What records the meals this station watches, as it reads in a sentence:
  /// "the terminal", or "the scanner app" for the BIO_SCANNER method.
  final String source;

  final ServeRegister register;

  /// The last refresh did not get through.
  final bool failed;
  final VoidCallback onRefresh;

  /// Non-null when this day cannot be served: the station stays on screen,
  /// switched off, and does not refresh.
  final String? offReason;
  final Duration every;

  @override
  State<TerminalMonitorStation> createState() => _TerminalMonitorStationState();
}

class _TerminalMonitorStationState extends State<TerminalMonitorStation> with TickerProviderStateMixin {
  late final _beat = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400));
  late final _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100), value: 1);
  Timer? _timer;
  bool _reduceMotion = false;
  // Set in initState, not lazily: a lazy read would first happen after the
  // list had already changed, and the first arrival would go unannounced.
  Set<String> _served = const {};
  DateTime _updatedAt = DateTime.now();
  ScanOutcome? _arrival;
  int _seq = 0;

  bool get _off => widget.offReason != null;
  bool get _live => !_off && !widget.failed;

  static Set<String> _servedIds(ServeRegister r) => {
        for (final row in r.rows)
          if (row.isServed) row.memberId,
      };

  @override
  void initState() {
    super.initState();
    _served = _servedIds(widget.register);
    _schedule();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _syncBeat();
  }

  @override
  void didUpdateWidget(TerminalMonitorStation old) {
    super.didUpdateWidget(old);
    if ((old.offReason == null) != (widget.offReason == null) || old.every != widget.every) _schedule();
    if (!identical(old.register, widget.register)) {
      _updatedAt = DateTime.now();
      final now = _servedIds(widget.register);
      // Another day or meal was picked: start again, announce nobody.
      final sameList = old.register.date == widget.register.date && old.register.slotId == widget.register.slotId;
      if (sameList) {
        final fresh = widget.register.rows.where((r) => r.isServed && !_served.contains(r.memberId)).toList()
          ..sort((a, b) => (b.servedAt ?? DateTime(0)).compareTo(a.servedAt ?? DateTime(0)));
        if (fresh.isNotEmpty) {
          final r = fresh.first;
          final by = (r.servedBy ?? '').isEmpty ? '' : ' · ${r.servedBy}';
          final more = fresh.length > 1 ? ' (and ${fresh.length - 1} more)' : '';
          _arrival = (
            text: '${r.name} · ${r.group}$by$more',
            ok: true,
            seq: ++_seq,
            memberId: r.memberId,
            name: r.name,
            hasPhoto: r.hasPhoto,
          );
          _pulse.forward(from: 0);
        }
      } else {
        _arrival = null;
      }
      _served = now;
    }
    _syncBeat();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _beat.dispose();
    _pulse.dispose();
    super.dispose();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = _off ? null : Timer.periodic(widget.every, (_) => widget.onRefresh());
  }

  /// The ring beats only while the list is really being kept up to date.
  void _syncBeat() {
    final run = _live && !_reduceMotion;
    if (run && !_beat.isAnimating) {
      _beat.repeat();
    } else if (!run && _beat.isAnimating) {
      _beat.stop();
      _beat.value = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final arrival = _arrival;
    final rows = widget.register.rows;
    final served = rows.where((r) => r.isServed).toList()
      ..sort((a, b) => (b.servedAt ?? DateTime(0)).compareTo(a.servedAt ?? DateTime(0)));
    return Container(
      key: const Key('serve-terminal-station'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.cream300),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 520;
          final size = wide ? 168.0 : 112.0;
          final result = arrival == null ? null : ScanResultCard(outcome: arrival);
          final recent = served.isEmpty
              ? null
              : Wrap(
                  key: const Key('serve-terminal-recent'),
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final r in served.take(wide ? 4 : 3))
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(color: AppColors.sage50, borderRadius: BorderRadius.circular(999)),
                        child: Text(
                          r.servedAt == null ? r.name : '${r.name} · ${DateFormat('HH:mm').format(r.servedAt!)}',
                          style: const TextStyle(fontSize: 13, color: AppColors.sage700, fontWeight: FontWeight.w600),
                        ),
                      ),
                  ],
                );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _panel(size, served.length, rows.length),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _status(),
                        if (wide && result != null) ...[const SizedBox(height: 8), result],
                        if (wide && recent != null) ...[const SizedBox(height: 8), recent],
                      ],
                    ),
                  ),
                ],
              ),
              if (!wide && result != null) ...[const SizedBox(height: 8), result],
              if (!wide && recent != null) ...[const SizedBox(height: 8), recent],
            ],
          );
        },
      ),
    );
  }

  Widget _status() {
    final at = DateFormat('HH:mm:ss').format(_updatedAt);
    final (Color dot, String title, String detail) = _off
        ? (AppColors.charcoal300, widget.source == 'the terminal' ? 'Terminal check-in is off' : 'Scanner app check-in is off', widget.offReason!)
        : widget.failed
            ? (
                AppColors.warning,
                'Not updating',
                'The list could not be refreshed, so it may be behind ${widget.source}. Last updated $at. Trying again by itself.',
              )
            : (
                AppColors.success,
                'Live from ${widget.source}',
                'People check in at ${widget.source} and appear here by themselves. Updated $at. '
                    'You can still serve someone by name below.',
              );
    return Column(
      key: const Key('serve-scan-status'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(width: 10, height: 10, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
            const SizedBox(width: 8),
            Expanded(child: Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
          ],
        ),
        const SizedBox(height: 2),
        Text(detail, key: const Key('serve-terminal-note'), style: const TextStyle(color: AppColors.charcoal500)),
      ],
    );
  }

  /// The count, large, with a ring that beats while the list is live.
  Widget _panel(double size, int served, int total) {
    const green = Color(0xFF4ADE80);
    return SizedBox(
      key: const Key('serve-terminal-panel'),
      width: size,
      height: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: AnimatedBuilder(
          animation: Listenable.merge([_beat, _pulse]),
          builder: (context, _) {
            final pulsing = _pulse.isAnimating;
            final p = _pulse.value;
            return Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: AppColors.charcoal950),
                CustomPaint(
                  painter: _BeatPainter(
                    phase: _live ? _beat.value : null,
                    still: _reduceMotion,
                    pulse: pulsing ? p : null,
                    color: green,
                  ),
                ),
                Center(
                  child: Opacity(
                    opacity: _off ? 0.35 : (widget.failed ? 0.6 : 1),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.fingerprint_rounded, size: size * 0.2, color: Colors.white70),
                        Text(
                          '$served',
                          key: const Key('serve-terminal-count'),
                          style: TextStyle(fontSize: size * 0.3, height: 1.1, fontWeight: FontWeight.w800, color: Colors.white),
                        ),
                        Text('of $total', style: TextStyle(fontSize: size * 0.1, color: Colors.white70)),
                      ],
                    ),
                  ),
                ),
                if (pulsing)
                  Center(
                    child: Opacity(
                      opacity: p < 0.7 ? 1 : ((1 - p) / 0.3).clamp(0.0, 1.0),
                      child: Transform.scale(
                        scale: Curves.elasticOut.transform((p / 0.5).clamp(0.0, 1.0)),
                        child: Container(
                          width: size * 0.5,
                          height: size * 0.5,
                          decoration: const BoxDecoration(color: green, shape: BoxShape.circle),
                          child: Icon(Icons.check_rounded, size: size * 0.36, color: AppColors.charcoal950),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// A ring that beats out from the centre while the list is live, and the green
/// flash a new arrival is announced with.
class _BeatPainter extends CustomPainter {
  _BeatPainter({required this.phase, required this.still, required this.pulse, required this.color});

  /// 0..1 through one beat; null when the list is not live.
  final double? phase;
  final bool still;
  final double? pulse;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = pulse;
    if (p != null) {
      canvas.drawRect(Offset.zero & size, Paint()..color = color.withValues(alpha: 0.38 * (1 - p)));
    }
    final ph = phase;
    if (ph == null || p != null) return;
    final t = still ? 0.45 : Curves.easeOut.transform(ph);
    canvas.drawCircle(
      size.center(Offset.zero),
      size.width * (0.34 + 0.3 * t),
      Paint()
        ..color = color.withValues(alpha: 0.7 * math.pow(1 - t, 1.3))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
  }

  @override
  bool shouldRepaint(_BeatPainter old) => old.phase != phase || old.still != still || old.pulse != pulse;
}
