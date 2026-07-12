import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../system_update.dart';

/// What the updating screen is showing.
///
/// The busy phases mirror [UpdateStage] — the real service-worker transitions,
/// emitted as they genuinely happen. The rest are terminal outcomes that end the
/// flow and hand control back to the user.
enum UpdatePhase {
  checking,
  downloading,
  installing,
  applying,
  restarting,
  // ── terminal ──────────────────────────────────────────────────────────────
  upToDate,
  offline,
  syncing,
  notReady,
  unsupported,
}

extension UpdatePhaseX on UpdatePhase {
  /// Everything up to and including [restarting] is work in flight: no way out
  /// but forward, so the screen shows no exit.
  bool get isBusy => index <= UpdatePhase.restarting.index;
}

/// Fullscreen update experience — deliberately the splash screen's twin (same
/// white field, same brand mark, same Hirobase footer), because it stands in the
/// same place: the app is being rebuilt under the user and there is nothing for
/// them to do but watch.
///
/// It narrates real work. The bar is determinate only while the service worker is
/// genuinely reporting cached-file counts; every other moment shows an
/// indeterminate sweep rather than a number we'd have to invent.
class UpdatingScreen extends StatefulWidget {
  const UpdatingScreen({
    super.key,
    required this.phase,
    required this.currentVersion,
    required this.latestVersion,
    required this.onClose,
    this.progress,
  });

  final UpdatePhase phase;
  final UpdateProgress? progress;
  final String currentVersion;
  final String latestVersion;

  /// Dismisses the flow. Only ever wired up on a terminal phase.
  final VoidCallback onClose;

  @override
  State<UpdatingScreen> createState() => _UpdatingScreenState();
}

