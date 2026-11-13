import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/pos_design.dart';
import '../../../models/store_settings.dart';
import 'pos_design_section.dart';
import 'settings_shell.dart';

/// The current look in one sentence, e.g. "Items as tiles, categories as
/// chips. Large text, small photos." Shown on the POS page's link here.
String posDesignSummary(PosDesign d) {
  final photos = d.imageSize == PosImageSize.none
      ? 'no photos'
      : '${d.imageSize.label.toLowerCase()} photos';
  return 'Items as ${d.itemStyle.label.toLowerCase()}, categories as '
      '${d.categoryStyle.label.toLowerCase()}. '
      '${d.textSize.label} text, $photos.';
}

/// Settings → POS → POS design: how the till's selling screen looks. The
/// choices sit on the left and a live preview, drawn by the till's own widgets
/// with the shop's own menu, on the right; every tap redraws it.
class PosDesignSettingsPage extends StatelessWidget {
  const PosDesignSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsAreaPage(
      title: 'POS design',
      builder: (s, discard) => _PosDesignForm(settings: s, onDiscard: discard),
    );
  }
}

class _PosDesignForm extends ConsumerStatefulWidget {
  const _PosDesignForm({required this.settings, required this.onDiscard});
  final StoreSettings settings;
  final VoidCallback onDiscard;

  @override
  ConsumerState<_PosDesignForm> createState() => _PosDesignFormState();
}

class _PosDesignFormState extends ConsumerState<_PosDesignForm>
    with SettingsAreaFormState {
  // The keys are written only once the look differs from what is stored: a
  // shop that never touched it keeps no keys, and absent means the original.
  late PosDesign _saved = widget.settings.posDesign;
  late PosDesign _design = widget.settings.posDesign;

  @override
  void initState() {
    super.initState();
    captureBaseline();
  }

  @override
  Map<String, Object?> buildPatch() => {
    if (_design != _saved) ..._design.toJson(),
  };

  @override
  void afterSave() => _saved = _design;

  @override
  Widget build(BuildContext context) {
    return SettingsSplitBody(
      intro:
          'How the selling screen looks on every till in this shop. Only the '
          'look changes: prices, the cart and checkout stay the same.',
      previewNote: 'Your own menu, drawn the way the till will draw it.',
      dirty: dirty,
      saving: saving,
      justSaved: justSaved,
      onSave: save,
      onDiscard: widget.onDiscard,
      controls: [
        SettingsSection(
          title: 'Look',
          children: [
            PosDesignControls(
              value: _design,
              showIntro: false,
              onChanged: (d) {
                _design = d;
                changed();
              },
            ),
          ],
        ),
      ],
      // A wide preview shows more items, so "tiles fit more" is visible.
      preview: (width) =>
          PosDesignPreview(design: _design, maxItems: width >= 520 ? 8 : 4),
    );
  }
}
