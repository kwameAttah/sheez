import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/config/app_config.dart';
import '../features/apply/presentation/apply_page.dart';
import '../features/renew/presentation/renew_page.dart';
import '../features/auth/application/auth_controller.dart';
import '../features/system/application/acting_tenant_controller.dart';
import '../models/enums.dart';
import '../features/auth/presentation/change_password_page.dart';
import '../features/audit/application/page_view_auditor.dart';
import '../features/audit/presentation/audit_page.dart';
import '../features/auth/presentation/login_page.dart';
import '../features/categories/presentation/categories_page.dart';
import '../features/coupons/presentation/coupons_page.dart';
import '../features/credits/presentation/credits_page.dart';
import '../features/customers/presentation/customers_page.dart';
import '../features/customers/presentation/customer_group_detail_page.dart';
import '../features/customers/presentation/customer_groups_page.dart';
import '../features/customers/presentation/deleted_customers_page.dart';
import '../features/dashboard/presentation/dashboard_page.dart';
import '../features/data_management/presentation/data_management_page.dart';
import '../features/delivery/presentation/delivery_page.dart';
import '../features/delivery/presentation/delivery_order_create_page.dart';
import '../features/feedback/presentation/feedback_page.dart';
import '../features/feedback/presentation/feedback_form_editor_page.dart';
import '../features/finance/presentation/budgets_page.dart';
import '../features/finance/presentation/daily_cash_page.dart';
import '../features/finance/presentation/expenses_page.dart';
import '../core/feature_flags/feature_module_gate.dart';
import '../features/finance/presentation/finance_module_gate.dart';
import '../features/finance/presentation/vendors_page.dart';
import '../features/accounting/presentation/accounting_overview_page.dart';
import '../features/accounting/presentation/approvals_page.dart';
import '../features/accounting/presentation/bill_editor_page.dart';
import '../features/accounting/presentation/supplier_bills_page.dart';
import '../features/accounting/presentation/stock_value_page.dart';
import '../features/accounting/presentation/accounting_settings_page.dart';
import '../features/accounting/presentation/chart_of_accounts_page.dart';
import '../features/accounting/presentation/general_ledger_page.dart';
import '../features/accounting/presentation/journal_editor_page.dart';
import '../features/accounting/presentation/journals_page.dart';
import '../features/accounting/presentation/trial_balance_page.dart';
import '../features/gifts/presentation/gifts_page.dart';
import '../features/pre_orders/presentation/pre_orders_module_gate.dart';
import '../features/pre_orders/presentation/pre_orders_orders_page.dart';
import '../features/pre_orders/presentation/pre_orders_links_page.dart';
import '../features/pre_orders/presentation/pre_orders_menus_page.dart';
import '../features/pre_orders/presentation/pre_orders_dishes_page.dart';
import '../features/pre_orders/presentation/pre_orders_settings_page.dart';
import '../features/publiclinks/presentation/custom_menu_page.dart';
import '../features/publiclinks/presentation/publiclinks_page.dart';
import '../features/publiclinks/presentation/storefront_showcase_page.dart';
import '../features/reports/presentation/customers_report_page.dart';
import '../features/reports/presentation/kitchen_report_page.dart';
import '../features/reports/presentation/payments_report_page.dart';
import '../features/reports/presentation/performance_report_page.dart';
import '../features/reports/presentation/product_sales_report_page.dart';
import '../features/reports/presentation/shift_report_page.dart';
import '../features/reports/presentation/stock_report_page.dart';
import '../features/roles/presentation/roles_page.dart';
import '../features/sms/presentation/sms_page.dart';
import '../features/whatsapp_inbox/presentation/whatsapp_inbox_page.dart';
import '../features/meal_programmes/presentation/meal_programmes_page.dart';
import '../features/meal_programmes/presentation/programme_page.dart';
import '../features/meal_programmes/presentation/serving_page.dart';
import '../features/meal_programmes/presentation/meal_payments_page.dart';
import '../features/meal_programmes/presentation/company_pages.dart';
import '../features/meal_programmes/presentation/check_in_pages.dart';
import '../features/meal_programmes/presentation/meal_dashboard_page.dart';
import '../features/meal_programmes/presentation/meal_reports_page.dart';
import '../features/meal_programmes/presentation/meal_parents_page.dart';
import '../features/meal_programmes/presentation/qr_cards_page.dart';
import '../features/meal_programmes/presentation/meal_order_page.dart';
import '../features/sms/presentation/campaign_report_page.dart';
import '../features/users/presentation/users_page.dart';
import '../features/abandoned_checkouts/presentation/abandoned_checkouts_page.dart';
import '../features/inventory/presentation/inventory_page.dart';
import '../features/kds/presentation/kds_page.dart';
import '../features/kitchen/presentation/kitchen_page.dart';
import '../features/media/presentation/media_gallery_page.dart';
import '../features/pos/presentation/pos_page.dart';
import '../features/products/presentation/products_page.dart';
import '../features/sales/presentation/sales_page.dart';
import '../features/branches/presentation/branch_comparison_page.dart';
import '../features/settings/presentation/receipt_settings_page.dart';
import '../features/settings/presentation/customer_notifications_page.dart';
import '../features/settings/presentation/meal_programmes_settings_page.dart';
import '../features/settings/presentation/online_ordering_settings_page.dart';
import '../features/settings/presentation/storefront_terms_settings_page.dart';
import '../features/store_credit/presentation/store_credit_page.dart';
import '../features/settings/presentation/payment_settings_page.dart';
import '../features/payouts/presentation/payout_settings_page.dart';
import '../features/settings/presentation/settings_page.dart';
import '../features/settings/presentation/billing_settings_page.dart';
import '../features/settings/presentation/inventory_settings_page.dart';
import '../features/settings/presentation/pos_settings_page.dart';
import '../features/settings/presentation/pos_design_settings_page.dart';
import '../features/settings/presentation/security_settings_page.dart';
import '../features/settings/presentation/settings_shell.dart';
import '../features/settings/presentation/store_info_settings_page.dart';
import '../features/settings/presentation/storefront_settings_page.dart';
import '../features/settings/presentation/tax_settings_page.dart';
import '../features/subscription/presentation/subscription_page.dart';
import '../features/wallet/presentation/wallet_page.dart';
import '../features/splash/presentation/splash_page.dart';
import '../features/storefront/presentation/storefront_page.dart';
import '../features/pre_order/presentation/pre_order_page.dart';
import '../features/tables/presentation/tables_page.dart';
import '../features/shell/presentation/app_shell.dart';
import '../features/offline/presentation/connection_required_screen.dart';
import '../features/system/presentation/branches_page.dart';
import '../features/system/presentation/custom_domain_page.dart';
import '../features/system/presentation/devices_page.dart';
import '../features/system/presentation/marketplace_page.dart';
import '../features/system/presentation/feature_flags_page.dart';
import '../features/system/presentation/lead_form_page.dart';
import '../features/system/presentation/leads_page.dart';
import '../features/system/presentation/media_library_page.dart';
import '../features/system/presentation/payouts_page.dart';
import '../features/system/presentation/staff_page.dart';
import '../features/system/presentation/sms_wallet_page.dart';
import '../features/system/presentation/subscription_page.dart' as sys_sub;
import '../features/system/presentation/support_login_page.dart';
import '../features/system/presentation/system_console_page.dart';
import '../features/system_update/presentation/mandatory_update_screen.dart';

