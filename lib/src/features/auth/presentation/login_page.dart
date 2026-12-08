import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/app_theme.dart';
import '../application/auth_controller.dart';

// The Sheez logo's own colours. The login page is built from the logo — its
// yellow dome under a green arc — so it uses these, not the app-wide palette.
const _leaf = Color(0xFF2E7D4A); // logo green, deepened so white text reads on it
const _leafDeep = Color(0xFF17402A);
const _leafLogo = Color(0xFF48A060);
const _sun = Color(0xFFF0C850);
const _mint = Color(0xFFEEF6EF); // page
const _field = Color(0xFFF3F8F4); // input fill
const _ink = Color(0xFF1F2A24);
const _inkSoft = Color(0xFF5B6B61);

/// Below this width the sheet goes edge-to-edge-ish and sits near the top, so
/// the on-screen keyboard can't cover the fields.
const _narrowBreakpoint = 600.0;

class LoginPage extends ConsumerStatefulWidget {
  const LoginPage({super.key});

  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage> {
  final _formKey = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _scroll = ScrollController();
  final _emailFocus = FocusNode();
  final _passwordFocus = FocusNode();
  bool _obscure = true;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // The browser's on-screen keyboard isn't reported to Flutter on web, so the
    // form won't move on its own. The keyboard only covers the bottom, so on
    // focus we scroll the field near the top of the page where it stays visible.
    _emailFocus.addListener(_scrollFocusedIntoView);
    _passwordFocus.addListener(_scrollFocusedIntoView);
  }

  void _scrollFocusedIntoView() {
    final node = _emailFocus.hasFocus
        ? _emailFocus
        : (_passwordFocus.hasFocus ? _passwordFocus : null);
    if (node == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = node.context;
      if (ctx != null && ctx.mounted) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.1, // near the top, clear of the keyboard
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _scroll.dispose();
    _emailFocus.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await ref
          .read(authControllerProvider.notifier)
          .login(_email.text, _password.text);
      // Router redirect handles navigation on success.
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = 'Could not sign in. Please try again.');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final narrow = size.width < _narrowBreakpoint;
    final still = MediaQuery.disableAnimationsOf(context);

    final sheet = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: _sheet(narrow),
    );

