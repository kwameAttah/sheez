import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/app_config.dart';
import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/store_settings.dart';
import '../../auth/application/auth_controller.dart';
import '../../meal_programmes/data/meal_checkin.dart';
import '../../roles/data/roles_repository.dart';
import '../data/settings_repository.dart';

/// Settings: a menu of areas. The store's own details sit on top (they are
/// what people come here to fix most), then one card per area. Each card says
/// what is set right now, in a sentence, so most visits end without opening
/// anything — and a tap opens that area's own page with all its settings.
///
/// Every area page has a "← Settings" button back here
/// ([SettingsBackButton] in `settings_shell.dart`).
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  /// The menu is allowed wider than a form; past this it stops growing.
  static const double maxWidth = 1180;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(storeSettingsProvider);
    final isAdmin =
        ref.watch(authControllerProvider).valueOrNull?.user?.isAdmin ?? false;
    // The Meal programmes card shows only to a store that has the module and
    // to someone who may see it; its summary is the check-in method in use.
    final showMeals = ref.watch(mealProgrammesEntitledProvider) &&
        ref.watch(permissionsProvider).can('meal_programmes.view');
    final checkIn =
        showMeals ? ref.watch(checkInMethodProvider).valueOrNull : null;
    return Scaffold(
      body: AsyncValueView<StoreSettings>(
        value: settings,
        onRetry: () => ref.invalidate(storeSettingsProvider),
        data: (s) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 40),
          children: [
            Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: maxWidth),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 4, bottom: 16),
                      child: Text(
                        'Settings',
                        style: AppTypography.display(size: 26),
                      ),
                    ),
                    _StoreIdentityCard(settings: s),
                    const SizedBox(height: 16),
                    _AreaGrid(
                      areas: settingsAreas(
                        s,
                        isAdmin: isAdmin,
                        meals: showMeals,
                        mealCheckIn: checkIn?.label,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One card on the Settings menu.
class SettingsArea {
  const SettingsArea({
    required this.icon,
    required this.title,
    required this.description,
    required this.path,
    this.summary,
    this.swatch,
  });

  final IconData icon;
  final String title;
  final String description;
  final String path;

  /// What is set right now, as a sentence. Null when there is nothing short
  /// and true to say (a page of message templates has no one-line state).
  final String? summary;

  /// A colour shown before the summary (the storefront's brand colour).
  final Color? swatch;
}

/// The areas, in the order a shop reaches for them. Who sees what matches the
/// pages behind them: admin-only rows live inside the areas, so a non-admin
/// still gets the area with the parts they can use.
List<SettingsArea> settingsAreas(
  StoreSettings s, {
  required bool isAdmin,
  bool meals = false,
  String? mealCheckIn,
}) {
  final design = s.posDesign;
  final rate = _percent(s.taxRate);
  final symbol = s.currencySymbol.trim().isEmpty ? 'GH₵' : s.currencySymbol;
  final brand = _parseHex(s.primaryColor);
  final hasPhoto = (s.storefrontBackgroundUrl ?? '').isNotEmpty;

  final ingredients = switch (s.ingredientDeductionMode) {
    'FRACTIONAL' => ' Ingredients come off stock on each sale.',
    'PREPARATION' => ' Sales draw from cooked batches.',
    _ => '',
  };

  return [
    SettingsArea(
      icon: Icons.point_of_sale_rounded,
      title: 'POS',
      description:
          'The till: what the selling screen shows, how it looks, new-order '
          'alerts and the customer display.',
      path: '/settings/pos',
      summary:
          'Items as ${design.itemStyle.label.toLowerCase()}, categories as '
          '${design.categoryStyle.label.toLowerCase()}.'
          '${s.offlineModeEnabled ? ' Works offline.' : ''}',
    ),
    SettingsArea(
      icon: Icons.storefront_rounded,
      title: 'Storefront',
      description: isAdmin
          ? 'Your online store’s colour and welcome photo, ordering rules and '
                'terms.'
          : 'Your online store’s colour and welcome photo.',
      path: '/settings/storefront',
      summary:
          '${brand == null ? 'Standard colour' : 'Custom colour'}, '
          '${hasPhoto ? 'with a welcome photo' : 'no welcome photo'}.',
      swatch: brand ?? const Color(0xFFEE8420),
    ),
    const SettingsArea(
      icon: Icons.receipt_long_rounded,
      title: 'Receipts & printing',
      description: 'Printer type, paper size and what each receipt shows.',
      path: '/settings/receipt',
    ),
    SettingsArea(
      icon: Icons.percent_rounded,
      title: 'Tax & currency',
      description: 'The tax added at checkout and the currency on prices.',
      path: '/settings/tax',
      summary: s.taxEnabled
          ? '$rate% tax on every sale. Prices in $symbol.'
          : 'No tax added. Prices in $symbol.',
    ),
    SettingsArea(
      icon: Icons.inventory_2_rounded,
      title: 'Inventory & kitchen',
      description:
          'Stock tracking, how sales use ingredients, modifiers and recipes.',
      path: '/settings/inventory',
      summary:
          '${s.stockTrackingEnabled ? 'Stock is tracked.' : 'Stock isn’t tracked.'}'
          '$ingredients',
    ),
    if (meals)
      SettingsArea(
        icon: Icons.school_rounded,
        title: 'Meal programmes',
        description:
            'How people check in for a meal, who on your team can serve and '
            'check payments, slips by WhatsApp and your books.',
        path: '/settings/meal-programmes',
        summary: mealCheckIn == null ? null : 'Check-in: $mealCheckIn.',
      ),
    const SettingsArea(
      icon: Icons.sms_rounded,
      title: 'Customer notifications',
      description:
          'The messages customers get for orders, pre-orders, receipts and '
          'delivery.',
      path: '/settings/customer-notifications',
    ),
    SettingsArea(
      icon: Icons.account_balance_wallet_rounded,
      title: isAdmin ? 'Payments & billing' : 'Billing & wallet',
      description: isAdmin
          ? 'How customers pay, your payouts, your plan and your SMS wallet.'
          : 'Your plan, renewals and your SMS wallet.',
      path: '/settings/billing',
    ),
    SettingsArea(
      icon: Icons.shield_rounded,
      title: isAdmin ? 'Security & data' : 'App updates',
      description: isAdmin
          ? 'Password rules, the audit log, test data and app updates.'
          : 'The version you are running, and how to update.',
      path: '/settings/security',
      summary: isAdmin
          ? '${s.passwordExpiryDays > 0 ? 'Passwords expire every ${s.passwordExpiryDays} days.' : 'Passwords never expire.'}'
                ' Running v${AppConfig.appVersion}.'
          : 'Running v${AppConfig.appVersion}.',
    ),
  ];
}

String _percent(double v) =>
    v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

Color? _parseHex(String? hex) {
  if (hex == null) return null;
  final h = hex.trim().replaceFirst('#', '');
  if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(h)) return null;
  return Color(int.parse('FF$h', radix: 16));
}

// ─── The store's own card ───────────────────────────────────────────────────

class _StoreIdentityCard extends StatelessWidget {
  const _StoreIdentityCard({required this.settings});
  final StoreSettings settings;

  @override
  Widget build(BuildContext context) {
    final s = settings;
    final address = (s.address ?? '').trim();
    final phone = (s.phone ?? '').trim();
    final email = (s.email ?? '').trim();
    final logo = (s.logo ?? '').trim();

    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          s.name.trim().isEmpty ? 'Your store' : s.name,
          style: AppTypography.display(size: 24, height: 1.15),
        ),
        const SizedBox(height: 4),
        Text(
          address.isEmpty ? 'No address yet' : address,
          style: TextStyle(
            fontSize: 14,
            color: address.isEmpty
                ? AppColors.charcoal400
                : AppColors.charcoal600,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 18,
          runSpacing: 6,
          children: [
            _Contact(
              icon: Icons.call_outlined,
              text: phone.isEmpty ? 'No phone number yet' : phone,
              missing: phone.isEmpty,
            ),
            _Contact(
              icon: Icons.mail_outline_rounded,
              text: email.isEmpty ? 'No email yet' : email,
              missing: email.isEmpty,
            ),
          ],
        ),
      ],
    );

    final edit = OutlinedButton.icon(
      onPressed: () => context.go('/settings/store'),
      icon: const Icon(Icons.edit_outlined, size: 18),
      label: const Text('Edit store information'),
    );

    return AppCard(
      onTap: () => context.go('/settings/store'),
      padding: const EdgeInsets.all(20),
      child: LayoutBuilder(
        builder: (context, c) {
          final narrow = c.maxWidth < 560;
          final logoBox = _Logo(url: logo, size: narrow ? 60 : 76);
          if (narrow) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    logoBox,
                    const SizedBox(width: 14),
                    Expanded(child: details),
                  ],
                ),
                const SizedBox(height: 16),
                SizedBox(width: double.infinity, child: edit),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              logoBox,
              const SizedBox(width: 20),
              Expanded(child: details),
              const SizedBox(width: 16),
              edit,
            ],
          );
        },
      ),
    );
  }
}

