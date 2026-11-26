import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/store_settings.dart';
import '../data/settings_repository.dart';

/// The pieces every Settings page shares: the way back to the Settings menu,
/// the page frame, section cards, link rows, and the save bar.
///
/// Settings is a menu of areas (`/settings`) and each area is its own page
/// (`/settings/pos`, `/settings/store`, …). Every one of those pages, and every
/// older page under `/settings/…`, carries [SettingsBackButton], so the menu is
/// always one tap away. Navigation in this app is `context.go`, which replaces
/// the page rather than stacking it, so there is never an implicit back arrow
/// to rely on — it has to be put there.

/// Where every Settings page goes back to.
const kSettingsHome = '/settings';

/// Readable width for a Settings form. A text field stretched across a
/// 1,900 px desktop is hard to scan; the menu itself is allowed to be wider.
const double kSettingsFormMaxWidth = 760;

/// "← Settings": always returns to the Settings menu, whatever led here.
/// Used as an [AppBar.leading] together with [SettingsBackButton.width].
class SettingsBackButton extends StatelessWidget {
  const SettingsBackButton({super.key});

  static const double width = 120;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => context.go(kSettingsHome),
          icon: const Icon(Icons.arrow_back_rounded, size: 18),
          label: const Text('Settings'),
          style: TextButton.styleFrom(
            foregroundColor: AppColors.charcoal800,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            textStyle: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

/// An [AppBar] for any page under `/settings/…`: the back button plus a title.
AppBar settingsAppBar(
  String title, {
  List<Widget>? actions,
  PreferredSizeWidget? bottom,
}) {
  return AppBar(
    automaticallyImplyLeading: false,
    leading: const SettingsBackButton(),
    leadingWidth: SettingsBackButton.width,
    titleSpacing: 4,
    title: Text(title),
    actions: actions,
    bottom: bottom,
  );
}

// ─── Unsaved changes ────────────────────────────────────────────────────────

/// True while the Settings area on screen has edits that are not saved.
/// Set by [SettingsAreaFormState]; read by the routes' `onExit`.
final settingsUnsavedChanges = ValueNotifier<bool>(false);

/// `GoRoute.onExit` for every Settings area. Leaving with unsaved edits —
/// through the back button, the sidebar or any other link — asks first.
Future<bool> confirmLeaveSettingsArea(
  BuildContext context,
  GoRouterState state,
) async {
  if (!settingsUnsavedChanges.value) return true;
  final leave = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Discard your changes?'),
      content: const Text(
        "You changed settings on this page and haven't saved them.",
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('Keep editing'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
          child: const Text('Discard changes'),
        ),
      ],
    ),
  );
  if (leave == true) settingsUnsavedChanges.value = false;
  return leave ?? false;
}

// ─── Area page frame ────────────────────────────────────────────────────────

/// Loads the store settings and hands them to an area's form, inside a page
/// that always has the back button — while loading and on error too.
///
/// "Discard changes" rebuilds the form from the saved settings by giving it a
/// fresh key, so every field (including self-contained pickers that keep their
/// own state) goes back to what is stored.
class SettingsAreaPage extends ConsumerStatefulWidget {
  const SettingsAreaPage({
    super.key,
    required this.title,
    required this.builder,
  });

  final String title;
  final Widget Function(StoreSettings settings, VoidCallback discard) builder;

  @override
  ConsumerState<SettingsAreaPage> createState() => _SettingsAreaPageState();
}

class _SettingsAreaPageState extends ConsumerState<SettingsAreaPage> {
  int _generation = 0;

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(storeSettingsProvider);
    return Scaffold(
      appBar: settingsAppBar(widget.title),
      body: AsyncValueView<StoreSettings>(
        value: settings,
        onRetry: () => ref.invalidate(storeSettingsProvider),
        data: (s) => KeyedSubtree(
          key: ValueKey(_generation),
          child: widget.builder(s, () => setState(() => _generation++)),
        ),
      ),
    );
  }
}