    return Scaffold(
      backgroundColor: _mint,
      body: Stack(
        children: [
          // The one page-load moment: the sun rises behind the form.
          Positioned.fill(
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: still ? 1 : 0, end: 1),
              duration: const Duration(milliseconds: 900),
              curve: Curves.easeOutCubic,
              builder: (_, rise, __) =>
                  CustomPaint(painter: _SunriseBackdrop(rise: rise)),
            ),
          ),
          SafeArea(
            child: narrow
                ? SingleChildScrollView(
                    controller: _scroll,
                    // Generous bottom room so a focused field can scroll up
                    // clear of the on-screen keyboard (which Flutter web
                    // can't measure).
                    padding: EdgeInsets.fromLTRB(
                        16, 28, 16, size.height * 0.5),
                    child: Center(child: sheet),
                  )
                : Center(
                    child: SingleChildScrollView(
                      controller: _scroll,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 24, vertical: 48),
                      child: sheet,
                    ),
                  ),
          ),
          if (!narrow)
            Positioned(
              right: 20,
              bottom: 14,
              child: Text(
                'v${AppConfig.appVersion}',
                style: TextStyle(
                  color: _leafDeep.withValues(alpha: 0.55),
                  fontSize: 12,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// The white form sheet: logo, heading, fields, actions.
  Widget _sheet(bool narrow) {
    final pad = narrow ? 24.0 : 36.0;
    return Container(
      padding: EdgeInsets.fromLTRB(pad, narrow ? 28 : 36, pad, narrow ? 20 : 24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(28),
        boxShadow: [
          BoxShadow(
            color: _leafDeep.withValues(alpha: 0.14),
            blurRadius: 48,
            offset: const Offset(0, 24),
          ),
        ],
      ),
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: _LogoTile(size: narrow ? 132 : 148)),
            const SizedBox(height: 14),
            Center(
              child: Text(
                AppConfig.slogan,
                style: AppTypography.display(size: 18, color: _leaf),
              ),
            ),
            SizedBox(height: narrow ? 22 : 28),
            Text(
              'Staff sign in',
              style: AppTypography.display(size: 30, color: _leafDeep),
            ),
            const SizedBox(height: 6),
            const Text(
              'Use the email and password for your Sheez Cafeteria account.',
              style: TextStyle(color: _inkSoft, fontSize: 15, height: 1.4),
            ),
            const SizedBox(height: 24),
            if (_error != null) _errorBanner(_error!),
            TextFormField(
              controller: _email,
              focusNode: _emailFocus,
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.next,
              onFieldSubmitted: (_) => _passwordFocus.requestFocus(),
              autofillHints: const [AutofillHints.username],
              cursorColor: _leaf,
              style: const TextStyle(color: _ink),
              decoration: _fieldDecoration(
                label: 'Email',
                icon: Icons.mail_outline_rounded,
              ),
              validator: (v) => (v == null || !v.contains('@'))
                  ? 'Enter a valid email'
                  : null,
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _password,
              focusNode: _passwordFocus,
              obscureText: _obscure,
              autofillHints: const [AutofillHints.password],
              onFieldSubmitted: (_) => _submit(),
              cursorColor: _leaf,
              style: const TextStyle(color: _ink),
              decoration: _fieldDecoration(
                label: 'Password',
                icon: Icons.lock_outline_rounded,
                suffix: IconButton(
                  tooltip: _obscure ? 'Show password' : 'Hide password',
                  color: _inkSoft,
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
              validator: (v) =>
                  (v == null || v.isEmpty) ? 'Enter your password' : null,
            ),
            const SizedBox(height: 22),
            SizedBox(
              height: 54,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _leaf,
                  disabledBackgroundColor: _leafLogo.withValues(alpha: 0.55),
                  foregroundColor: Colors.white,
                  shape: const StadiumBorder(),
                  textStyle: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 16),
                ),
                onPressed: _submitting ? null : _submit,
                child: _submitting
                    ? const SizedBox(
                        height: 22,
                        width: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.4,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Sign in'),
              ),
            ),
            // The bare root is the public menu — but not on a tenant's custom
            // domain, where it just returns here.
            if (!AppConfig.isCustomHost) ...[
              const SizedBox(height: 10),
              Center(
                child: TextButton(
                  style: TextButton.styleFrom(foregroundColor: _inkSoft),
                  onPressed: _submitting ? null : () => context.go('/'),
                  child: const Text('Back to the menu'),
                ),
              ),
            ],
            if (narrow) ...[
              const SizedBox(height: 6),
              Center(
                child: Text(
                  'v${AppConfig.appVersion}',
                  style: const TextStyle(color: _inkSoft, fontSize: 12),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  InputDecoration _fieldDecoration({
    required String label,
    required IconData icon,
    Widget? suffix,
  }) {
    OutlineInputBorder border(Color color, double width) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: color, width: width),
        );
    return InputDecoration(
      labelText: label,
      labelStyle: const TextStyle(color: _inkSoft),
      floatingLabelStyle: const TextStyle(color: _leaf),
      prefixIcon: Icon(icon, color: _inkSoft),
      suffixIcon: suffix,
      filled: true,
      fillColor: _field,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      enabledBorder: border(Colors.transparent, 0),
      focusedBorder: border(_leaf, 2),
      errorBorder: border(AppColors.danger, 1.4),
      focusedErrorBorder: border(AppColors.danger, 2),
    );
  }

  Widget _errorBanner(String message) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8E3E3),
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            color: AppColors.danger,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(color: AppColors.danger, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

/// The logo's geometry at page scale: its yellow dome rising from the bottom
/// edge, under its thin green arc. [rise] runs 0 → 1 as the sun comes up.
class _SunriseBackdrop extends CustomPainter {
  const _SunriseBackdrop({required this.rise});

  final double rise;

  @override
  void paint(Canvas canvas, Size size) {
    final shortest = size.shortestSide;
    final radius = (size.width * 0.34).clamp(180.0, 460.0);
    // Resting place: the dome's centre sits on the bottom edge, so exactly a
    // half-disc shows — like the logo. It starts fully below the edge.
    final centre = Offset(
      size.width / 2,
      size.height + radius * (1 - rise) + shortest * 0.02,
    );

    canvas.drawCircle(centre, radius, Paint()..color = _sun);

    // The arc: a larger concentric stroke, heavier on the left and tapering
    // off to the right, as in the logo.
    final arcRadius = radius * 1.34;
    final rect = Rect.fromCircle(center: centre, radius: arcRadius);
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..color = _leafLogo.withValues(alpha: 0.9 * rise);
    const pi = 3.1415926535;
    // Drawn as short segments so the stroke can taper.
    const steps = 48;
    const start = pi * 1.04, sweep = pi * 0.9;
    for (var i = 0; i < steps; i++) {
      final t = i / steps;
      arc.strokeWidth = (shortest * 0.012).clamp(5.0, 12.0) * (1 - 0.72 * t);
      canvas.drawArc(
          rect, start + sweep * t, sweep / steps * 1.15, false, arc);
    }
  }

  @override
  bool shouldRepaint(_SunriseBackdrop old) => old.rise != rise;
}

/// The logo on its own raised white tile. The sheet behind it is white too, so
/// a tight contact shadow plus a wide green-tinted one lift it clear.
class _LogoTile extends StatelessWidget {
  const _LogoTile({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(size * 0.1),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(size * 0.22),
        border: Border.all(color: _leafLogo.withValues(alpha: 0.10)),
        boxShadow: [
          BoxShadow(
            color: _leafDeep.withValues(alpha: 0.10),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
          BoxShadow(
            color: _leafDeep.withValues(alpha: 0.22),
            blurRadius: 36,
            spreadRadius: -6,
            offset: const Offset(0, 18),
          ),
        ],
      ),
      child: Image.asset(
        'assets/sheez-logo.png',
        fit: BoxFit.contain,
        semanticLabel: 'Sheez Cafeteria',
      ),
    );
  }
}
