import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/audio/sound_player.dart';
import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../media/presentation/media_picker.dart';
import '../../pos/application/online_order_sounds.dart';
import '../../system_update/application/app_update_provider.dart';
import '../../system_update/presentation/update_flow.dart';
import '../data/settings_repository.dart';
import 'settings_shell.dart';

/// Self-contained fields used by the Settings area pages. Each keeps its own
/// selection state and reports the chosen value through `onChanged`; the area
/// form decides when it is saved.

/// Curated storefront-friendly brand colours; the first is the storefront
/// default (terracotta). Shared with the Storefront design card so both
/// offer the same palette.
const kStorefrontColorPresets = <String>[
  '#EE8420', // terracotta (default)
  '#E4572E',
  '#C0492F',
  '#D81E5B',
  '#7A4FB5',
  '#3E7CB1',
  '#2A9D8F',
  '#43936C',
  '#6E9A77',
  '#D68910',
  '#1F2933',
];

/// Brand-colour picker for the public storefront. A row of preset swatches plus
/// a "Default" chip (clears back to the standard terracotta) and an optional
/// hex field for a custom colour. Reports the chosen `#RRGGBB` (or null) via
/// [onChanged]; the parent form persists it as `primaryColor`. Self-contained
/// so it holds its own selection state without rebuilding the whole form.
class BrandColorField extends StatefulWidget {
  const BrandColorField({
    super.key,
    required this.initial,
    required this.onChanged,
  });

  final String? initial;
  final ValueChanged<String?> onChanged;

  @override
  State<BrandColorField> createState() => _BrandColorFieldState();
}

class _BrandColorFieldState extends State<BrandColorField> {
  static const _presets = kStorefrontColorPresets;

  late String? _value = _normalize(widget.initial);
  late final _hex = TextEditingController(text: _value ?? '');

  static String? _normalize(String? hex) {
    if (hex == null) return null;
    var h = hex.trim().toUpperCase();
    if (!h.startsWith('#')) h = '#$h';
    return RegExp(r'^#[0-9A-F]{6}$').hasMatch(h) ? h : null;
  }

  static Color _colorOf(String hex) =>
      Color(int.parse('FF${hex.substring(1)}', radix: 16));

  void _select(String? hex) {
    setState(() {
      _value = hex;
      _hex.text = hex ?? '';
    });
    widget.onChanged(hex);
  }

  void _onHexChanged(String raw) {
    final normalized = _normalize(raw);
    if (normalized != null && normalized != _value) {
      setState(() => _value = normalized);
      widget.onChanged(normalized);
    }
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Sets the accent colour of your public storefront — the splash, '
          'buttons and menu. Leave on Default to use the standard look.',
          style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [_defaultChip(), for (final hex in _presets) _swatch(hex)],
        ),
        const SizedBox(height: 14),
        SizedBox(
          width: 180,
          child: TextField(
            controller: _hex,
            onChanged: _onHexChanged,
            maxLength: 7,
            decoration: const InputDecoration(
              labelText: 'Custom hex',
              hintText: '#EE8420',
              counterText: '',
              isDense: true,
            ),
          ),
        ),
      ],
    );
  }

  Widget _defaultChip() {
    final selected = _value == null;
    return GestureDetector(
      onTap: () => _select(null),
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? AppColors.brand500 : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? AppColors.brand500 : Colors.black26,
          ),
        ),
        child: Text(
          'Default',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: selected ? Colors.white : AppColors.charcoal700,
          ),
        ),
      ),
    );
  }

  Widget _swatch(String hex) {
    final selected = _value == hex;
    return GestureDetector(
      onTap: () => _select(hex),
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: _colorOf(hex),
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? AppColors.charcoal900 : Colors.black12,
            width: selected ? 3 : 1,
          ),
        ),
        child: selected
            ? const Icon(Icons.check, color: Colors.white, size: 20)
            : null,
      ),
    );
  }
}

