import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../auth/application/auth_controller.dart';
import '../../settings/data/settings_repository.dart';
import '../data/publiclinks_repository.dart';

/// Admin control for which action cards the public `/order/:slug` storefront
/// shows customers (Place Order / Give Feedback / Gift Packages), with a live
/// preview of the customer "Welcome!" screen.
///
/// Reads the current toggles + platform entitlement from
/// `storefrontOptionsProvider`; persists via the shared settings repository
/// (`PUT /api/settings`). Feedback/Gift can only be turned on if the tenant is
/// entitled to them at the platform level — otherwise the switch is disabled.
class StorefrontOptionsCard extends ConsumerWidget {
  const StorefrontOptionsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final options = ref.watch(storefrontOptionsProvider);
    return options.when(
      data: (o) => _OptionsEditor(options: o),
      loading: () => const AppCard(
        child: SizedBox(
          height: 180,
          child: Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
        ),
      ),
      error: (e, _) => AppCard(
        child: Row(
          children: [
            const Icon(Icons.error_outline_rounded, color: AppColors.danger),
            const SizedBox(width: 12),
            const Expanded(
              child: Text("Couldn't load storefront options."),
            ),
            TextButton(
              onPressed: () => ref.invalidate(storefrontOptionsProvider),
              child: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }
}

class _OptionsEditor extends ConsumerStatefulWidget {
  const _OptionsEditor({required this.options});
  final StorefrontOptions options;

  @override
  ConsumerState<_OptionsEditor> createState() => _OptionsEditorState();
}

class _OptionsEditorState extends ConsumerState<_OptionsEditor> {
  late bool _ordering = widget.options.ordering.show;
  late bool _feedback = widget.options.feedback.show;
  late bool _gift = widget.options.gift.show;
  late bool _buckets = widget.options.buckets.show;
  late bool _welcome = widget.options.welcome.show;
  bool _saving = false;

  bool get _dirty =>
      _ordering != widget.options.ordering.show ||
      _feedback != widget.options.feedback.show ||
      _gift != widget.options.gift.show ||
      _buckets != widget.options.buckets.show ||
      _welcome != widget.options.welcome.show;

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await ref.read(settingsRepositoryProvider).update({
        'publicShowOrdering': _ordering,
        'publicShowFeedback': _feedback,
        'publicShowGift': _gift,
        'publicShowBuckets': _buckets,
        'publicShowWelcome': _welcome,
      });
      ref.invalidate(storefrontOptionsProvider);
      ref.invalidate(storeSettingsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Storefront options saved.')),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin =
        ref.watch(authControllerProvider).valueOrNull?.user?.isAdmin ?? false;
    final canEdit = isAdmin && !_saving;

    // Effective customer-facing visibility = the store's toggle AND platform
    // entitlement (ordering is always entitled).
    final showOrder = _ordering;
    final showFeedback = _feedback && widget.options.feedback.entitled;
    final showGift = _gift && widget.options.gift.entitled;
    final showBuckets = _buckets && widget.options.buckets.entitled;
    // Same rule as the storefront (PublicFeatures.opensOnMenu): with Place Order
    // off there is no menu to open on, so the welcome screen stays.
    final opensOnMenu = !_welcome && _ordering;
    // Feedback / gifts / buckets exist only as cards on the welcome screen.
    const onlyOnWelcome = 'Only offered on the welcome screen, which is off.';

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.sage50,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.storefront_rounded,
                    color: AppColors.sage600, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('What customers see',
                        style: AppTypography.display(size: 18)),
                    const Text(
                      'Choose your storefront welcome screen and the actions on it.',
                      style:
                          TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Live preview of the customer welcome screen.
          _PreviewFrame(
            showOrder: showOrder,
            showFeedback: showFeedback,
            showGift: showGift,
            showBuckets: showBuckets,
            opensOnMenu: opensOnMenu,
          ),
          const SizedBox(height: 16),

          // Toggles.
          _OptionSwitch(
            title: 'Welcome screen',
            subtitle: _welcome
                ? 'Customers start here, then tap Place Order for your menu.'
                : 'Customers open straight on your menu. This screen and its '
                    'actions are not shown.',
            value: _welcome,
            enabled: canEdit,
            onChanged: (v) => setState(() => _welcome = v),
          ),
          _OptionSwitch(
            title: 'Place Order',
            subtitle: 'Customers browse the menu and place an order.',
            value: _ordering,
            enabled: canEdit,
            onChanged: (v) => setState(() => _ordering = v),
          ),
          _OptionSwitch(
            title: 'Give Feedback',
            subtitle: !widget.options.feedback.entitled
                ? 'Not available on your plan — contact support.'
                : opensOnMenu
                    ? onlyOnWelcome
                    : 'Customers can share their experience.',
            value: widget.options.feedback.entitled && _feedback,
            enabled: canEdit && widget.options.feedback.entitled && !opensOnMenu,
            onChanged: (v) => setState(() => _feedback = v),
          ),
          _OptionSwitch(
            title: 'Gift Packages',
            subtitle: !widget.options.gift.entitled
                ? 'Not available on your plan — contact support.'
                : opensOnMenu
                    ? onlyOnWelcome
                    : 'Customers can send curated gift packages.',
            value: widget.options.gift.entitled && _gift,
            enabled: canEdit && widget.options.gift.entitled && !opensOnMenu,
            onChanged: (v) => setState(() => _gift = v),
          ),
          _OptionSwitch(
            title: 'Soups & Stew Buckets',
            subtitle: !widget.options.buckets.entitled
                ? 'Not available on your plan — contact support.'
                : opensOnMenu
                    ? onlyOnWelcome
                    : 'Show your Soups & Stew Buckets on your storefront.',
            value: widget.options.buckets.entitled && _buckets,
            enabled: canEdit && widget.options.buckets.entitled && !opensOnMenu,
            onChanged: (v) => setState(() => _buckets = v),
          ),

          const SizedBox(height: 8),
          if (!isAdmin)
            const Text(
              'Only admins can change storefront options.',
              style: TextStyle(fontSize: 12, color: AppColors.charcoal400),
            )
          else
            SizedBox(
              width: double.infinity,
              height: 48,
              child: FilledButton.icon(
                onPressed: (_dirty && !_saving) ? _save : null,
                icon: _saving
                    ? const SizedBox(
                        height: 18,
                        width: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.2, color: Colors.white))
                    : const Icon(Icons.save_rounded, size: 18),
                label: Text(_saving ? 'Saving…' : 'Save changes'),
              ),
            ),
        ],
      ),
    );
  }
}

/// A single storefront-option toggle row. Disabled rows (no entitlement / not
/// admin) render greyed and non-interactive.
class _OptionSwitch extends StatelessWidget {
  const _OptionSwitch({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.enabled,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: enabled ? AppColors.charcoal900 : AppColors.charcoal400,
          )),
      subtitle: Text(subtitle,
          style: const TextStyle(fontSize: 12, color: AppColors.charcoal500)),
      value: value,
      activeThumbColor: AppColors.brand500,
      onChanged: enabled ? onChanged : null,
    );
  }
}

