import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:foodbase_mobile/src/core/feature_flags/feature_flags_provider.dart';
import 'package:foodbase_mobile/src/core/theme/app_theme.dart';
import 'package:foodbase_mobile/src/features/auth/application/auth_controller.dart';
import 'package:foodbase_mobile/src/features/custom_domain/data/custom_domain_repository.dart';
import 'package:foodbase_mobile/src/features/pos/data/pos_repository.dart';
import 'package:foodbase_mobile/src/features/roles/data/roles_repository.dart';
import 'package:foodbase_mobile/src/features/settings/data/settings_repository.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/billing_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/inventory_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/pos_design_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/pos_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/security_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/settings_shell.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/store_info_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/storefront_settings_page.dart';
import 'package:foodbase_mobile/src/features/settings/presentation/tax_settings_page.dart';
import 'package:foodbase_mobile/src/models/enums.dart';
import 'package:foodbase_mobile/src/models/store_settings.dart';
import 'package:foodbase_mobile/src/models/user.dart';
import 'package:go_router/go_router.dart';

/// Local screenshots of Settings (the menu and every area page) with sample
/// data and no backend:
///
///   flutter build web -t tool/settings_preview_main.dart -o <dir>
///   …/index.html#/settings            (the menu)
///   …/index.html#/settings/pos        (an area)
///   ?role=manager                     (a non-admin's view)
///   ?phone=0                          (a store with no phone number)

const _settings = <String, dynamic>{
  'id': 'store',
  'name': 'Crispy Crust',
  'address': 'North Legon-Abobga',
  'phone': '0546048769',
  'email': 'natalie@crispy-crust.com',
  'currencySymbol': 'GH₵',
  'taxRate': 15,
  'taxEnabled': true,
  'primaryColor': '#C0492F',
  'stockTrackingEnabled': true,
  'ingredientDeductionMode': 'FRACTIONAL',
  'offlineModeEnabled': true,
  'posOnlineOrderSound': true,
  'passwordExpiryDays': 90,
  'wifiName': 'CrispyGuest',
};

class _Repo implements SettingsRepository {
  _Repo(this._s);
  Map<String, dynamic> _s;

  @override
  Future<StoreSettings> get() async => StoreSettings.fromJson(_s);

  @override
  Future<StoreSettings> update(Map<String, dynamic> patch) async {
    await Future<void>.delayed(const Duration(milliseconds: 400));
    _s = {..._s, ...patch};
    return StoreSettings.fromJson(_s);
  }

  @override
  Future<StoreSettings> uploadLogo(String logo) async =>
      StoreSettings.fromJson(_s);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SignedIn extends AuthController {
  _SignedIn(this.role);
  final UserRole role;

  @override
  Future<AuthState> build() async => AuthState(
    user: User(
      id: 'u1',
      email: 'owner@example.com',
      name: 'Owner',
      role: role,
      isActive: true,
    ),
    tenant: const TenantInfo(id: 't1', name: 'Crispy Crust', slug: 'crispy'),
  );
}

void main() {
  final q = Uri.base.queryParameters;
  final role = q['role'] == 'manager' ? UserRole.manager : UserRole.owner;
  final repo = _Repo({..._settings, if (q['phone'] == '0') 'phone': ''});

  GoRoute area(String path, Widget page) => GoRoute(
    path: path,
    onExit: confirmLeaveSettingsArea,
    pageBuilder: (_, __) => NoTransitionPage(child: page),
  );

  final router = GoRouter(
    initialLocation: '/settings',
    routes: [
      GoRoute(
        path: '/settings',
        pageBuilder: (_, __) => const NoTransitionPage(child: SettingsPage()),
      ),
      area('/settings/store', const StoreInfoSettingsPage()),
      area('/settings/storefront', const StorefrontSettingsPage()),
      area('/settings/pos', const PosSettingsPage()),
      area('/settings/pos/design', const PosDesignSettingsPage()),
      area('/settings/tax', const TaxSettingsPage()),
      area('/settings/inventory', const InventorySettingsPage()),
      area('/settings/billing', const BillingSettingsPage()),
      area('/settings/security', const SecuritySettingsPage()),
    ],
  );

  final isAdmin = role == UserRole.owner;
  runApp(
    ProviderScope(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(repo),
        authControllerProvider.overrideWith(() => _SignedIn(role)),
        permissionsProvider.overrideWithValue(
          Permissions(isAdmin: isAdmin, keys: const {'public_links.view'}),
        ),
        featureFlagsProvider.overrideWith(
          (ref) async => const <String, bool>{},
        ),
        customDomainProvider.overrideWith((ref) async => null),
        posCatalogProvider.overrideWith((ref) async => const []),
        posCategoriesProvider.overrideWith((ref) async => const []),
      ],
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        routerConfig: router,
      ),
    ),
  );
}
