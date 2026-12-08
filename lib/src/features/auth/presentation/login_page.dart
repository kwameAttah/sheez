import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/app_theme.dart';
import '../data/auth_repository.dart';
import '../application/auth_controller.dart';

// The Sheez logo's own colours. The login page is the one screen built around
// the logo, so it uses these rather than the app-wide terracotta.
const _green = Color(0xFF2E7D4A); // logo green, deepened for white-on-green text
const _greenDeep = Color(0xFF1C5632);
const _greenLogo = Color(0xFF48A060);
const _sun = Color(0xFFF0C850);

/// Below this width the brand panel collapses into a header above the form.
const _wideBreakpoint = 920.0;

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

  Future<void> _forgotPassword() async {
    final email = _email.text.trim();
    if (email.isEmpty) {
      setState(() => _error = 'Enter your email first, then tap reset.');
      return;
    }
    await ref.read(authRepositoryProvider).requestPasswordReset(email);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'If $email has an account, a reset link is on its way.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= _wideBreakpoint;
    return Scaffold(
      backgroundColor: AppColors.cream50,
      body: wide ? _wideLayout() : _narrowLayout(size),
    );
  }

  /// Desktop / tablet-landscape: brand panel on the left, form on the right.
  Widget _wideLayout() {
    return Row(
      children: [
        const Expanded(flex: 5, child: _BrandPanel()),
        Expanded(
          flex: 6,
          child: Stack(
            children: [
              Center(
                child: SingleChildScrollView(
                  controller: _scroll,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 40, vertical: 72),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 400),
                    child: _form(),
                  ),
                ),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 20),
                  child: _footer(),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Phone / narrow window: a green header carrying the logo, then the form.
  Widget _narrowLayout(Size size) {
    return SingleChildScrollView(
      controller: _scroll,
      // Generous bottom room so any focused field can scroll up clear of the
      // on-screen keyboard (which Flutter web can't measure).
      padding: EdgeInsets.only(bottom: size.height * 0.5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _BrandHeader(),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 28, 24, 0),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: _form(),
              ),
            ),
          ),
          const SizedBox(height: 28),
          Center(child: _footer()),
        ],
      ),
    );
  }

  Widget _footer() {
    return Text(
      'powered by Hirobase  ·  v${AppConfig.appVersion}',
      style: const TextStyle(
        color: AppColors.charcoal400,
        fontSize: 12,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.2,
      ),
    );
  }

  InputDecoration _fieldDecoration({
    required String label,
    required IconData icon,
    Widget? suffix,
  }) {
    OutlineInputBorder border(Color color, double width) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          borderSide: BorderSide(color: color, width: width),
        );
    return InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon),
      suffixIcon: suffix,
      floatingLabelStyle: const TextStyle(color: _green),
      enabledBorder: border(AppColors.cream300, 1.2),
      focusedBorder: border(_green, 1.8),
    );
  }

  Widget _form() {
    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Welcome back', style: AppTypography.display(size: 32)),
          const SizedBox(height: 6),
          const Text(
            'Sign in to manage Sheez Cafeteria.',
            style: TextStyle(color: AppColors.charcoal500, fontSize: 15),
          ),
          const SizedBox(height: 28),
          if (_error != null) _errorBanner(_error!),
          TextFormField(
            controller: _email,
            focusNode: _emailFocus,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            onFieldSubmitted: (_) => _passwordFocus.requestFocus(),
            autofillHints: const [AutofillHints.username],
            cursorColor: _green,
            decoration: _fieldDecoration(
              label: 'Email',
              icon: Icons.mail_outline_rounded,
            ),
            validator: (v) =>
                (v == null || !v.contains('@')) ? 'Enter a valid email' : null,
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _password,
            focusNode: _passwordFocus,
            obscureText: _obscure,
            autofillHints: const [AutofillHints.password],
            onFieldSubmitted: (_) => _submit(),
            cursorColor: _green,
            decoration: _fieldDecoration(
              label: 'Password',
              icon: Icons.lock_outline_rounded,
              suffix: IconButton(
                tooltip: _obscure ? 'Show password' : 'Hide password',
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
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              style: TextButton.styleFrom(foregroundColor: _green),
              onPressed: _submitting ? null : _forgotPassword,
              child: const Text('Forgot password?'),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 52,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: _green,
                disabledBackgroundColor: _greenLogo.withValues(alpha: 0.55),
                foregroundColor: Colors.white,
                textStyle:
                    const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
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
            const SizedBox(height: 20),
            Center(
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.charcoal600,
                ),
                onPressed: _submitting ? null : () => context.go('/'),
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: const Text('Back to the menu'),
              ),
            ),
          ],
        ],
      ),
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


/// The logo on a white tile, so its transparent edges and green lettering
/// stay crisp on the green brand surfaces.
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
        boxShadow: const [
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 28,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: Image.asset('assets/sheez-logo.png', fit: BoxFit.contain),
    );
  }
}

/// Green surface with the logo's sun and arc echoed as soft shapes.
class _BrandBackdrop extends StatelessWidget {
  const _BrandBackdrop({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [_green, _greenDeep],
          ),
        ),
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            // The sun, rising from the bottom-right corner.
            Positioned(
              right: -150,
              bottom: -190,
              child: Container(
                width: 460,
                height: 460,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _sun.withValues(alpha: 0.22),
                ),
              ),
            ),
            // The arc, top-left.
            Positioned(
              left: -170,
              top: -170,
              child: Container(
                width: 420,
                height: 420,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.14),
                    width: 2,
                  ),
                ),
              ),
            ),
            child,
          ],
        ),
      ),
    );
  }
}

/// Wide layout's left half.
class _BrandPanel extends StatelessWidget {
  const _BrandPanel();

  static const _points = [
    'Take orders at the counter and online',
    'Keep the kitchen in step with every order',
    'See the day’s sales at a glance',
  ];

  @override
  Widget build(BuildContext context) {
    return _BrandBackdrop(
      child: SizedBox.expand(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(48),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _LogoTile(size: 148),
                  const SizedBox(height: 40),
                  Text(
                    'Sheez Cafeteria',
                    style: AppTypography.display(
                      size: 44,
                      color: Colors.white,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Orders, kitchen and sales — all in one place.',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.86),
                      fontSize: 17,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 32),
                  for (final point in _points)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(top: 1),
                            child: Icon(
                              Icons.check_circle_rounded,
                              color: _sun,
                              size: 20,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              point,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                                height: 1.35,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Narrow layout's header: the same green surface, with a rounded lower edge.
class _BrandHeader extends StatelessWidget {
  const _BrandHeader();

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(bottom: Radius.circular(32)),
      child: _BrandBackdrop(
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 28, 24, 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const _LogoTile(size: 112),
                const SizedBox(height: 16),
                Text(
                  'Sheez Cafeteria',
                  style: AppTypography.display(size: 26, color: Colors.white),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