/// The app router. Its redirect guard is the analogue of the web app's
/// `ProtectedRoute`, driven by [authControllerProvider] (itself fed by Firebase
/// `authStateChanges`). The router refreshes whenever auth state changes.
final goRouterProvider = Provider<GoRouter>((ref) {
  final notifier = ValueNotifier<int>(0);
  ref.listen(authControllerProvider, (_, __) => notifier.value++);
  // Platform staff routing depends on the acting-tenant session (support
  // sessions open the tenant app up; ending one confines back to /system), so
  // the guard must re-evaluate when it starts/stops/restores.
  ref.listen(actingTenantControllerProvider, (_, __) => notifier.value++);
  ref.onDispose(notifier.dispose);

  return GoRouter(
    // go_router maps the platform's default `/` route to initialLocation. On
    // web the bare root shows the public storefront, so point it at `/`; native
    // apps keep cold-starting into the splash → auth flow.
    initialLocation: kIsWeb ? '/' : '/splash',
    refreshListenable: notifier,
    redirect: (context, state) {
      // The splash screen owns leaving itself (see SplashPage); never bounce it.
      if (state.matchedLocation == '/splash') return null;

      final loc = state.matchedLocation;
      // Public storefront (/order/:slug) is unauthenticated and must render
      // immediately — never gate it behind the splash or login.
      if (loc.startsWith('/order')) return null;
      // Link-only pre-ordering (/p/:slug/:token) is also public + deep-linkable.
      // Trailing slash is deliberate so it never matches /products, /pos,
      // /pre-orders, /public-links, /payments, etc.
      if (loc.startsWith('/p/')) return null;
      // Store application (/apply/:token) — public, and must render for a
      // signed-in user too: platform staff open a prospect's link to check what
      // the shop actually sees.
      if (loc.startsWith('/apply/')) return null;
      // Subscription renewal (/renew/:token) — the link in the grace-period
      // SMS. Public, and must render for a signed-in user too: the owner who
      // taps it may already have a session, and bouncing them to their
      // dashboard would lose the very payment we texted them about.
      if (loc.startsWith('/renew/')) return null;
      // An employee's own meal-ordering page: public, the link is the key.
      if (loc.startsWith('/meal-order/')) return null;
      final onRoot = loc == '/';

      final auth = ref.read(authControllerProvider);
      // While the first auth resolution is in flight (persisted session being
      // restored), hold on the splash instead of flashing /login, and remember
      // where we were headed so the splash can return there once auth resolves.
      // Exception: the storefront at the root (`/`) is public, so render it
      // immediately rather than gating it behind the splash — but NOT on a
      // custom domain, where the root holds on the splash and resolves to
      // /login or /dashboard.
      if (auth.isLoading && !auth.hasValue) {
        if (onRoot && !AppConfig.isCustomHost) return null;
        return '/splash?from=${Uri.encodeComponent(state.uri.toString())}';
      }

      final session = auth.valueOrNull ?? AuthState.empty;
      final loggedIn = session.isAuthenticated;
      // Forced onto /change-password by a first-login reset OR an expired password.
      final mustChange = session.forcedPasswordChange;
      final isPlatformStaff = session.user?.role == UserRole.systemAdmin;

      // Where a signed-in user lands by default. Platform staff belong to no
      // store — they land on the System console's home (Stores); everyone else
      // on their dashboard.
      final home = isPlatformStaff ? '/system/stores' : '/dashboard';

      final onLogin = loc == '/login';
      final onChange = loc == '/change-password';
      final onSystem = loc == '/system' || loc.startsWith('/system/');

      // Root storefront: signed-in staff skip it and go to their home. On a
      // tenant's custom domain (white-label) the bare root goes straight to
      // the login page.
      if (onRoot) {
        if (loggedIn) return home;
        return AppConfig.isCustomHost ? '/login' : null;
      }

      if (!loggedIn) return onLogin ? null : '/login';
      if (mustChange) return onChange ? null : '/change-password';

      // /system is SYSTEM_ADMIN-only: any other role that reaches it (e.g. a
      // stale deep link) goes to their dashboard, mirroring the reference
      // portal's middleware.
      if (!isPlatformStaff && onSystem) return '/dashboard';

      // Platform staff are CONFINED to /system/* — the tenant app is reachable
      // only through a support (impersonation) session. A CONSOLE pick
      // (managing a store's config from the console) does NOT open it up.
      if (isPlatformStaff && !onLogin && !onChange) {
        final acting = ref.read(actingTenantControllerProvider);
        // Boot-time session restore still in flight: hold on the splash (same
        // pattern as the auth hold) so refreshing mid-support-session on a
        // tenant page returns there instead of bouncing to the console.
        if (acting.isLoading && !acting.hasValue) {
          return '/splash?from=${Uri.encodeComponent(state.uri.toString())}';
        }
        final inSupportSession = acting.valueOrNull?.mode == 'SUPPORT';
        if (!inSupportSession) {
          // Bare /system → the console home; anything outside /system → back in.
          if (loc == '/system') return '/system/stores';
          if (!onSystem) return '/system/stores';
        }
      }

      if (onLogin || onChange) return home;
      return null;
    },
    routes: [
      GoRoute(
          path: '/splash',
          builder: (_, state) =>
              SplashPage(from: state.uri.queryParameters['from'])),
      // The bare root IS the store's public storefront (the marketing landing
      // page in features/landing is no longer routed). Same page as
      // /order/{AppConfig.defaultStoreSlug}, which keeps working for QR codes,
      // shared links and payment returns.
      GoRoute(
        path: '/',
        builder: (_, state) => StorefrontPage(
          slug: AppConfig.defaultStoreSlug,
          trackOrderNumber: state.uri.queryParameters['track'],
          payRef: state.uri.queryParameters['payref'],
        ),
      ),
      // Public customer storefront (QR / shared link); no auth, deep-linkable.
      GoRoute(
        path: '/order/:slug',
        builder: (_, state) => StorefrontPage(
          slug: state.pathParameters['slug']!,
          trackOrderNumber: state.uri.queryParameters['track'],
          payRef: state.uri.queryParameters['payref'],
        ),
      ),
      // Link-only pre-ordering customer page; no auth, deep-linkable. Supports
      // ?track=CODE and ?payref=REF (Paystack redirect return).
      GoRoute(
        path: '/p/:slug/:token',
        builder: (_, state) => PreOrderPage(
          slug: state.pathParameters['slug']!,
          token: state.pathParameters['token']!,
          trackCode: state.uri.queryParameters['track'],
          payRef: state.uri.queryParameters['payref'],
        ),
      ),
      // Store application page — the link we send a prospective shop so they
      // fill in their own details, then watch the onboarding status. No auth;
      // the unguessable token addresses exactly one application.
      GoRoute(
        path: '/apply/:token',
        builder: (_, state) => ApplyPage(token: state.pathParameters['token']!),
      ),
      // Subscription renewal page — where the grace-period SMS lands. No auth;
      // the unguessable token addresses exactly one store. Paystack returns the
      // payer here with ?reference= (and ?trxref=), which the page verifies.
      GoRoute(
        path: '/renew/:token',
        builder: (_, state) => RenewPage(
          token: state.pathParameters['token']!,
          payRef: state.uri.queryParameters['reference'] ??
              state.uri.queryParameters['trxref'],
        ),
      ),
      GoRoute(
        path: '/meal-order/:token',
        builder: (_, state) =>
            MealOrderPage(token: state.pathParameters['token']!),
      ),
      GoRoute(path: '/login', builder: (_, __) => const LoginPage()),
      GoRoute(
          path: '/change-password',
          builder: (_, __) => const ChangePasswordPage()),
      ShellRoute(
        builder: (context, state, child) => PageViewAuditor(
          location: state.matchedLocation,
          // Offline gate sits inside the shell so the nav chrome + offline
          // banner stay visible; only the page CONTENT is replaced with the
          // connection-required screen when offline on a non-POS/Sales route.
          child: AppShell(
            location: state.matchedLocation,
            // UpdateGate is OUTERMOST so a MANDATORY update blocks every route
            // (incl. POS/Sales), online or offline. Optional updates fall
            // through to the dismissible UpdateBanner in the shell chrome.
            child: UpdateGate(
              child: OfflineGate(
                location: state.matchedLocation,
                child: child,
              ),
            ),
          ),
        ),
        routes: [
          GoRoute(
              path: '/dashboard',
              pageBuilder: (_, __) => const NoTransitionPage(child: DashboardPage())),
          GoRoute(
              path: '/pos',
              pageBuilder: (_, __) => const NoTransitionPage(child: PosPage())),
          GoRoute(
              path: '/sales',
              pageBuilder: (_, __) => const NoTransitionPage(child: SalesPage())),
          GoRoute(
              path: '/products',
              pageBuilder: (_, __) => const NoTransitionPage(child: ProductsPage())),
          GoRoute(
              path: '/media',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: MediaGalleryPage())),
          GoRoute(
              path: '/categories',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: CategoriesPage())),
          GoRoute(
              path: '/abandoned-checkouts',
              pageBuilder: (_, __) => const NoTransitionPage(
                    child: FeatureModuleGate(
                      flagKey: 'abandoned_checkouts',
                      title: 'Abandoned checkouts',
                      icon: Icons.remove_shopping_cart_rounded,
                      child: AbandonedCheckoutsPage(),
                    ),
                  )),
          GoRoute(
              path: '/inventory',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: InventoryPage())),
          GoRoute(
              path: '/settings',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: SettingsPage())),
          // The Settings areas. Each is its own page with its own save, and
          // leaving one with unsaved edits asks first (settings_shell.dart).
          GoRoute(
              path: '/settings/store',
              onExit: confirmLeaveSettingsArea,
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: StoreInfoSettingsPage())),
          GoRoute(
              path: '/settings/storefront',
              onExit: confirmLeaveSettingsArea,
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: StorefrontSettingsPage())),
          GoRoute(
              path: '/settings/pos',
              onExit: confirmLeaveSettingsArea,
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: PosSettingsPage())),
          GoRoute(
              path: '/settings/pos/design',
              onExit: confirmLeaveSettingsArea,
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: PosDesignSettingsPage())),
          GoRoute(
              path: '/settings/tax',
              onExit: confirmLeaveSettingsArea,
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: TaxSettingsPage())),
          GoRoute(
              path: '/settings/inventory',
              onExit: confirmLeaveSettingsArea,
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: InventorySettingsPage())),
          // Settings → Meal programmes. Shows its own "isn't switched on"
          // state, so a deep link without the feature is safe.
          GoRoute(
              path: '/settings/meal-programmes',
              onExit: confirmLeaveSettingsArea,
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: MealProgrammesSettingsPage())),
          GoRoute(
              path: '/settings/billing',
              onExit: confirmLeaveSettingsArea,
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: BillingSettingsPage())),
          GoRoute(
              path: '/settings/security',
              onExit: confirmLeaveSettingsArea,
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: SecuritySettingsPage())),
          GoRoute(
              path: '/settings/receipt',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: ReceiptSettingsPage())),
          GoRoute(
              path: '/settings/customer-notifications',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: CustomerNotificationsPage())),
          GoRoute(
              path: '/settings/online-ordering',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: OnlineOrderingSettingsPage())),
          GoRoute(
              path: '/settings/terms',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: StorefrontTermsSettingsPage())),
          GoRoute(
              path: '/store-credit',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: StoreCreditPage())),
          GoRoute(
              path: '/settings/payments',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: PaymentSettingsPage())),
          GoRoute(
              path: '/settings/payouts',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: PayoutSettingsPage())),
          GoRoute(
              path: '/settings/subscription',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: SubscriptionPage())),
          GoRoute(
              path: '/settings/wallet',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: WalletPage())),
          GoRoute(
              path: '/settings/data-management',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: DataManagementPage())),
          GoRoute(
              path: '/settings/audit',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: AuditPage())),
          GoRoute(
              path: '/kds',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: FeatureModuleGate(
                      flagKey: 'kitchen_orders',
                      title: 'Kitchen Display',
                      icon: Icons.monitor_outlined,
                      child: KdsPage()))),
          GoRoute(
              path: '/tables',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: TablesPage())),
          GoRoute(
              path: '/kitchen',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: FeatureModuleGate(
                      flagKey: 'kitchen_orders',
                      title: 'Kitchen',
                      icon: Icons.soup_kitchen_outlined,
                      child: KitchenPage()))),
          GoRoute(
              path: '/delivery',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: FeatureModuleGate(
                      flagKey: 'delivery_module',
                      title: 'Delivery',
                      icon: Icons.delivery_dining_outlined,
                      child: DeliveryPage()))),
          GoRoute(
              path: '/delivery/new',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: FeatureModuleGate(
                      flagKey: 'delivery_module',
                      title: 'Delivery',
                      icon: Icons.delivery_dining_outlined,
                      child: DeliveryOrderCreatePage()))),
          GoRoute(
              path: '/customers',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: CustomersPage())),
          GoRoute(
              path: '/customers/groups',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: CustomerGroupsPage())),
          GoRoute(
              path: '/customers/groups/:id',
              pageBuilder: (_, state) => NoTransitionPage(
                  child: CustomerGroupDetailPage(
                      groupId: state.pathParameters['id']!))),
          GoRoute(
              path: '/customers/deleted',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: DeletedCustomersPage())),
          // Old bookmark path for the former Finance tab — the module is now
          // split into the four Expenses routes below.
          GoRoute(path: '/finance', redirect: (_, __) => '/expenses'),
          GoRoute(
              path: '/expenses',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: FinanceModuleGate(child: ExpensesPage()))),
          GoRoute(
              path: '/daily-cash',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: FinanceModuleGate(child: DailyCashPage()))),
          GoRoute(
              path: '/budgets',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: FinanceModuleGate(child: BudgetsPage()))),
          GoRoute(
              path: '/vendors',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: FinanceModuleGate(child: VendorsPage()))),
          // Finance accounting (double-entry ledger) — opt-in `finance_accounting`
          // platform feature, OFF by default: the gate shows "isn't enabled"
          // unless the server positively says the store has it.
          GoRoute(
              path: '/accounting',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: _AccountingGate(AccountingOverviewPage()))),
          GoRoute(
              path: '/accounting/journals',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: _AccountingGate(JournalsPage()))),
          GoRoute(
              path: '/accounting/journals/new',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: _AccountingGate(JournalEditorPage()))),
          GoRoute(
              path: '/accounting/approvals',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: _AccountingGate(ApprovalsPage()))),
          GoRoute(
              path: '/accounting/bills',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: _AccountingGate(SupplierBillsPage()))),
          GoRoute(
              path: '/accounting/bills/new',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: _AccountingGate(BillEditorPage()))),
          GoRoute(
              path: '/accounting/stock',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: _AccountingGate(StockValuePage()))),
          GoRoute(
              path: '/accounting/trial-balance',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: _AccountingGate(TrialBalancePage()))),
          GoRoute(
              path: '/accounting/ledger',
              pageBuilder: (_, state) => NoTransitionPage(
                  child: _AccountingGate(GeneralLedgerPage(
                      initialAccount: state.uri.queryParameters['account'])))),
          GoRoute(
              path: '/accounting/accounts',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: _AccountingGate(ChartOfAccountsPage()))),
          GoRoute(
              path: '/accounting/settings',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: _AccountingGate(AccountingSettingsPage()))),
          // Reports are split per topic under the Reports menu group; the old
          // single-page path redirects to the Performance landing page.
          GoRoute(
              path: '/reports', redirect: (_, __) => '/reports/performance'),
          GoRoute(
              path: '/reports/performance',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: PerformanceReportPage())),
          GoRoute(
              path: '/reports/products',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: ProductSalesReportPage())),
          GoRoute(
              path: '/reports/payments',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: PaymentsReportPage())),
          GoRoute(
              path: '/reports/customers',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: CustomersReportPage())),
          GoRoute(
              path: '/reports/stock',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: StockReportPage())),
          GoRoute(
              path: '/reports/shift',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: ShiftReportPage())),
          GoRoute(
              path: '/reports/kitchen',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: KitchenReportPage())),
          GoRoute(
              path: '/reports/branch-comparison',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: BranchComparisonPage())),
          GoRoute(
              path: '/coupons',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: CouponsPage())),
          GoRoute(
              path: '/credits',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: CreditsPage())),
          GoRoute(
              path: '/users',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: UsersPage())),
          // Meal programmes (`meal_programmes`, OFF by default).
          GoRoute(
              path: '/meal-programmes',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: _MealProgrammesGate(MealProgrammesPage()))),
          GoRoute(
              path: '/meal-programmes/:programmeId',
              pageBuilder: (_, state) => NoTransitionPage(
                  child: _MealProgrammesGate(ProgrammePage(
                      programmeId: state.pathParameters['programmeId']!,
                      copyFrom: state.uri.queryParameters['copyFrom'])))),
          GoRoute(
              path: '/meal-programmes/:programmeId/qr-codes',
              pageBuilder: (_, state) => NoTransitionPage(
                  child: _MealProgrammesGate(MealCardsPage(
                      programmeId: state.pathParameters['programmeId']!)))),
          GoRoute(
              path: '/meal-programmes/:programmeId/cards',
              pageBuilder: (_, state) => NoTransitionPage(
                  child: _MealProgrammesGate(MealCardsPage(
                      programmeId: state.pathParameters['programmeId']!,
                      kind: MealCardKind.card)))),
          GoRoute(
              path: '/meal-parents',
              pageBuilder: (_, state) => NoTransitionPage(
                  child: _MealProgrammesGate(MealParentsPage(
                      programmeId: state.uri.queryParameters['programme'])))),
          GoRoute(
              path: '/meal-reports',
              pageBuilder: (_, state) => NoTransitionPage(
                  child: _MealProgrammesGate(MealReportsPage(
                      programmeId: state.uri.queryParameters['programme'])))),
          GoRoute(
              path: '/meal-serving',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: _MealProgrammesGate(ServeHomePage()))),
          GoRoute(
              path: '/meal-serving/:programmeId',
              pageBuilder: (_, state) => NoTransitionPage(
                  child: _MealProgrammesGate(ServingPage(
                      programmeId: state.pathParameters['programmeId']!)))),
          GoRoute(
              path: '/meal-payments',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: _MealProgrammesGate(MealPaymentsPage()))),
          GoRoute(
              path: '/meal-programmes/:programmeId/account',
              pageBuilder: (_, state) => NoTransitionPage(
                  child: _MealProgrammesGate(CompanyAccountPage(
                      programmeId: state.pathParameters['programmeId']!)))),
          GoRoute(
              path: '/meal-check-in',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: _MealProgrammesGate(CheckInSettingsPage()))),
          GoRoute(
              path: '/meal-dashboard',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: _MealProgrammesGate(MealDashboardPage()))),
          // WhatsApp inbox (`whatsapp_inbox`, OFF by default).
          GoRoute(
              path: '/whatsapp',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: _WhatsappInboxGate(WhatsappInboxPage()))),
          GoRoute(
              path: '/whatsapp/:chatId',
              pageBuilder: (_, state) => NoTransitionPage(
                  child: _WhatsappInboxGate(WhatsappInboxPage(
                      chatId: state.pathParameters['chatId'])))),
          GoRoute(
              path: '/sms',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: FeatureModuleGate(
                      flagKey: 'sms_marketing',
                      title: 'SMS marketing',
                      icon: Icons.sms_outlined,
                      child: SmsPage()))),
          GoRoute(
              path: '/sms/campaigns/:id/report',
              pageBuilder: (_, state) => NoTransitionPage(
                  child: FeatureModuleGate(
                      flagKey: 'sms_marketing',
                      title: 'SMS marketing',
                      icon: Icons.sms_outlined,
                      child: CampaignReportPage(
                          campaignId: state.pathParameters['id']!)))),
          GoRoute(
              path: '/gifts',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: FeatureModuleGate(
                      flagKey: 'gift_packages',
                      title: 'Gift packages',
                      icon: Icons.card_giftcard_outlined,
                      child: GiftsPage()))),
          GoRoute(
              path: '/feedback',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: FeatureModuleGate(
                      flagKey: 'feedback_system',
                      title: 'Feedback',
                      icon: Icons.rate_review_outlined,
                      child: FeedbackPage()))),
          GoRoute(
              path: '/feedback/forms/:id',
              pageBuilder: (_, state) => NoTransitionPage(
                  child: FeatureModuleGate(
                      flagKey: 'feedback_system',
                      title: 'Feedback',
                      icon: Icons.rate_review_outlined,
                      child: FeedbackFormEditorPage(
                          formId: state.pathParameters['id']!)))),
          GoRoute(
              path: '/public-links',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: PublicLinksPage())),
          // Storefront design: the custom "Menu sections" tree, and the
          // Showcase banner + featured row (a Marketing page by design).
          GoRoute(
              path: '/public-links/menu',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: CustomMenuPage())),
          GoRoute(
              path: '/marketing/showcase',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: StorefrontShowcasePage())),
          // Pre-Orders (link-only private ordering) — one entitlement-gated
          // section; the old /daily-menus (duplicate-week) now lives under Menus.
          GoRoute(
              path: '/pre-orders', redirect: (_, __) => '/pre-orders/orders'),
          GoRoute(
              path: '/pre-orders/orders',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: PreOrdersModuleGate(child: PreOrdersOrdersPage()))),
          GoRoute(
              path: '/pre-orders/links',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: PreOrdersModuleGate(child: PreOrdersLinksPage()))),
          GoRoute(
              path: '/pre-orders/menus',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: PreOrdersModuleGate(child: PreOrdersMenusPage()))),
          GoRoute(
              path: '/pre-orders/dishes',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: PreOrdersModuleGate(child: PreOrdersDishesPage()))),
          GoRoute(
              path: '/pre-orders/settings',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: PreOrdersModuleGate(child: PreOrdersSettingsPage()))),
          GoRoute(
              path: '/roles',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: RolesPage())),
          // System console — one page per sidebar section (platform staff
          // only; the router confines them here and bounces every other role).
          // The bare /system canonicalizes to /system/stores in the guard.
          GoRoute(
              path: '/system/stores',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: StoresPage())),
          GoRoute(
              path: '/system/leads',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: LeadsPage())),
          GoRoute(
              path: '/system/lead-form',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: LeadFormPage())),
          GoRoute(
              path: '/system/staff',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: StaffPage())),
          GoRoute(
              path: '/system/support',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: SupportLoginPage())),
          GoRoute(
              path: '/system/audit',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: SystemAuditPage())),
          GoRoute(
              path: '/system/providers',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: ProvidersPage())),
          GoRoute(
              path: '/system/whatsapp',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: SystemWhatsappPage())),
          GoRoute(
              path: '/system/receipt',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: SystemReceiptPage())),
          GoRoute(
              path: '/system/media',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: SystemMediaLibraryPage())),
          GoRoute(
              path: '/system/feature-flags',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: FeatureFlagsPage())),
          GoRoute(
              path: '/system/subscription',
              pageBuilder: (_, __) => const NoTransitionPage(
                  child: sys_sub.SubscriptionPage())),
          GoRoute(
              path: '/system/payouts',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: PayoutsPage())),
          GoRoute(
              path: '/system/branches',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: BranchesPage())),
          GoRoute(
              path: '/system/custom-domain',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: CustomDomainPage())),
          GoRoute(
              path: '/system/sms-wallet',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: SystemSmsWalletPage())),
          GoRoute(
              path: '/system/devices',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: SystemDevicesPage())),
          GoRoute(
              path: '/system/marketplace',
              pageBuilder: (_, __) =>
                  const NoTransitionPage(child: SystemMarketplacePage())),
        ],
      ),
    ],
  );
});