/// The store logo — shown on receipts, the customer display and the public
/// storefront. Upload a file straight from this page, or reuse an image
/// already in the media library. The value is the image URL; null = none.
///
/// Uploading saves immediately (the server stores the file and returns the
/// URL) and is reported through [onSaved] as well as [onChanged], so the page
/// does not count it as an unsaved edit. Choosing from media or removing is an
/// ordinary edit that waits for "Save changes".
class StoreLogoField extends ConsumerStatefulWidget {
  const StoreLogoField({
    super.key,
    required this.initial,
    required this.onChanged,
    this.onSaved,
  });

  final String? initial;
  final ValueChanged<String?> onChanged;

  /// The upload already stored this logo on the server.
  final ValueChanged<String?>? onSaved;

  @override
  ConsumerState<StoreLogoField> createState() => _StoreLogoFieldState();
}

class _StoreLogoFieldState extends ConsumerState<StoreLogoField> {
  late String? _url = widget.initial;
  bool _busy = false;

  Future<void> _upload() async {
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 90,
      maxWidth: 1024,
    );
    if (picked == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final bytes = await picked.readAsBytes();
      final mime =
          picked.mimeType ??
          (picked.name.toLowerCase().endsWith('.png')
              ? 'image/png'
              : picked.name.toLowerCase().endsWith('.webp')
              ? 'image/webp'
              : 'image/jpeg');
      final saved = await ref
          .read(settingsRepositoryProvider)
          .uploadLogo('data:$mime;base64,${base64Encode(bytes)}');
      if (!mounted) return;
      setState(() => _url = saved.logo);
      widget.onChanged(saved.logo);
      widget.onSaved?.call(saved.logo);
      ref.invalidate(storeSettingsProvider);
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(const SnackBar(content: Text('Logo updated')));
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message), backgroundColor: AppColors.danger),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not upload that logo. Try another image.'),
            backgroundColor: AppColors.danger,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choose() async {
    final url = await pickMediaUrl(context);
    if (url == null || !mounted) return;
    setState(() => _url = url);
    widget.onChanged(url);
  }

  void _remove() {
    setState(() => _url = null);
    widget.onChanged(null);
  }

  @override
  Widget build(BuildContext context) {
    final url = _url;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Shown on receipts, the customer display and your public order page. '
          'A square image around 512×512 works best.',
          style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: AppColors.cream100,
                borderRadius: BorderRadius.circular(12),
              ),
              clipBehavior: Clip.antiAlias,
              child: _busy
                  ? const Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : (url != null && url.isNotEmpty)
                  ? Image.network(
                      url,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const Icon(
                        Icons.broken_image_outlined,
                        color: AppColors.charcoal400,
                      ),
                    )
                  : const Icon(
                      Icons.storefront_outlined,
                      color: AppColors.charcoal400,
                    ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : _upload,
                    icon: const Icon(Icons.upload_rounded, size: 17),
                    label: Text(url == null ? 'Upload logo' : 'Upload new'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _choose,
                    icon: const Icon(Icons.photo_library_outlined, size: 17),
                    label: const Text('From media'),
                  ),
                  if (url != null && url.isNotEmpty)
                    TextButton.icon(
                      onPressed: _busy ? null : _remove,
                      icon: const Icon(Icons.delete_outline, size: 17),
                      label: const Text('Remove'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Picker for the storefront landing background image. Selects from the media
/// library (like product images); the value is the image URL, null = none.
class StorefrontBackgroundField extends StatefulWidget {
  const StorefrontBackgroundField({
    super.key,
    required this.initial,
    required this.onChanged,
  });

  final String? initial;
  final ValueChanged<String?> onChanged;

  @override
  State<StorefrontBackgroundField> createState() =>
      _StorefrontBackgroundFieldState();
}

class _StorefrontBackgroundFieldState extends State<StorefrontBackgroundField> {
  late String? _url = widget.initial;

  Future<void> _choose() async {
    final url = await pickMediaUrl(context);
    if (url == null || !mounted) return;
    setState(() => _url = url);
    widget.onChanged(url);
  }

  void _remove() {
    setState(() => _url = null);
    widget.onChanged(null);
  }

  @override
  Widget build(BuildContext context) {
    final url = _url;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Background image shown behind the welcome screen of your public '
          'order page and pre-order links. It is dimmed automatically so the '
          'menu stays easy to read. Leave empty for the standard look.',
          style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
        ),
        const SizedBox(height: 14),
        if (url != null && url.isNotEmpty) ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.network(
              url,
              height: 120,
              width: double.infinity,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Container(
                height: 120,
                width: double.infinity,
                color: AppColors.charcoal100,
                alignment: Alignment.center,
                child: const Icon(
                  Icons.broken_image_outlined,
                  color: AppColors.charcoal500,
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _choose,
                icon: const Icon(Icons.photo_library_outlined, size: 18),
                label: const Text('Change image'),
              ),
              const SizedBox(width: 12),
              TextButton.icon(
                onPressed: _remove,
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('Remove'),
                style: TextButton.styleFrom(foregroundColor: AppColors.danger),
              ),
            ],
          ),
        ] else
          OutlinedButton.icon(
            onPressed: _choose,
            icon: const Icon(Icons.photo_library_outlined, size: 18),
            label: const Text('Choose from media library'),
          ),
      ],
    );
  }
}