class _UpdatingScreenState extends State<UpdatingScreen>
    with TickerProviderStateMixin {
  /// Entrance: the mark fades and settles once, on open.
  late final AnimationController _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  )..forward();

  /// Ambient: the slow breath + glow that runs for as long as work is in flight.
  late final AnimationController _ambient = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2600),
  )..repeat(reverse: true);

  /// Sweep: the shimmer that travels along a filling bar.
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  )..repeat();

  @override
  void dispose() {
    _entrance.dispose();
    _ambient.dispose();
    _sweep.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant UpdatingScreen old) {
    super.didUpdateWidget(old);
    // Settle the ambient motion once we land — a terminal screen that keeps
    // breathing reads as still-working.
    if (!widget.phase.isBusy && _ambient.isAnimating) {
      _ambient.stop();
      _sweep.stop();
    }
  }

  /// What the bar shows.
  ///
  /// Real counts while the worker is downloading. Once that's done the bar stays
  /// FULL through installing → applying → restarting: those steps have no
  /// measurable size, and dropping back to an indeterminate sweep after the bar
  /// has already reached 100% reads as the update starting over.
  double? get _barFraction => switch (widget.phase) {
    // We don't yet know whether there's even any work to do.
    UpdatePhase.checking => null,
    // null until the worker reports its first file.
    UpdatePhase.downloading => widget.progress?.fraction,
    // Past the download by definition — including the fast path, where the
    // build was already cached and there was nothing to fetch at all.
    UpdatePhase.installing ||
    UpdatePhase.applying ||
    UpdatePhase.restarting => 1,
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final busy = widget.phase.isBusy;

    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Stack(
          children: [
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: FadeTransition(
                  opacity: CurvedAnimation(
                    parent: _entrance,
                    curve: Curves.easeOut,
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    // The version chips land when the server answers, the meter
                    // when the worker starts counting. Animating the height keeps
                    // those arrivals from snapping the layout around.
                    child: AnimatedSize(
                      duration: const Duration(milliseconds: 280),
                      curve: Curves.easeOutCubic,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _Mark(
                            entrance: _entrance,
                            ambient: _ambient,
                            busy: busy,
                            phase: widget.phase,
                          ),
                          const SizedBox(height: 28),
                          _Title(
                            phase: widget.phase,
                            latest: widget.latestVersion,
                          ),
                          if (busy && widget.latestVersion.isNotEmpty) ...[
                            const SizedBox(height: 14),
                            _VersionHop(
                              from: widget.currentVersion,
                              to: widget.latestVersion,
                            ),
                          ],
                          const SizedBox(height: 26),
                          if (busy) ...[
                            _ProgressBar(fraction: _barFraction, sweep: _sweep),
                            _Meter(
                              phase: widget.phase,
                              progress: widget.progress,
                              fraction: _barFraction,
                            ),
                            const SizedBox(height: 12),
                          ],
                          _Commentary(
                            phase: widget.phase,
                            currentVersion: widget.currentVersion,
                          ),
                          if (!busy) ...[
                            const SizedBox(height: 26),
                            FilledButton(
                              onPressed: widget.onClose,
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(140, 46),
                              ),
                              child: Text(
                                widget.phase == UpdatePhase.upToDate
                                    ? 'Done'
                                    : 'Close',
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: EdgeInsets.only(bottom: 24),
                child: Text(
                  'powered by Hirobase',
                  style: TextStyle(
                    color: AppColors.charcoal400,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 0.2,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── The brand mark ──────────────────────────────────────────────────────────
// Breathing logo over a soft radial glow while working; on a terminal phase the
// glow hardens into a status ring so the outcome reads at a glance.

class _Mark extends StatelessWidget {
  const _Mark({
    required this.entrance,
    required this.ambient,
    required this.busy,
    required this.phase,
  });

  final Animation<double> entrance;
  final Animation<double> ambient;
  final bool busy;
  final UpdatePhase phase;

  @override
  Widget build(BuildContext context) {
    final (icon, tint) = _statusOf(phase);

    return SizedBox(
      height: 210,
      child: Stack(
        alignment: Alignment.center,
        children: [
          AnimatedBuilder(
            animation: ambient,
            builder: (context, child) {
              // 0..1 → a gentle swell. Never fully off: the mark should always
              // sit on a little warmth, not blink.
              final t = Curves.easeInOut.transform(ambient.value);
              final glow = busy ? 0.06 + 0.10 * t : 0.05;
              final scale = busy ? 1 + 0.022 * t : 1.0;
              return Transform.scale(
                scale: scale,
                child: Container(
                  width: 210,
                  height: 210,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        (busy ? AppColors.brand500 : tint).withValues(
                          alpha: glow,
                        ),
                        Colors.white.withValues(alpha: 0),
                      ],
                    ),
                  ),
                  child: child,
                ),
              );
            },
            child: Center(
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.94, end: 1).animate(
                  CurvedAnimation(parent: entrance, curve: Curves.easeOutCubic),
                ),
                child: Image.asset(
                  'assets/go-foodbase-logo.png',
                  width: 190,
                  fit: BoxFit.contain,
                ),
              ),
            ),
          ),
          // Terminal badge — springs in over the mark's lower edge.
          if (!busy && icon != null)
            Positioned(
              bottom: 14,
              child: TweenAnimationBuilder<double>(
                key: ValueKey(phase),
                tween: Tween(begin: 0, end: 1),
                duration: const Duration(milliseconds: 520),
                curve: Curves.elasticOut,
                builder: (_, v, child) =>
                    Transform.scale(scale: v.clamp(0.0, 1.4), child: child),
                child: Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: tint.withValues(alpha: 0.28),
                        blurRadius: 16,
                        spreadRadius: 1,
                      ),
                    ],
                  ),
                  child: Icon(icon, size: 30, color: tint),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

(IconData?, Color) _statusOf(UpdatePhase phase) => switch (phase) {
  UpdatePhase.upToDate => (Icons.check_circle_rounded, AppColors.success),
  UpdatePhase.offline => (Icons.wifi_off_rounded, AppColors.warning),
  UpdatePhase.syncing => (Icons.sync_rounded, AppColors.warning),
  UpdatePhase.notReady => (Icons.hourglass_top_rounded, AppColors.warning),
  UpdatePhase.unsupported => (
    Icons.info_outline_rounded,
    AppColors.charcoal500,
  ),
  _ => (null, AppColors.brand500),
};

// ── Title ───────────────────────────────────────────────────────────────────

class _Title extends StatelessWidget {
  const _Title({required this.phase, required this.latest});

  final UpdatePhase phase;
  final String latest;

  @override
  Widget build(BuildContext context) {
    final text = switch (phase) {
      UpdatePhase.checking => 'Checking for updates',
      UpdatePhase.downloading ||
      UpdatePhase.installing ||
      UpdatePhase.applying => 'Updating goFoodBase',
      UpdatePhase.restarting => 'Almost there',
      UpdatePhase.upToDate => "You're up to date",
      UpdatePhase.offline => "Can't update right now",
      UpdatePhase.syncing => 'Finishing sync',
      UpdatePhase.notReady => 'Almost ready',
      UpdatePhase.unsupported => 'Not supported here',
    };

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 320),
      child: Text(
        text,
        key: ValueKey(text),
        textAlign: TextAlign.center,
        style: AppTypography.display(size: 24),
      ),
    );
  }
}

// ── v1.0.50 → v1.0.51 ───────────────────────────────────────────────────────

class _VersionHop extends StatelessWidget {
  const _VersionHop({required this.from, required this.to});

  final String from;
  final String to;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _chip(from, muted: true),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 8),
          child: Icon(
            Icons.arrow_forward_rounded,
            size: 15,
            color: AppColors.charcoal400,
          ),
        ),
        _chip(to, muted: false),
      ],
    );
  }

  Widget _chip(String version, {required bool muted}) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: muted ? AppColors.charcoal50 : AppColors.brand50,
      borderRadius: BorderRadius.circular(999),
      border: Border.all(
        color: muted ? AppColors.charcoal100 : AppColors.brand200,
      ),
    ),
    child: Text(
      'v${version.isEmpty ? '—' : version}',
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: muted ? AppColors.charcoal500 : AppColors.brand700,
      ),
    ),
  );
}