/// The body of an area page: a short intro, the sections, and a save bar that
/// slides up only once something has changed.
class SettingsAreaBody extends StatelessWidget {
  const SettingsAreaBody({
    super.key,
    required this.intro,
    required this.children,
    this.dirty = false,
    this.saving = false,
    this.justSaved = false,
    this.onSave,
    this.onDiscard,
  });

  final String intro;
  final List<Widget> children;
  final bool dirty;
  final bool saving;

  /// A save just went through: the bar says so for a moment, then folds away.
  /// (A snackbar would sit on top of the bar and hide the next Save button.)
  final bool justSaved;
  final VoidCallback? onSave;
  final VoidCallback? onDiscard;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
            children: [
              _Column(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
                      child: Text(
                        intro,
                        style: const TextStyle(
                          fontSize: 13.5,
                          height: 1.45,
                          color: AppColors.charcoal600,
                        ),
                      ),
                    ),
                    for (var i = 0; i < children.length; i++) ...[
                      if (i > 0) const SizedBox(height: 16),
                      children[i],
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        if (onSave != null)
          _SaveBar(
            visible: dirty || saving || justSaved,
            saved: justSaved && !dirty && !saving,
            saving: saving,
            onSave: onSave!,
            onDiscard: onDiscard,
          ),
      ],
    );
  }
}

/// An area page whose settings change a picture (POS design): the settings on
/// the left and a live preview on the right, which stays in view while the
/// settings scroll. On a phone the preview is pinned on top, scaled to fit,
/// with the settings scrolling underneath, so every change is visible as it
/// is made.
class SettingsSplitBody extends StatelessWidget {
  const SettingsSplitBody({
    super.key,
    required this.intro,
    required this.controls,
    required this.preview,
    this.previewTitle = 'Preview',
    this.previewNote,
    this.dirty = false,
    this.saving = false,
    this.justSaved = false,
    this.onSave,
    this.onDiscard,
  });

  /// Two columns from this width up.
  static const double splitAt = 900;

  final String intro;
  final List<Widget> controls;

  /// Builds the preview for the width it will be drawn at.
  final Widget Function(double width) preview;
  final String previewTitle;
  final String? previewNote;
  final bool dirty;
  final bool saving;
  final bool justSaved;
  final VoidCallback? onSave;
  final VoidCallback? onDiscard;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) =>
                box.maxWidth >= splitAt ? _wide(box) : _narrow(box),
          ),
        ),
        if (onSave != null)
          _SaveBar(
            visible: dirty || saving || justSaved,
            saved: justSaved && !dirty && !saving,
            saving: saving,
            onSave: onSave!,
            onDiscard: onDiscard,
          ),
      ],
    );
  }

  Widget _intro() => Padding(
    padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
    child: Text(
      intro,
      style: const TextStyle(
        fontSize: 13.5,
        height: 1.45,
        color: AppColors.charcoal600,
      ),
    ),
  );

  List<Widget> _controls() => [
    for (var i = 0; i < controls.length; i++) ...[
      if (i > 0) const SizedBox(height: 16),
      controls[i],
    ],
  ];

  Widget _wide(BoxConstraints box) {
    return Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1320),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Across both columns, so the settings and the preview start level.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: _intro(),
              ),
            ),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    flex: 5,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 0, 10, 32),
                      children: _controls(),
                    ),
                  ),
                  Expanded(
                    flex: 6,
                    child: LayoutBuilder(
                      builder: (context, col) => SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(10, 0, 16, 32),
                        child: AppCard(
                          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                previewTitle,
                                style: AppTypography.display(size: 18),
                              ),
                              if (previewNote != null) ...[
                                const SizedBox(height: 4),
                                Text(
                                  previewNote!,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    color: AppColors.charcoal500,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 12),
                              // Card padding (40) and the scroll padding (26).
                              preview(col.maxWidth - 66),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _narrow(BoxConstraints box) {
    final width = box.maxWidth - 32;
    // Never more than about two fifths of the screen, so the settings below
    // stay usable; the preview scales down to fit rather than being cut off.
    final height = (box.maxHeight * 0.42).clamp(150.0, 340.0);
    return Column(
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          decoration: const BoxDecoration(
            color: AppColors.cream50,
            border: Border(bottom: BorderSide(color: AppColors.cream200)),
          ),
          child: SizedBox(
            height: height,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.topCenter,
              child: SizedBox(width: width, child: preview(width)),
            ),
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [_intro(), ..._controls()],
          ),
        ),
      ],
    );
  }
}

