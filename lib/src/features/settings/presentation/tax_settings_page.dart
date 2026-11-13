import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/store_settings.dart';
import 'settings_shell.dart';

/// Settings → Tax & currency.
class TaxSettingsPage extends StatelessWidget {
  const TaxSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsAreaPage(
      title: 'Tax & currency',
      builder: (s, discard) => _TaxForm(settings: s, onDiscard: discard),
    );
  }
}

class _TaxForm extends ConsumerStatefulWidget {
  const _TaxForm({required this.settings, required this.onDiscard});
  final StoreSettings settings;
  final VoidCallback onDiscard;

  @override
  ConsumerState<_TaxForm> createState() => _TaxFormState();
}

class _TaxFormState extends ConsumerState<_TaxForm> with SettingsAreaFormState {
  late final _symbol = TextEditingController(
    text: widget.settings.currencySymbol,
  );
  late final _taxRate = TextEditingController(
    text: widget.settings.taxRate.toString(),
  );
  late bool _taxEnabled = widget.settings.taxEnabled;

  @override
  void initState() {
    super.initState();
    _symbol.addListener(changed);
    _taxRate.addListener(changed);
    captureBaseline();
  }

  @override
  void dispose() {
    _symbol.dispose();
    _taxRate.dispose();
    super.dispose();
  }

  @override
  Map<String, Object?> buildPatch() => {
    'currencySymbol': _symbol.text.trim(),
    'taxRate': double.tryParse(_taxRate.text.trim()) ?? 0,
    'taxEnabled': _taxEnabled,
  };

  @override
  Widget build(BuildContext context) {
    return SettingsAreaBody(
      intro:
          'The currency shown on prices and receipts, and the tax added to a '
          'sale at checkout.',
      dirty: dirty,
      saving: saving,
      justSaved: justSaved,
      onSave: save,
      onDiscard: widget.onDiscard,
      children: [
        SettingsSection(
          title: 'Currency',
          children: [
            SettingsTextField(
              label: 'Currency symbol',
              controller: _symbol,
              helper: 'Shown before every price, for example GH₵.',
            ),
          ],
        ),
        SettingsSection(
          title: 'Tax',
          children: [
            SettingsSwitch(
              title: 'Charge tax on sales',
              value: _taxEnabled,
              onChanged: (v) {
                _taxEnabled = v;
                changed();
              },
            ),
            SettingsTextField(
              label: 'Tax rate (%)',
              controller: _taxRate,
              keyboard: const TextInputType.numberWithOptions(decimal: true),
            ),
          ],
        ),
      ],
    );
  }
}