// ── The bar ─────────────────────────────────────────────────────────────────

class _ProgressBar extends StatelessWidget {
  const _ProgressBar({required this.fraction, required this.sweep});

  /// null while the worker isn't reporting counts → indeterminate. We do not
  /// fabricate a number just to keep a bar moving.
  final double? fraction;
  final Animation<double> sweep;

  @override
  Widget build(BuildContext context) {
    if (fraction == null) {
      return const ClipRRect(
        borderRadius: BorderRadius.all(Radius.circular(999)),
        child: LinearProgressIndicator(
          minHeight: 8,
          backgroundColor: AppColors.cream200,
          valueColor: AlwaysStoppedAnimation(AppColors.brand500),
        ),
      );
    }

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: fraction),
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      builder: (context, value, _) => ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: Stack(
          children: [
            Container(height: 8, color: AppColors.cream200),
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: value.clamp(0.0, 1.0),
              // Solid fill with a sheen travelling over it, so a bar that is
              // momentarily stuck between files still reads as alive. A gradient
              // BETWEEN two brand shades was the obvious way to do this and the
              // wrong one — it reads as the bar being two different colours, not
              // as light moving across one.
              child: AnimatedBuilder(
                animation: sweep,
                builder: (context, _) {
                  final t = sweep.value;
                  return Container(
                    height: 8,
                    color: AppColors.brand500,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: const [
                            Color(0x00FFFFFF),
                            Color(0x4DFFFFFF),
                            Color(0x00FFFFFF),
                          ],
                          stops: [
                            (t - 0.16).clamp(0.0, 1.0),
                            t.clamp(0.0, 1.0),
                            (t + 0.16).clamp(0.0, 1.0),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Running commentary ──────────────────────────────────────────────────────

/// Counts left, percentage right. They live here rather than inside the
/// commentary sentence, which wrapped onto a second line the moment a file count
/// appeared and shunted the whole column down a row every few hundred ms.
class _Meter extends StatelessWidget {
  const _Meter({
    required this.phase,
    required this.progress,
    required this.fraction,
  });

  final UpdatePhase phase;
  final UpdateProgress? progress;
  final double? fraction;

  @override
  Widget build(BuildContext context) {
    final p = progress;
    final counting =
        phase == UpdatePhase.downloading && p != null && p.total > 0;
    final left = counting ? '${p.done} of ${p.total} files' : '';
    final right = fraction == null ? '' : '${(fraction! * 100).round()}%';

    // Nothing to meter yet (an indeterminate check) — don't reserve a gap for it.
    if (left.isEmpty && right.isEmpty) return const SizedBox.shrink();

    const style = TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w600,
      color: AppColors.charcoal400,
      letterSpacing: 0.2,
    );

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(left, style: style),
          Text(right, style: style.copyWith(color: AppColors.brand600)),
        ],
      ),
    );
  }
}

class _Commentary extends StatelessWidget {
  const _Commentary({required this.phase, required this.currentVersion});

  final UpdatePhase phase;
  final String currentVersion;

  @override
  Widget build(BuildContext context) {
    final text = switch (phase) {
      UpdatePhase.checking => 'Looking for a newer version…',
      UpdatePhase.downloading => 'Downloading the new version…',
      UpdatePhase.installing => 'Installing — nearly done…',
      UpdatePhase.applying => 'Applying the update…',
      UpdatePhase.restarting => 'Restarting the app…',
      UpdatePhase.upToDate =>
        "You're on the latest version (v$currentVersion). Nothing to update.",
      UpdatePhase.offline =>
        'You appear to be offline. Reconnect and try again — nothing has changed.',
      UpdatePhase.syncing =>
        'Your offline work is still syncing. Updating now would reload the app '
            'and interrupt it — try again in a moment.',
      UpdatePhase.notReady =>
        'The new version is still being prepared. Please try again shortly.',
      UpdatePhase.unsupported => "Updates aren't supported on this device.",
    };

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 260),
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position: Tween(
            begin: const Offset(0, 0.25),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
      // Key on the text, not the phase: a download's file count changes the line
      // without changing the phase, and it should cross-fade each time.
      child: Text(
        text,
        key: ValueKey(text),
        textAlign: TextAlign.center,
        style: const TextStyle(
          color: AppColors.charcoal500,
          height: 1.45,
          fontSize: 13.5,
        ),
      ),
    );
  }
}