/// Centres nothing: a Settings form sits on the left at a readable width.
class _Column extends StatelessWidget {
  const _Column({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: kSettingsFormMaxWidth),
        child: child,
      ),
    );
  }
}

class _SaveBar extends StatelessWidget {
  const _SaveBar({
    required this.visible,
    required this.saved,
    required this.saving,
    required this.onSave,
    this.onDiscard,
  });

  final bool visible;
  final bool saved;
  final bool saving;
  final VoidCallback onSave;
  final VoidCallback? onDiscard;

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: !visible
          ? const SizedBox(width: double.infinity)
          : Container(
              width: double.infinity,
              decoration: const BoxDecoration(
                color: Colors.white,
                border: Border(top: BorderSide(color: AppColors.cream300)),
                // Cast upward: the bar sits on the content, not under it.
                boxShadow: [
                  BoxShadow(
                    color: Color(0x14000000),
                    blurRadius: 16,
                    offset: Offset(0, -4),
                  ),
                ],
              ),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: SafeArea(
                top: false,
                child: _Column(
                  child: saved
                      ? const SizedBox(
                          height: 40,
                          child: Row(
                            children: [
                              Icon(
                                Icons.check_circle_rounded,
                                size: 20,
                                color: AppColors.success,
                              ),
                              SizedBox(width: 8),
                              Text(
                                'All changes saved',
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.success,
                                ),
                              ),
                            ],
                          ),
                        )
                      : Row(
                          children: [
                            const Icon(
                              Icons.edit_note_rounded,
                              size: 20,
                              color: AppColors.brand600,
                            ),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'Unsaved changes',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.charcoal800,
                                ),
                              ),
                            ),
                            if (onDiscard != null)
                              TextButton(
                                onPressed: saving ? null : onDiscard,
                                style: TextButton.styleFrom(
                                  foregroundColor: AppColors.charcoal700,
                                ),
                                child: const Text('Discard'),
                              ),
                            const SizedBox(width: 6),
                            FilledButton.icon(
                              onPressed: saving ? null : onSave,
                              icon: saving
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.check_rounded, size: 18),
                              label: const Text('Save changes'),
                            ),
                          ],
                        ),
                ),
              ),
            ),
    );
  }
}

// ─── Form state shared by the areas ─────────────────────────────────────────

/// Dirty tracking and saving for an area form.
///
/// An area describes itself as [buildPatch] — exactly the `settings/store`
/// keys it owns, with their current values. The first patch is the baseline;
/// the form is dirty while the current patch differs from it. Saving sends
/// only this area's keys (`PUT /api/settings` merges), so one area can never
/// overwrite another's fields with stale values.
mixin SettingsAreaFormState<T extends ConsumerStatefulWidget>
    on ConsumerState<T> {
  /// The keys this area owns and their current values.
  Map<String, Object?> buildPatch();

  /// Runs after a successful save, before the new baseline is taken — for an
  /// area whose patch depends on what is stored (POS design writes its keys
  /// only once they differ from the saved look).
  void afterSave() {}

  /// Sends the patch. Store-wide by default; the POS pages send it for one
  /// branch when the shop chose "this branch only".
  Future<void> persist(Map<String, Object?> patch) =>
      ref.read(settingsRepositoryProvider).update(patch);

  late Map<String, Object?> _baseline;
  bool saving = false;
  bool justSaved = false;
  Timer? _savedTimer;

  /// Call at the END of `initState`, once every field holds its saved value.
  void captureBaseline() {
    _baseline = buildPatch();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) settingsUnsavedChanges.value = false;
    });
  }

  /// Something already persisted outside the save bar (an uploaded logo):
  /// fold it into the baseline so it does not count as an unsaved edit.
  void acceptSaved(String key, Object? value) {
    _baseline = {..._baseline, key: value};
    changed();
  }

  bool get dirty => !_sameMap(buildPatch(), _baseline);

  /// Only the entries of [patch] that differ from what was last saved.
  Map<String, Object?> changedSince(Map<String, Object?> patch) => {
    for (final e in patch.entries)
      if (!_baseline.containsKey(e.key) || _baseline[e.key] != e.value)
        e.key: e.value,
  };

  /// Call after any edit (`setState` is included).
  void changed() {
    if (!mounted) return;
    setState(() {
      if (justSaved && dirty) justSaved = false;
    });
    settingsUnsavedChanges.value = dirty;
  }

  Future<void> save() async {
    final patch = buildPatch();
    setState(() => saving = true);
    try {
      await persist(patch);
      afterSave();
      _baseline = buildPatch();
      settingsUnsavedChanges.value = false;
      ref.invalidate(storeSettingsProvider);
      justSaved = true;
      _savedTimer?.cancel();
      _savedTimer = Timer(const Duration(milliseconds: 2200), () {
        if (mounted) setState(() => justSaved = false);
      });
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message), backgroundColor: AppColors.danger),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  void dispose() {
    _savedTimer?.cancel();
    settingsUnsavedChanges.value = false;
    super.dispose();
  }

  static bool _sameMap(Map<String, Object?> a, Map<String, Object?> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (!b.containsKey(e.key) || b[e.key] != e.value) return false;
    }
    return true;
  }
}

