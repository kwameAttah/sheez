import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/store_settings.dart';
import 'settings_fields.dart';
import 'settings_shell.dart';

/// Settings → Store information: who the store is and how to reach it.
class StoreInfoSettingsPage extends StatelessWidget {
  const StoreInfoSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsAreaPage(
      title: 'Store information',
      builder: (s, discard) => _StoreInfoForm(settings: s, onDiscard: discard),
    );
  }
}

class _StoreInfoForm extends ConsumerStatefulWidget {
  const _StoreInfoForm({required this.settings, required this.onDiscard});
  final StoreSettings settings;
  final VoidCallback onDiscard;

  @override
  ConsumerState<_StoreInfoForm> createState() => _StoreInfoFormState();
}

class _StoreInfoFormState extends ConsumerState<_StoreInfoForm>
    with SettingsAreaFormState {
  late final _name = TextEditingController(text: widget.settings.name);
  late final _address = TextEditingController(
    text: widget.settings.address ?? '',
  );
  late final _phone = TextEditingController(text: widget.settings.phone ?? '');
  late final _email = TextEditingController(text: widget.settings.email ?? '');
  late final _wifiName = TextEditingController(
    text: widget.settings.wifiName ?? '',
  );
  late final _wifiPassword = TextEditingController(
    text: widget.settings.wifiPassword ?? '',
  );
  late String? _logoUrl = widget.settings.logo;

  List<TextEditingController> get _controllers => [
    _name,
    _address,
    _phone,
    _email,
    _wifiName,
    _wifiPassword,
  ];

  @override
  void initState() {
    super.initState();
    for (final c in _controllers) {
      c.addListener(changed);
    }
    captureBaseline();
  }

  @override
  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Map<String, Object?> buildPatch() => {
    'name': _name.text.trim(),
    'address': _address.text.trim(),
    'phone': _phone.text.trim(),
    'email': _email.text.trim(),
    'logo': _logoUrl,
    'wifiName': _wifiName.text.trim(),
    'wifiPassword': _wifiPassword.text.trim(),
  };

  @override
  Widget build(BuildContext context) {
    return SettingsAreaBody(
      intro:
          'How your store is named and reached. These details appear on '
          'receipts, the customer display and your online store.',
      dirty: dirty,
      saving: saving,
      justSaved: justSaved,
      onSave: save,
      onDiscard: widget.onDiscard,
      children: [
        SettingsSection(
          title: 'Store details',
          children: [
            SettingsTextField(label: 'Store name', controller: _name),
            SettingsTextField(label: 'Address', controller: _address),
            SettingsTextField(
              label: 'Phone',
              controller: _phone,
              keyboard: TextInputType.phone,
              helper:
                  'Customers call this number, and it is where we text you '
                  'about your subscription.',
            ),
            SettingsTextField(
              label: 'Email',
              controller: _email,
              keyboard: TextInputType.emailAddress,
            ),
          ],
        ),
        SettingsSection(
          title: 'Logo',
          children: [
            const SizedBox(height: 4),
            StoreLogoField(
              initial: _logoUrl,
              onChanged: (v) {
                _logoUrl = v;
                changed();
              },
              onSaved: (v) => acceptSaved('logo', v),
            ),
          ],
        ),
        SettingsSection(
          title: 'Customer Wi-Fi',
          description:
              'Printed on receipts once you turn on the “Wi-Fi password” block '
              'in Receipts & printing. Leave blank to hide it.',
          children: [
            SettingsTextField(
              label: 'Network name (optional)',
              controller: _wifiName,
            ),
            SettingsTextField(
              label: 'Wi-Fi password',
              controller: _wifiPassword,
            ),
          ],
        ),
      ],
    );
  }
}