/// Deep-link gate for the opt-in Finance accounting module.
class _AccountingGate extends StatelessWidget {
  const _AccountingGate(this.child);
  final Widget child;

  @override
  Widget build(BuildContext context) => FeatureModuleGate(
        flagKey: 'finance_accounting',
        defaultOn: false,
        title: 'Accounting',
        icon: Icons.menu_book_outlined,
        child: child,
      );
}

/// Deep-link guard for the WhatsApp inbox: a store without the
/// `whatsapp_inbox` platform feature sees "isn't enabled", never the screen.
class _WhatsappInboxGate extends StatelessWidget {
  const _WhatsappInboxGate(this.child);
  final Widget child;

  @override
  Widget build(BuildContext context) => FeatureModuleGate(
        flagKey: 'whatsapp_inbox',
        defaultOn: false,
        title: 'Chat',
        icon: Icons.forum_outlined,
        child: child,
      );
}

/// Deep-link guard for Meal programmes: a store without the `meal_programmes`
/// platform feature sees "isn't enabled", never the screen.
class _MealProgrammesGate extends StatelessWidget {
  const _MealProgrammesGate(this.child);
  final Widget child;

  @override
  Widget build(BuildContext context) => FeatureModuleGate(
        flagKey: 'meal_programmes',
        defaultOn: false,
        title: 'Meal programmes',
        icon: Icons.school_outlined,
        child: child,
      );
}