/// A phone-framed mock of the customer "Welcome!" screen, showing exactly the
/// action tiles that the current toggles + entitlement would surface.
class _PreviewFrame extends StatelessWidget {
  const _PreviewFrame({
    required this.showOrder,
    required this.showFeedback,
    required this.showGift,
    required this.showBuckets,
    this.opensOnMenu = false,
  });

  final bool showOrder;
  final bool showFeedback;
  final bool showGift;
  final bool showBuckets;

  /// The welcome screen is off: customers skip it and land on the menu.
  final bool opensOnMenu;

  @override
  Widget build(BuildContext context) {
    final tiles = <Widget>[
      if (showOrder)
        const _PreviewTile(
          icon: Icons.shopping_bag_rounded,
          label: 'Place Order',
          a: AppColors.brand400,
          b: AppColors.brand600,
        ),
      if (showBuckets)
        const _PreviewTile(
          icon: Icons.soup_kitchen_rounded,
          label: 'Soups & Stews',
          a: Color(0xFF7BA23F),
          b: Color(0xFF4D7C0F),
        ),
      if (showGift)
        const _PreviewTile(
          icon: Icons.card_giftcard_rounded,
          label: 'Gift Packages',
          a: Color(0xFF9B6BD6),
          b: Color(0xFF7A3FC0),
        ),
      if (showFeedback)
        const _PreviewTile(
          icon: Icons.chat_bubble_outline_rounded,
          label: 'Give Feedback',
          a: AppColors.sage400,
          b: AppColors.sage600,
        ),
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
      decoration: BoxDecoration(
        color: AppColors.cream100,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.cream300),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.visibility_outlined,
                  size: 13, color: AppColors.charcoal400),
              const SizedBox(width: 5),
              Text('LIVE PREVIEW',
                  style: TextStyle(
                    fontSize: 10,
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w700,
                    color: AppColors.charcoal400,
                  )),
            ],
          ),
          const SizedBox(height: 14),
          if (opensOnMenu) ...[
            const Icon(Icons.restaurant_menu_rounded,
                size: 30, color: AppColors.brand500),
            const SizedBox(height: 8),
            Text('Opens straight on your menu',
                textAlign: TextAlign.center,
                style: AppTypography.display(size: 20)),
            const SizedBox(height: 4),
            const Text('Customers skip the welcome screen.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500)),
          ] else ...[
            Text('Welcome!', style: AppTypography.display(size: 22)),
            const SizedBox(height: 2),
            const Text('What would you like to do?',
                style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500)),
            const SizedBox(height: 16),
            if (tiles.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  "This store isn't taking online actions right now.",
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: AppColors.charcoal400),
                ),
              )
            else
              Wrap(
                spacing: 14,
                runSpacing: 14,
                alignment: WrapAlignment.center,
                children: tiles,
              ),
          ],
        ],
      ),
    );
  }
}

class _PreviewTile extends StatelessWidget {
  const _PreviewTile({
    required this.icon,
    required this.label,
    required this.a,
    required this.b,
  });

  final IconData icon;
  final String label;
  final Color a;
  final Color b;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 92,
      child: Column(
        children: [
          Container(
            width: 88,
            height: 72,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.cream200),
            ),
            alignment: Alignment.center,
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [a, b],
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: Colors.white, size: 22),
            ),
          ),
          const SizedBox(height: 6),
          Text(label,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: AppColors.charcoal700)),
        ],
      ),
    );
  }
}