class _Logo extends StatelessWidget {
  const _Logo({required this.url, required this.size});
  final String url;
  final double size;

  @override
  Widget build(BuildContext context) {
    const placeholder = Icon(
      Icons.storefront_outlined,
      color: AppColors.charcoal400,
    );
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: AppColors.cream100,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.cream200),
      ),
      clipBehavior: Clip.antiAlias,
      child: url.isEmpty
          ? placeholder
          : Image.network(
              url,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => placeholder,
            ),
    );
  }
}

class _Contact extends StatelessWidget {
  const _Contact({
    required this.icon,
    required this.text,
    required this.missing,
  });

  final IconData icon;
  final String text;
  final bool missing;

  @override
  Widget build(BuildContext context) {
    final color = missing ? AppColors.warning : AppColors.charcoal700;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            text,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.5,
              color: color,
              fontWeight: missing ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ],
    );
  }
}

// ─── The area cards ─────────────────────────────────────────────────────────

class _AreaGrid extends StatelessWidget {
  const _AreaGrid({required this.areas});
  final List<SettingsArea> areas;

  static const double gap = 16;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final cols = c.maxWidth >= 960
            ? 3
            : c.maxWidth >= 600
            ? 2
            : 1;
        if (cols == 1) {
          return Column(
            children: [
              for (var i = 0; i < areas.length; i++) ...[
                if (i > 0) const SizedBox(height: 12),
                _AreaCard(area: areas[i]),
              ],
            ],
          );
        }
        // Side by side, cards share a minimum height so a row reads as one
        // even when one card has no summary; a card that needs more simply
        // grows. (Not IntrinsicHeight: on web it under-measures this text and
        // clipped the last line of some cards.)
        final rows = <Widget>[];
        for (var i = 0; i < areas.length; i += cols) {
          final slice = areas.skip(i).take(cols).toList();
          if (rows.isNotEmpty) rows.add(const SizedBox(height: gap));
          rows.add(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var j = 0; j < cols; j++) ...[
                  if (j > 0) const SizedBox(width: gap),
                  Expanded(
                    child: j < slice.length
                        ? _AreaCard(area: slice[j], minHeight: 196)
                        : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          );
        }
        return Column(children: rows);
      },
    );
  }
}

