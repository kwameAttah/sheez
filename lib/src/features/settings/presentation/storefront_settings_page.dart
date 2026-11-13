import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/store_settings.dart';
import '../../auth/application/auth_controller.dart';
import '../../custom_domain/presentation/custom_domain_card.dart';
import '../../roles/data/roles_repository.dart';
import 'settings_fields.dart';
import 'settings_shell.dart';

/// Settings → Storefront: how the public online store looks, plus the pages
/// that set its ordering rules and terms.
class StorefrontSettingsPage extends StatelessWidget {
  const StorefrontSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsAreaPage(
      title: 'Storefront',
      builder: (s, discard) => _StorefrontForm(settings: s, onDiscard: discard),
    );
  }
}

class _StorefrontForm extends ConsumerStatefulWidget {
  const _StorefrontForm({required this.settings, required this.onDiscard});
  final StoreSettings settings;
  final VoidCallback onDiscard;

  @override
  ConsumerState<_StorefrontForm> createState() => _StorefrontFormState();
}

class _StorefrontFormState extends ConsumerState<_StorefrontForm>
    with SettingsAreaFormState {
  // '#RRGGBB', or null for the standard look.
  late String? _primaryColor = widget.settings.primaryColor;
  // Welcome-screen background image URL, or null for none.
  late String? _bgUrl = widget.settings.storefrontBackgroundUrl;

  @override
  void initState() {
    super.initState();
    captureBaseline();
  }

  @override
  Map<String, Object?> buildPatch() => {
    'primaryColor': _primaryColor,
    'storefrontBackgroundUrl': _bgUrl,
  };

  @override
  Widget build(BuildContext context) {
    final isAdmin =
        ref.watch(authControllerProvider).valueOrNull?.user?.isAdmin ?? false;
    final canDesign = ref.watch(permissionsProvider).can('public_links.view');

    final links = <Widget>[
      if (canDesign)
        const SettingsLinkTile(
          icon: Icons.dashboard_customize_rounded,
          title: 'Design and menu',
          subtitle:
              'Layout, featured items and the menu customers see (Online store)',
          path: '/public-links',
        ),
      if (isAdmin) ...const [
        SettingsLinkTile(
          icon: Icons.shopping_bag_rounded,
          title: 'Online ordering',
          subtitle: 'Order form fields and branch routing for the public page',
          path: '/settings/online-ordering',
        ),
        SettingsLinkTile(
          icon: Icons.policy_rounded,
          title: 'Terms & refund policy',
          subtitle: 'Shown at checkout; customers accept it before they pay',
          path: '/settings/terms',
        ),
      ],
    ];

    return SettingsAreaBody(
      intro:
          'How your online store looks to customers. The menu and its layout '
          'are set in Online store.',
      dirty: dirty,
      saving: saving,
      justSaved: justSaved,
      onSave: save,
      onDiscard: widget.onDiscard,
      children: [
        SettingsSection(
          title: 'Brand colour',
          children: [
            const SizedBox(height: 4),
            BrandColorField(
              initial: _primaryColor,
              onChanged: (v) {
                _primaryColor = v;
                changed();
              },
            ),
          ],
        ),
        SettingsSection(
          title: 'Welcome photo',
          children: [
            const SizedBox(height: 4),
            StorefrontBackgroundField(
              initial: _bgUrl,
              onChanged: (v) {
                _bgUrl = v;
                changed();
              },
            ),
          ],
        ),
        if (links.isNotEmpty)
          // The custom-domain card brings its own top gap and hides itself
          // unless the store is entitled to one, so it rides in this slot.
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsSection(
                title: 'More for your online store',
                children: links,
              ),
              if (isAdmin) const CustomDomainCard(),
            ],
          ),
      ],
    );
  }
}
