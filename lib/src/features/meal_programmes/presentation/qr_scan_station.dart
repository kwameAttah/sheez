import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../../core/theme/app_colors.dart';
import 'check_in_pages.dart';

/// What the last scan or card tap came to. [seq] goes up on every scan, so the
/// same answer twice in a row ("already had this meal") still animates.
typedef ScanOutcome = ({String text, bool ok, int seq, String? memberId, String name, bool hasPhoto});

/// The QR serving station: a viewfinder that shows the scanner is live, and
/// answers every scan where staff are already looking.
///
/// Two ways in, and both end in the same [onCode] / [onCameraCode]:
///  * a handheld scanner types into the field and presses Enter;
///  * "Use camera" turns the viewfinder into the tablet's camera, which keeps
///    scanning one person after another until it is stopped.
///
/// The sweep line runs only while the camera is on: that is when something is
/// actually being scanned. Each scan, from either source, flashes the
/// viewfinder green (served) or red (not served) and the answer is also said
/// in words beside it, never by colour alone.
class QrScanStation extends StatefulWidget {
  const QrScanStation({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.last,
    required this.onCode,
    required this.onCameraCode,
    this.offReason,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ScanOutcome? last;

  /// A code typed by a handheld scanner (or by hand) into the field.
  final ValueChanged<String> onCode;

  /// A code the camera read.
  final ValueChanged<String> onCameraCode;

  /// Non-null when this day cannot be served: the station stays on screen,
  /// switched off, and says so.
  final String? offReason;

  @override
  State<QrScanStation> createState() => _QrScanStationState();
}

class _QrScanStationState extends State<QrScanStation> with TickerProviderStateMixin {
  late final _sweep = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500));
  late final _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100), value: 1);
  bool _cameraOn = false;

  // The camera reports the same code many times a second while it is in view.
  String? _camValue;
  DateTime? _camSeenAt;
  DateTime? _camFiredAt;

  bool get _off => widget.offReason != null;

  @override
  void didUpdateWidget(QrScanStation old) {
    super.didUpdateWidget(old);
    if (widget.last != null && widget.last!.seq != old.last?.seq) _pulse.forward(from: 0);
    if (_off && _cameraOn) _setCamera(false);
  }

  @override
  void dispose() {
    _sweep.dispose();
    _pulse.dispose();
    super.dispose();
  }

  void _setCamera(bool on) {
    setState(() => _cameraOn = on);
    if (on) {
      _sweep.repeat(reverse: true);
      // No on-screen keyboard over the list while the camera does the work.
      widget.focusNode.unfocus();
    } else {
      _sweep.stop();
      _sweep.value = 0;
      if (!_off) widget.focusNode.requestFocus();
    }
  }

  void _detected(BarcodeCapture capture) {
    final value = capture.barcodes.map((b) => b.rawValue).whereType<String>().firstOrNull;
    if (value == null || !mounted) return;
    final now = DateTime.now();
    final same = value == _camValue;
    final seen = _camSeenAt;
    _camValue = value;
    _camSeenAt = now;
    // A code still held in front of the camera is one scan, however long it
    // stays there. It counts again only after it has been out of view.
    if (same && seen != null && now.difference(seen) < const Duration(milliseconds: 2500)) return;
    // The next person: leave the last answer on screen long enough to read.
    final fired = _camFiredAt;
    if (fired != null && now.difference(fired) < const Duration(milliseconds: 1200)) return;
    _camFiredAt = now;
    widget.onCameraCode(value);
  }

  @override
  Widget build(BuildContext context) {
    final last = widget.last;
    return Container(
      key: const Key('serve-qr-station'),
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
          final field = _off
              ? null
              : TextField(
                  key: const Key('serve-scan'),
                  controller: widget.controller,
                  focusNode: widget.focusNode,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(
                    hintText: 'Scan a code',
                    prefixIcon: Icon(Icons.qr_code_scanner_rounded),
                    isDense: true,
                  ),
                  onSubmitted: widget.onCode,
                );
          final camera = _off
              ? null
              : FilledButton.tonalIcon(
                  key: const Key('serve-scan-camera'),
                  onPressed: () => _setCamera(!_cameraOn),
                  icon: Icon(_cameraOn ? Icons.videocam_off_outlined : Icons.photo_camera_outlined, size: 18),
                  label: Text(_cameraOn ? 'Stop camera' : 'Use camera'),
                );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _viewfinder(size),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _status(),
                        if (wide && result != null) ...[const SizedBox(height: 8), result],
                        if (field != null) ...[
                          const SizedBox(height: 8),
                          if (wide)
                            Row(children: [Expanded(child: field), const SizedBox(width: 8), camera!])
                          else ...[field, const SizedBox(height: 8), camera!],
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
        ? (AppColors.charcoal300, 'Scanning is off', widget.offReason!)
        : _cameraOn
            ? (AppColors.success, 'Camera on', 'Hold the code inside the square.')
            : (AppColors.brand500, 'Ready to scan', 'Scan a code with a scanner, or use the camera.');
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

  Widget _viewfinder(double size) {
    final last = widget.last;
    final resultColor = last == null
        ? Colors.white
        : last.ok
            ? const Color(0xFF4ADE80)
            : const Color(0xFFFF6B6B);
    return SizedBox(
      key: const Key('serve-scan-viewfinder'),
      width: size,
      height: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: AppColors.charcoal950),
            if (_cameraOn && !_off)
              MobileScanner(
                onDetect: _detected,
                errorBuilder: (_, __) => const Center(
                  child: Padding(
                    padding: EdgeInsets.all(10),
                    child: Text(
                      'The camera could not be opened. Allow camera access for this site.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                ),
              )
            else
              Center(
                child: Icon(Icons.qr_code_2_rounded, size: size * 0.5, color: Colors.white.withValues(alpha: _off ? 0.12 : 0.3)),
              ),
            AnimatedBuilder(
              animation: Listenable.merge([_sweep, _pulse]),
              builder: (context, _) {
                final pulsing = _pulse.isAnimating;
                final p = _pulse.value;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    CustomPaint(
                      painter: _FinderPainter(
                        sweep: _cameraOn && !_off ? _sweep.value : null,
                        pulse: pulsing ? p : null,
                        base: _off ? Colors.white24 : (_cameraOn ? AppColors.brand300 : Colors.white70),
                        result: resultColor,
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
          ],
        ),
      ),
    );
  }
}

/// The last answer, in words, with the person's photo when there is one.
class ScanResultCard extends StatelessWidget {
  const ScanResultCard({super.key, required this.outcome});
  final ScanOutcome outcome;

  @override
  Widget build(BuildContext context) {
    final l = outcome;
    final id = l.memberId;
    return Container(
      key: const Key('serve-scan-result'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: l.ok ? AppColors.sage100 : const Color(0xFFF8E3E3),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          if (id != null) ...[
            MemberAvatar(memberId: id, hasPhoto: l.hasPhoto, name: l.name, size: 44),
            const SizedBox(width: 10),
          ],
          Icon(
            l.ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
            color: l.ok ? AppColors.sage700 : AppColors.danger,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l.ok ? 'Served: ${l.text}' : l.text,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

/// Corner brackets, the sweep line while the camera scans, and the flash of
/// colour a scan answers with.
class _FinderPainter extends CustomPainter {
  _FinderPainter({required this.sweep, required this.pulse, required this.base, required this.result});

  /// 0..1 down the square while the camera is on; null when it is not.
  final double? sweep;

  /// 0..1 through the answer to a scan; null when none is playing.
  final double? pulse;
  final Color base;
  final Color result;

  @override
  void paint(Canvas canvas, Size size) {
    final p = pulse;
    if (p != null) {
      canvas.drawRect(Offset.zero & size, Paint()..color = result.withValues(alpha: 0.38 * (1 - p)));
    }
    // The brackets close in on the code as it is read, then relax.
    final inset = 12 + (p == null ? 0.0 : 7 * math.sin(math.pi * p));
    final r = Rect.fromLTWH(inset, inset, size.width - inset * 2, size.height - inset * 2);
    final arm = r.width * 0.2;
    final bracket = Paint()
      ..color = p == null ? base : Color.lerp(result, base, Curves.easeIn.transform(p))!
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (final (corner, dx, dy) in [
      (r.topLeft, 1.0, 1.0),
      (r.topRight, -1.0, 1.0),
      (r.bottomLeft, 1.0, -1.0),
      (r.bottomRight, -1.0, -1.0),
    ]) {
      canvas.drawPath(
        Path()
          ..moveTo(corner.dx + arm * dx, corner.dy)
          ..lineTo(corner.dx, corner.dy)
          ..lineTo(corner.dx, corner.dy + arm * dy),
        bracket,
      );
    }
    final s = sweep;
    if (s != null && p == null) {
      final y = r.top + r.height * Curves.easeInOut.transform(s);
      const glow = 22.0;
      canvas.drawRect(
        Rect.fromLTRB(r.left + 4, y - glow, r.right - 4, y + glow),
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [base.withValues(alpha: 0), base.withValues(alpha: 0.35), base.withValues(alpha: 0)],
          ).createShader(Rect.fromLTRB(r.left, y - glow, r.right, y + glow)),
      );
      canvas.drawLine(
        Offset(r.left + 4, y),
        Offset(r.right - 4, y),
        Paint()
          ..color = base
          ..strokeWidth = 2.5
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(_FinderPainter old) =>
      old.sweep != sweep || old.pulse != pulse || old.base != base || old.result != result;
}