// ─── Building blocks ────────────────────────────────────────────────────────

/// One titled group of settings inside an area page.
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.title,
    this.description,
    required this.children,
  });

  final String title;
  final String? description;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      // The card paints a white box; switches and link rows need a Material
      // of their own above it, or their tap ripples are hidden underneath.
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: AppTypography.display(size: 18)),
            if (description != null) ...[
              const SizedBox(height: 4),
              Text(
                description!,
                style: const TextStyle(
                  fontSize: 12.5,
                  height: 1.4,
                  color: AppColors.charcoal500,
                ),
              ),
            ],
            const SizedBox(height: 8),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// A switch with an optional one-line explanation underneath.
class SettingsSwitch extends StatelessWidget {
  const SettingsSwitch({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title, style: const TextStyle(fontSize: 14.5)),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle!,
              style: const TextStyle(
                fontSize: 12.5,
                color: AppColors.charcoal500,
              ),
            ),
      value: value,
      activeThumbColor: AppColors.brand500,
      onChanged: onChanged,
    );
  }
}

/// A row that opens another Settings page (Payments, Audit log, …).
class SettingsLinkTile extends StatelessWidget {
  const SettingsLinkTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.path,
    this.danger = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String path;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => context.go(path),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: danger
                    ? AppColors.danger.withValues(alpha: .08)
                    : AppColors.brand50,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                icon,
                size: 19,
                color: danger ? AppColors.danger : AppColors.brand600,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.charcoal500,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.chevron_right_rounded,
              color: AppColors.charcoal400,
            ),
          ],
        ),
      ),
    );
  }
}

/// A labelled text field with the spacing every Settings form uses.
class SettingsTextField extends StatelessWidget {
  const SettingsTextField({
    super.key,
    required this.label,
    required this.controller,
    this.keyboard,
    this.helper,
  });

  final String label;
  final TextEditingController controller;
  final TextInputType? keyboard;
  final String? helper;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: TextField(
        controller: controller,
        keyboardType: keyboard,
        decoration: InputDecoration(
          labelText: label,
          helperText: helper,
          helperMaxLines: 3,
        ),
      ),
    );
  }
}

/// A labelled dropdown in the same style as [SettingsTextField].
class SettingsDropdown<T> extends StatelessWidget {
  const SettingsDropdown({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.labelOf,
    required this.onChanged,
  });

  final String label;
  final T value;
  final List<T> options;
  final String Function(T) labelOf;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return InputDecorator(
      decoration: InputDecoration(labelText: label),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          isExpanded: true,
          isDense: true,
          value: value,
          items: [
            for (final o in options)
              DropdownMenuItem(value: o, child: Text(labelOf(o))),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }
}
