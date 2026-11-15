import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import 'qr_scan_station.dart';

/// The card serving station: shows that the reader is being listened to, and
/// answers every tap where staff are already looking.
///
/// A card reader is a keyboard: it types the card's number into whatever has
/// the focus and presses Enter. So "listening" here is the truth about the
/// field's focus, not decoration: rings ripple out from the card while a tap
/// will be heard, and when the focus has gone elsewhere (someone used the
/// search, say) the station says it has paused and one touch starts it again.
///
/// Each tap flashes the panel green (served) or red (not served), and the
/// answer is also said in words beside it, never by colour alone.
class CardTapStation extends StatefulWidget {
  const CardTapStation({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.last,
    required this.onCode,
    this.offReason,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ScanOutcome? last;
  final ValueChanged<String> onCode;

  /// Non-null when this day cannot be served: the station stays on screen,
  /// switched off, and says so.
  final String? offReason;

  @override
  State<CardTapStation> createState() => _CardTapStationState();
}

class _CardTapStationState extends State<CardTapStation> with TickerProviderStateMixin {
  late final _ripple = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));
  late final _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100), value: 1);
  bool _reduceMotion = false;

  bool get _off => widget.offReason != null;
  bool get _listening => !_off && widget.focusNode.hasFocus;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _sync();
  }

  @override
  void didUpdateWidget(CardTapStation old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      old.focusNode.removeListener(_sync);
      widget.focusNode.addListener(_sync);
    }
    if (widget.last != null && widget.last!.seq != old.last?.seq) _pulse.forward(from: 0);
    _sync();
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_sync);
    _ripple.dispose();
    _pulse.dispose();
    super.dispose();
  }

  /// The rings move only while a tap would be heard.
  void _sync() {
    if (!mounted) return;
    final run = _listening && !_reduceMotion;
    if (run && !_ripple.isAnimating) {
      _ripple.repeat();
    } else if (!run && _ripple.isAnimating) {
      _ripple.stop();
      _ripple.value = 0;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final last = widget.last;
    return Container(
      key: const Key('serve-card-station'),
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
          final result = last == null ? null : ScanResultCard(outcome: last);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _panel(size),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _status(),
                        if (wide && result != null) ...[const SizedBox(height: 8), result],
                        if (!_off) ...[
                          const SizedBox(height: 8),
                          TextField(
                            key: const Key('serve-scan'),
                            controller: widget.controller,
                            focusNode: widget.focusNode,
                            autofocus: true,
                            textInputAction: TextInputAction.done,
                            decoration: const InputDecoration(
                              hintText: 'Tap a card on the reader',
                              prefixIcon: Icon(Icons.credit_card_rounded),
                              isDense: true,
                            ),
                            onSubmitted: widget.onCode,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              if (!wide && result != null) ...[const SizedBox(height: 8), result],
            ],
          );
        },
      ),
    );
  }

  Widget _status() {
    final (Color dot, String title, String detail) = _off
        ? (AppColors.charcoal300, 'Card reader is off', widget.offReason!)
        : _listening
            ? (AppColors.success, 'Waiting for a card', 'Tap a card on the reader.')
            : (AppColors.warning, 'Reader paused', 'Touch the card picture to listen for cards again.');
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
        Text(detail, style: const TextStyle(color: AppColors.charcoal500)),
      ],
    );
  }

  Widget _panel(double size) {
    final last = widget.last;
    final resultColor = last == null
        ? Colors.white
        : last.ok
            ? const Color(0xFF4ADE80)
            : const Color(0xFFFF6B6B);
    final panel = SizedBox(
      width: size,
      height: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: AnimatedBuilder(
          animation: Listenable.merge([_ripple, _pulse]),
          builder: (context, _) {
            final pulsing = _pulse.isAnimating;
            final p = _pulse.value;
            return Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: AppColors.charcoal950),
                CustomPaint(
                  painter: _RipplePainter(
                    // Still rings (not none) when motion is reduced, so the
                    // panel still reads as "listening".
                    phase: _listening ? _ripple.value : null,
                    still: _listening && _reduceMotion,
                    pulse: pulsing ? p : null,
                    color: AppColors.brand300,
                    result: resultColor,
                  ),
                ),
                Center(
                  child: Icon(
                    Icons.credit_card_rounded,
                    size: size * 0.34,
                    color: Colors.white.withValues(alpha: _off ? 0.14 : (_listening ? 0.95 : 0.4)),
                  ),
                ),
                if (pulsing && last != null)
                  Center(
                    child: Opacity(
                      opacity: p < 0.7 ? 1 : ((1 - p) / 0.3).clamp(0.0, 1.0),
                      child: Transform.scale(
                        scale: Curves.elasticOut.transform((p / 0.5).clamp(0.0, 1.0)),
                        child: Container(
                          width: size * 0.5,
                          height: size * 0.5,
                          decoration: BoxDecoration(color: resultColor, shape: BoxShape.circle),
                          child: Icon(
                            last.ok ? Icons.check_rounded : Icons.close_rounded,
                            size: size * 0.36,
                            color: AppColors.charcoal950,
                          ),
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
    if (_off) return KeyedSubtree(key: const Key('serve-card-panel'), child: panel);
    return Semantics(
      button: true,
      label: 'Listen for cards',
      child: GestureDetector(
        key: const Key('serve-card-panel'),
        onTap: widget.focusNode.requestFocus,
        child: panel,
      ),
    );
  }
}

/// Rings rippling out from the card while the reader is listened to, and the
/// flash of colour a tap answers with.
class _RipplePainter extends CustomPainter {
  _RipplePainter({required this.phase, required this.still, required this.pulse, required this.color, required this.result});

  /// 0..1 through one ripple; null when not listening.
  final double? phase;
  final bool still;
  final double? pulse;
  final Color color;
  final Color result;

  @override
  void paint(Canvas canvas, Size size) {
    final p = pulse;
    if (p != null) {
      canvas.drawRect(Offset.zero & size, Paint()..color = result.withValues(alpha: 0.38 * (1 - p)));
    }
    final ph = phase;
    if (ph == null || p != null) return;
    final centre = size.center(Offset.zero);
    final from = size.width * 0.24;
    final to = size.width * 0.62;
    const rings = 3;
    for (var i = 0; i < rings; i++) {
      final t = still ? (i + 1) / (rings + 1) : (ph + i / rings) % 1.0;
      canvas.drawCircle(
        centre,
        from + (to - from) * t,
        Paint()
          ..color = color.withValues(alpha: 0.75 * math.pow(1 - t, 1.5))
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      );
    }
  }

  @override
  bool shouldRepaint(_RipplePainter old) =>
      old.phase != phase || old.still != still || old.pulse != pulse || old.result != result;
}