class _AreaCard extends StatelessWidget {
  const _AreaCard({required this.area, this.minHeight = 0});
  final SettingsArea area;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    final summary = area.summary;
    return Semantics(
      button: true,
      label: area.title,
      child: AppCard(
        onTap: () => context.go(area.path),
        padding: const EdgeInsets.fromLTRB(18, 18, 14, 16),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: minHeight),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: AppColors.brand50,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(area.icon, size: 22, color: AppColors.brand600),
                  ),
                  const Spacer(),
                  const Icon(
                    Icons.chevron_right_rounded,
                    color: AppColors.charcoal300,
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(area.title, style: AppTypography.display(size: 19)),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: Text(
                  area.description,
                  style: const TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: AppColors.charcoal500,
                  ),
                ),
              ),
              if (summary != null) ...[
                const SizedBox(height: 14),
                Container(height: 1, color: AppColors.cream200),
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (area.swatch != null) ...[
                      Container(
                        width: 14,
                        height: 14,
                        margin: const EdgeInsets.only(top: 2, right: 8),
                        decoration: BoxDecoration(
                          color: area.swatch,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.black12),
                        ),
                      ),
                    ],
                    Expanded(
                      child: Text(
                        summary,
                        style: const TextStyle(
                          fontSize: 13,
                          height: 1.35,
                          fontWeight: FontWeight.w500,
                          color: AppColors.charcoal800,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