/// "App updates" section content (lives inside a `_section` card). Shows the
/// running version, an always-available "Check for updates" button (web), and —
/// when a release is offered for this tenant — the "What's new" notes. The
/// button uses the same SW handoff as the banner, so it works even when no
/// release has been published yet (it just reports "you're on the latest").
class AppUpdatesTile extends ConsumerStatefulWidget {
  const AppUpdatesTile({super.key});

  @override
  ConsumerState<AppUpdatesTile> createState() => _AppUpdatesTileState();
}

class _AppUpdatesTileState extends ConsumerState<AppUpdatesTile> {
  bool _busy = false;

  Future<void> _check() async {
    setState(() => _busy = true);
    await showUpdateFlow(context);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final available = kIsWeb && ref.watch(updateAvailableProvider);
    final status = ref.watch(appUpdateStatusProvider).valueOrNull;
    final latest = status?.latestVersion ?? '';
    final notes = (status?.releaseNotes ?? '').trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    available && latest.isNotEmpty
                        ? 'Update available — v$latest'
                        : "You're using v${AppConfig.appVersion}",
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    kIsWeb
                        ? (available
                              ? 'Tap Update now to install it.'
                              : 'Check for the latest version anytime.')
                        : 'Updates install from the app store.',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.charcoal500,
                    ),
                  ),
                ],
              ),
            ),
            if (kIsWeb) ...[
              const SizedBox(width: 12),
              FilledButton(
                onPressed: _busy ? null : _check,
                child: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Text(available ? 'Update now' : 'Check for updates'),
              ),
            ],
          ],
        ),
        if (available && notes.isNotEmpty) ...[
          const SizedBox(height: 12),
          const Text(
            "What's new",
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
          ),
          const SizedBox(height: 4),
          Text(
            notes,
            style: const TextStyle(
              fontSize: 12.5,
              color: AppColors.charcoal600,
              height: 1.4,
            ),
          ),
        ],
      ],
    );
  }
}

/// The new-order alert tone, with a Test button to hear it. Choosing a tone
/// plays it straight away.
class AlertSoundPicker extends StatefulWidget {
  const AlertSoundPicker({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final String value;
  final ValueChanged<String> onChanged;

  @override
  State<AlertSoundPicker> createState() => _AlertSoundPickerState();
}

class _AlertSoundPickerState extends State<AlertSoundPicker> {
  /// Short-lived player for previews only — never touches the POS alarm.
  final SoundPlayer _preview = createSoundPlayer('online-order-sound-preview');

  @override
  void dispose() {
    _preview.dispose();
    super.dispose();
  }

  Future<void> _test(String key) async {
    try {
      await _preview.play(soundForKey(key).asset);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't play the sound.")),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: SettingsDropdown<String>(
              label: 'Alert sound',
              value: soundForKey(widget.value).key,
              options: [for (final s in kOnlineOrderSounds) s.key],
              labelOf: (k) => soundForKey(k).label,
              onChanged: (k) {
                widget.onChanged(k);
                _test(k);
              },
            ),
          ),
          const SizedBox(width: 12),
          OutlinedButton.icon(
            onPressed: () => _test(widget.value),
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: const Text('Test'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.brand700,
              side: const BorderSide(color: AppColors.brand400),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            ),
          ),
        ],
      ),
    );
  }
}
