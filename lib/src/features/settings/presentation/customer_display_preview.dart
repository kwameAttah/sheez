import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../pos/application/customer_display_snapshot.dart';
import '../../pos/presentation/customer_display_view.dart';

/// Interactive mock of the dual-screen POS terminal. The device "screen" can be
/// rotated (drag horizontally, or tap the flip button) to reveal the front
/// (cashier) face and the back (customer-facing) face — the latter rendering the
/// real [CustomerDisplayView] with sample data, so merchants see exactly what
/// the second screen will look like. Pure Flutter; works on every platform
/// (including web, where the live feature itself doesn't run).
class CustomerDisplayPreview extends StatefulWidget {
  const CustomerDisplayPreview({
    super.key,
    required this.storeName,
    required this.currencySymbol,
    this.logo,
  });

  final String storeName;
  final String? logo;
  final String currencySymbol;

  @override
  State<CustomerDisplayPreview> createState() => _CustomerDisplayPreviewState();
}

class _CustomerDisplayPreviewState extends State<CustomerDisplayPreview>
    with SingleTickerProviderStateMixin {
  static const _screenW = 300.0;
  static const _screenH = 188.0;

  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 450),
  );
  Animation<double>? _snap;

  /// Current Y-rotation in radians. 0 = cashier face, π = customer face.
  double _angle = 0;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  bool get _showingBack {
    final a = _angle % (2 * math.pi);
    final n = a < 0 ? a + 2 * math.pi : a;
    return n > math.pi / 2 && n < 3 * math.pi / 2;
  }

  void _animateTo(double target) {
    _snap = Tween<double>(begin: _angle, end: target).animate(
      CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic),
    )..addListener(() => setState(() => _angle = _snap!.value));
    _ctrl
      ..reset()
      ..forward();
  }

  void _flip() {
    // Snap to the nearer of the two faces' canonical angles, then to the other.
    final base = _showingBack ? 0.0 : math.pi;
    _animateTo(base);
  }

  void _onPanEnd(DragEndDetails details) {
    // Snap to whichever face is currently showing (nearest multiple of π).
    final target = (_angle / math.pi).round() * math.pi.toDouble();
    _animateTo(target);
  }

  CustomerDisplaySnapshot get _sample => CustomerDisplaySnapshot(
        storeName: widget.storeName.isEmpty ? 'goFoodBase' : widget.storeName,
        logo: widget.logo,
        currencySymbol:
            widget.currencySymbol.isEmpty ? '₵' : widget.currencySymbol,
        subtotal: 51,
        lines: const [
          CustomerDisplayLine(name: 'Jollof Rice', quantity: 1, lineTotal: 12),
          CustomerDisplayLine(
              name: 'Grilled Chicken', quantity: 2, lineTotal: 30),
          CustomerDisplayLine(
              name: 'Bottled Water', quantity: 3, lineTotal: 9),
        ],
      );

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        GestureDetector(
          onHorizontalDragUpdate: (d) {
            if (_ctrl.isAnimating) _ctrl.stop();
            setState(() => _angle += d.delta.dx * 0.012);
          },
          onHorizontalDragEnd: _onPanEnd,
          child: Center(
            child: Transform(
              alignment: Alignment.center,
              transform: Matrix4.identity()
                ..setEntry(3, 2, 0.0015) // perspective
                ..rotateY(_angle),
              child: _deviceFrame(
                _showingBack
                    // Counter-rotate the back face so it isn't mirrored.
                    ? Transform(
                        alignment: Alignment.center,
                        transform: Matrix4.identity()..rotateY(math.pi),
                        child: _customerFace(),
                      )
                    : _cashierFace(),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.swipe_rounded,
                size: 16, color: AppColors.charcoal400),
            const SizedBox(width: 6),
            Text(
              _showingBack ? 'Customer screen' : 'Cashier screen',
              style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.charcoal600),
            ),
            const SizedBox(width: 10),
            TextButton.icon(
              onPressed: _flip,
              icon: const Icon(Icons.flip_camera_android_rounded, size: 18),
              label: const Text('Flip'),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.brand700,
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
            ),
          ],
        ),
        const Text(
          'Drag to rotate the terminal',
          style: TextStyle(fontSize: 11, color: AppColors.charcoal400),
        ),
      ],
    );
  }

  /// Dark device bezel wrapping a screen-sized child.
  Widget _deviceFrame(Widget screen) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.charcoal950,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.25),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: _screenW,
              height: _screenH,
              child: screen,
            ),
          ),
          const SizedBox(height: 8),
          // Stand neck hint.
          Container(
            width: 46,
            height: 5,
            decoration: BoxDecoration(
              color: AppColors.charcoal700,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
        ],
      ),
    );
  }

  Widget _customerFace() => CustomerDisplayView(snapshot: _sample, compact: true);

  /// Lightweight, stylized cashier (POS) screen — enough to read as "the front".
  Widget _cashierFace() {
    Widget tile(String label) => Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.cream100,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.cream300),
          ),
          child: Text(label,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w600,
                  color: AppColors.charcoal700)),
        );

    return ColoredBox(
      color: AppColors.cream50,
      child: Row(
        children: [
          // Product grid.
          Expanded(
            flex: 3,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: GridView.count(
                physics: const NeverScrollableScrollPhysics(),
                crossAxisCount: 3,
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
                childAspectRatio: 1.3,
                children: const [
                  'Jollof\nRice',
                  'Grilled\nChicken',
                  'Water',
                  'Kelewele',
                  'Salad',
                  'Soda',
                ].map(tile).toList(),
              ),
            ),
          ),
          // Cart strip.
          Container(
            width: 96,
            color: Colors.white,
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Order',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: AppColors.charcoal900)),
                const SizedBox(height: 6),
                _cartRow('Jollof Rice', '1'),
                _cartRow('Chicken', '2'),
                _cartRow('Water', '3'),
                const Spacer(),
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(vertical: 7, horizontal: 8),
                  decoration: BoxDecoration(
                    color: AppColors.brand500,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text(
                    Formatters.money(51,
                        symbol: widget.currencySymbol.isEmpty
                            ? '₵'
                            : widget.currencySymbol),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: Colors.white),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _cartRow(String name, String qty) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 9.5, color: AppColors.charcoal700)),
            ),
            Text('×$qty',
                style: const TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.charcoal900)),
          ],
        ),
      );
}
