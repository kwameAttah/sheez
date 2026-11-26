import '../core/utils/json_utils.dart';
import 'enums.dart';
import 'pos_design.dart';
import 'receipt_config.dart';

/// One configurable customer field on the public order form (show + required).
class PublicOrderFieldConfig {
  const PublicOrderFieldConfig({required this.enabled, required this.required});
  final bool enabled;
  final bool required;
  PublicOrderFieldConfig copyWith({bool? enabled, bool? required}) =>
      PublicOrderFieldConfig(
        enabled: enabled ?? this.enabled,
        required: required ?? this.required,
      );
  Map<String, dynamic> toJson() => {'enabled': enabled, 'required': required};
}

/// Field keys in their display order on the storefront form.
const List<String> kPublicOrderFieldKeys = ['name', 'phone', 'email', 'address', 'notes'];

/// Server-mirrored defaults — preserve historical behaviour; email hidden.
const Map<String, PublicOrderFieldConfig> kDefaultPublicOrderFields = {
  'name': PublicOrderFieldConfig(enabled: true, required: true),
  'phone': PublicOrderFieldConfig(enabled: true, required: true),
  'email': PublicOrderFieldConfig(enabled: false, required: false),
  'address': PublicOrderFieldConfig(enabled: true, required: false),
  'notes': PublicOrderFieldConfig(enabled: true, required: false),
};

Map<String, PublicOrderFieldConfig> _parsePublicOrderFields(dynamic raw) {
  final stored = raw is Map<String, dynamic> ? raw : const <String, dynamic>{};
  final out = <String, PublicOrderFieldConfig>{};
  kDefaultPublicOrderFields.forEach((key, def) {
    final v = stored[key];
    out[key] = v is Map<String, dynamic>
        ? PublicOrderFieldConfig(
            enabled: asBool(v['enabled'], def.enabled),
            required: asBool(v['required'], def.required),
          )
        : def;
  });
  return out;
}

/// Which fulfilment types the storefront offers. Wire keys in display order.
const List<String> kStorefrontOrderTypeKeys = ['DELIVERY', 'PICKUP', 'DINE_IN'];

/// Parse the per-type "offered" map. An absent map, or a missing key, means OFFERED —
/// the legacy default — so an untouched tenant keeps offering all three.
Map<String, bool> _parseStorefrontOrderTypes(dynamic raw) {
  final stored = raw is Map<String, dynamic> ? raw : const <String, dynamic>{};
  return {for (final e in stored.entries) e.key: e.value != false};
}

class StoreSettings {
  const StoreSettings({
    required this.id,
    required this.name,
    required this.currency,
    required this.currencySymbol,
    required this.taxRate,
    required this.taxEnabled,
    this.address,
    this.phone,
    this.email,
    this.logo,
    this.primaryColor,
    this.storefrontBackgroundUrl,
    this.receiptHeader,
    this.receiptFooter,
    this.wifiName,
    this.wifiPassword,
    this.receiptTemplates = const ReceiptTemplates({}),
    this.showLogoOnReceipt = false,
    this.posShowOrderType = true,
    this.posDefaultOrderType = OrderType.dineIn,
    this.posShowTableSelect = false,
    this.posShowKitchenNotes = false,
    this.posShowCustomer = false,
    this.posShowPaymentMethod = true,
    this.posDefaultPayment = PaymentMethod.cash,
    this.posShowSplitPayment = false,
    this.posShowSmsReceipt = false,
    this.posPrintReceipt = true,
    this.posShowSalesTotal = true,
    this.posShowSessionCloseTotal = true,
    this.posShowCoupon = true,
    this.offlineModeEnabled = false,
    this.financeModuleEnabled = false,
    this.posOnlineOrderSound = true,
    this.posOnlineOrderSoundName = 'classic',
    this.posOnlineOrderAlertStyle = OnlineOrderAlertStyle.banner,
    this.posOnlineOrderReminders = true,
    this.posGroupedMenu = false,
    this.posDesign = const PosDesign(),
    this.kitchenRecipesEnabled = false,
    this.modifiersEnabled = false,
    this.stockTrackingEnabled = true,
    this.ingredientDeductionMode = 'OFF',
    this.customerDisplayEnabled = false,
    this.deliveryStatusSmsEnabled = false,
    this.orderSmsEnabled = false,
    this.onlinePayEnabled = false,
    this.onlineProcessingFeePercent = 0,
    this.publicShowOrdering = true,
    this.publicShowFeedback = true,
    this.publicShowGift = true,
    this.publicShowBuckets = false,
    this.publicOrderBranchMode = 'PICKER',
    this.publicOrderFields = kDefaultPublicOrderFields,
    this.storefrontOrderTypes = const {},
    this.passwordExpiryDays = 0,
    this.customDomainHost,
    this.posBranch,
  });

  final String id;
  final String name;
  final String currency;
  final String currencySymbol;
  final double taxRate;
  final bool taxEnabled;
  final String? address;
  final String? phone;
  final String? email;
  final String? logo;

  /// Tenant brand colour for the public storefront, stored as a `#RRGGBB` hex
  /// string. Null means the storefront uses its default terracotta palette.
  final String? primaryColor;

  /// Media-library image URL shown full-bleed (behind a readability scrim) on
  /// the storefront + pre-order landing pages. Null = flat default background.
  final String? storefrontBackgroundUrl;
  final String? receiptHeader;
  final String? receiptFooter;

  /// Customer Wi-Fi shown on receipts (when the Wi-Fi block is enabled in a
  /// copy's layout). Network name is optional; the block hides when both empty.
  final String? wifiName;
  final String? wifiPassword;
  final ReceiptTemplates receiptTemplates;
  final bool showLogoOnReceipt;
  final bool posShowOrderType;
  final OrderType posDefaultOrderType;
  final bool posShowTableSelect;
  final bool posShowKitchenNotes;
  final bool posShowCustomer;
  final bool posShowPaymentMethod;
  final PaymentMethod posDefaultPayment;
  final bool posShowSplitPayment;
  final bool posShowSmsReceipt;
  final bool posPrintReceipt;
  final bool posShowSalesTotal;

  /// When false, the register open/close sheets hide every money figure
  /// (opening cash, sales this session, expected cash + variance) so a cashier
  /// closing the till never sees the accumulated takings. Default true (existing
  /// behaviour). Independent of [posShowSalesTotal], which gates the running
  /// total on the POS header bar.
  final bool posShowSessionCloseTotal;
  final bool posShowCoupon;

  /// Admin master switch for offline mode: when true, the POS register and the
  /// Sales page keep working without internet (cached catalog/session, queued
  /// sales + voids that auto-sync on reconnect). When false, those pages require
  /// a connection like the rest of the app. Default off (opt-in per shop).
  final bool offlineModeEnabled;

  /// Admin master switch for the Expenses (finance) module: when true, the
  /// Expenses / Daily Cash / Budgets / Vendors menu items are shown. This is
  /// menu-visibility only — the server keeps the finance endpoints mounted
  /// (permission-gated) either way. Default off (opt-in per shop). See
  /// [financeModuleEnabledProvider].
  final bool financeModuleEnabled;

  /// When true, the POS plays a loud looping alert when a new online order
  /// arrives (until a cashier stops it). Admin master switch for the feature.
  final bool posOnlineOrderSound;

  /// Which bundled alert tone to play. Stores a key from `kOnlineOrderSounds`
  /// (see `online_order_sounds.dart`); unknown values fall back to the default.
  final String posOnlineOrderSoundName;

  /// How the POS shows a new online order: a banner across the top (the
  /// original) or a pop-up that covers the screen until a cashier answers it.
  final OnlineOrderAlertStyle posOnlineOrderAlertStyle;

  /// Ring again every couple of minutes while an online order nobody has
  /// accepted is still waiting. On unless the shop switched it off.
  final bool posOnlineOrderReminders;

  /// When true (and the tenant assigns category groups), the POS register shows
  /// a drill-down "main menu" of groups instead of a single flat category list.
  final bool posGroupedMenu;

  /// How the till's selling screen looks (Settings → POS design). Defaults to
  /// the original look when the store never chose one.
  final PosDesign posDesign;
  final bool kitchenRecipesEnabled;
  final bool modifiersEnabled;

  /// Tenant-wide master switch for inventory tracking. When false, the POS never
  /// reduces stock or blocks selling at 0 and low-stock alerts are suppressed.
  /// Combined with each product's `trackStock` via [Product.tracksStock]. Default
  /// true (existing behaviour). See [stockTrackingEnabledProvider].
  final bool stockTrackingEnabled;

  /// How sales consume kitchen inventory: 'OFF' (default — kitchen is a manual
  /// tool) or 'PREPARATION' (each sold portion is drawn FIFO from the product's
  /// active preparation batches, which deducted raw ingredients when cooked).
  final String ingredientDeductionMode;

  /// When true (and running on the native Android terminal build), the POS
  /// mirrors the live cart onto a connected customer-facing secondary display.
  /// Per-tenant opt-in; no-ops on web and on hardware without a second screen.
  final bool customerDisplayEnabled;

  /// When true, the customer receives an SMS when their delivery order is
  /// dispatched or delivered (gated server-side by the same flag). Default off.
  final bool deliveryStatusSmsEnabled;
  final bool orderSmsEnabled;

  /// Per-tenant master switch for accepting online payments (Paystack) on the
  /// public storefront. Default off — a store opts in from Settings → Payments,
  /// and the storefront only offers "Pay now" once this is on AND usable keys
  /// resolve (tenant's own or the platform gateway). See the branding endpoint.
  final bool onlinePayEnabled;
  final double onlineProcessingFeePercent;

  /// Storefront landing options — which action cards the public `/order/:slug`
  /// page shows. Feedback/gift/buckets are additionally gated by platform
  /// entitlement at serve time; these flags are the store owner's own choice.
  final bool publicShowOrdering;
  final bool publicShowFeedback;
  final bool publicShowGift;

  /// Whether the storefront shows the "Soups & Stew Buckets" section. Opt-in
  /// (default off) and additionally gated by the `soup_buckets` platform
  /// entitlement at serve time.
  final bool publicShowBuckets;

  /// Public online-ordering config: branch routing mode ('PICKER' | 'PER_LINK')
  /// and per-field show/required for the customer order form.
  final String publicOrderBranchMode;
  final Map<String, PublicOrderFieldConfig> publicOrderFields;

  /// Which fulfilment types the storefront offers, keyed 'DELIVERY'/'PICKUP'/'DINE_IN'.
  /// An absent map or a missing key means OFFERED (the legacy default). Read it through
  /// [offersOrderType]. The server keeps at least one on.
  final Map<String, bool> storefrontOrderTypes;

  /// Whether [wire] ('DELIVERY'/'PICKUP'/'DINE_IN') is offered on the storefront. Absent
  /// = offered, so an untouched tenant offers all three exactly as before.
  bool offersOrderType(String wire) => storefrontOrderTypes[wire] != false;

  /// Force a password reset every N days for all users of the tenant. 0 = never
  /// (the default). Admin-only setting; enforced server-side.
  final int passwordExpiryDays;

  /// The tenant's ACTIVE custom-domain host (e.g. `app.acme.com`), or null when
  /// the tenant has no active custom domain. Read-only for the tenant (set by
  /// platform staff). Passed to [AppConfig.publicOrderUrl] / [AppConfig.preOrderUrl]
  /// so the admin's QR / share / copy links point at the tenant's branded host.
  final String? customDomainHost;

  /// Set for a multi-branch store: these settings are the ACTIVE branch's, and
  /// this says which POS settings the branch set for itself. Null for a
  /// single-branch store.
  final PosBranchSettings? posBranch;

  /// The store's own settings, without the active branch's POS exceptions.
  /// What Settings → POS edits under "All branches".
  StoreSettings get storeWide => posBranch?.storeWide ?? this;

  factory StoreSettings.fromJson(Map<String, dynamic> json) => StoreSettings(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? 'goFoodBase').toString(),
        currency: (json['currency'] ?? 'GHS').toString(),
        currencySymbol: (json['currencySymbol'] ?? '₵').toString(),
        taxRate: asDouble(json['taxRate']),
        taxEnabled: asBool(json['taxEnabled']),
        address: asStringOrNull(json['address']),
        phone: asStringOrNull(json['phone']),
        email: asStringOrNull(json['email']),
        logo: asStringOrNull(json['logo']),
        primaryColor: asStringOrNull(json['primaryColor']),
        storefrontBackgroundUrl:
            asStringOrNull(json['storefrontBackgroundUrl']),
        receiptHeader: asStringOrNull(json['receiptHeader']),
        receiptFooter: asStringOrNull(json['receiptFooter']),
        wifiName: asStringOrNull(json['wifiName']),
        wifiPassword: asStringOrNull(json['wifiPassword']),
        receiptTemplates: ReceiptTemplates.fromJson(
            json['receiptTemplates'] as Map<String, dynamic>?),
        showLogoOnReceipt: asBool(json['showLogoOnReceipt']),
        posShowOrderType: asBool(json['posShowOrderType'], true),
        posDefaultOrderType:
            OrderType.fromWire(json['posDefaultOrderType'] as String?),
        posShowTableSelect: asBool(json['posShowTableSelect']),
        posShowKitchenNotes: asBool(json['posShowKitchenNotes']),
        posShowCustomer: asBool(json['posShowCustomer']),
        posShowPaymentMethod: asBool(json['posShowPaymentMethod'], true),
        posDefaultPayment:
            PaymentMethod.fromWire(json['posDefaultPayment'] as String?),
        posShowSplitPayment: asBool(json['posShowSplitPayment']),
        posShowSmsReceipt: asBool(json['posShowSmsReceipt']),
        posPrintReceipt: asBool(json['posPrintReceipt'], true),
        posShowSalesTotal: asBool(json['posShowSalesTotal'], true),
        posShowSessionCloseTotal:
            asBool(json['posShowSessionCloseTotal'], true),
        posShowCoupon: asBool(json['posShowCoupon'], true),
        offlineModeEnabled: asBool(json['offlineModeEnabled']),
        financeModuleEnabled: asBool(json['financeModuleEnabled']),
        posOnlineOrderSound: asBool(json['posOnlineOrderSound'], true),
        posOnlineOrderSoundName:
            (json['posOnlineOrderSoundName'] ?? 'classic').toString(),
        posOnlineOrderAlertStyle: OnlineOrderAlertStyle.fromWire(
            json['posOnlineOrderAlertStyle'] as String?),
        posOnlineOrderReminders: asBool(json['posOnlineOrderReminders'], true),
        posGroupedMenu: asBool(json['posGroupedMenu']),
        posDesign: PosDesign.fromJson(json),
        kitchenRecipesEnabled: asBool(json['kitchenRecipesEnabled']),
        modifiersEnabled: asBool(json['modifiersEnabled']),
        stockTrackingEnabled: asBool(json['stockTrackingEnabled'], true),
        ingredientDeductionMode:
            (json['ingredientDeductionMode'] ?? 'OFF').toString(),
        customerDisplayEnabled: asBool(json['customerDisplayEnabled']),
        deliveryStatusSmsEnabled: asBool(json['deliveryStatusSmsEnabled']),
        orderSmsEnabled: asBool(json['orderSmsEnabled']),
        onlinePayEnabled: asBool(json['onlinePayEnabled']),
        onlineProcessingFeePercent:
            (json['onlineProcessingFeePercent'] as num?)?.toDouble() ?? 0,
        publicShowOrdering: asBool(json['publicShowOrdering'], true),
        publicShowFeedback: asBool(json['publicShowFeedback'], true),
        publicShowGift: asBool(json['publicShowGift'], true),
        publicShowBuckets: asBool(json['publicShowBuckets']),
        publicOrderBranchMode:
            (json['publicOrderBranchMode'] ?? 'PICKER').toString(),
        publicOrderFields: _parsePublicOrderFields(json['publicOrderFields']),
        storefrontOrderTypes:
            _parseStorefrontOrderTypes(json['storefrontOrderTypes']),
        passwordExpiryDays: asInt(json['passwordExpiryDays']),
        customDomainHost: asStringOrNull(json['customDomainHost']),
        posBranch: PosBranchSettings.fromSettingsJson(json),
      );

  /// Used by the receipt settings live preview to swap in the in-progress
  /// [ReceiptConfig] without persisting.
  StoreSettings copyWith({
    ReceiptTemplates? receiptTemplates,
    bool? publicShowOrdering,
    bool? publicShowFeedback,
    bool? publicShowGift,
    bool? publicShowBuckets,
    String? publicOrderBranchMode,
    Map<String, PublicOrderFieldConfig>? publicOrderFields,
  }) =>
      StoreSettings(
        id: id,
        name: name,
        currency: currency,
        currencySymbol: currencySymbol,
        taxRate: taxRate,
        taxEnabled: taxEnabled,
        address: address,
        phone: phone,
        email: email,
        logo: logo,
        primaryColor: primaryColor,
        storefrontBackgroundUrl: storefrontBackgroundUrl,
        receiptHeader: receiptHeader,
        receiptFooter: receiptFooter,
        wifiName: wifiName,
        wifiPassword: wifiPassword,
        receiptTemplates: receiptTemplates ?? this.receiptTemplates,
        showLogoOnReceipt: showLogoOnReceipt,
        posShowOrderType: posShowOrderType,
        posDefaultOrderType: posDefaultOrderType,
        posShowTableSelect: posShowTableSelect,
        posShowKitchenNotes: posShowKitchenNotes,
        posShowCustomer: posShowCustomer,
        posShowPaymentMethod: posShowPaymentMethod,
        posDefaultPayment: posDefaultPayment,
        posShowSplitPayment: posShowSplitPayment,
        posShowSmsReceipt: posShowSmsReceipt,
        posPrintReceipt: posPrintReceipt,
        posShowSalesTotal: posShowSalesTotal,
        posShowSessionCloseTotal: posShowSessionCloseTotal,
        posShowCoupon: posShowCoupon,
        offlineModeEnabled: offlineModeEnabled,
        financeModuleEnabled: financeModuleEnabled,
        posOnlineOrderSound: posOnlineOrderSound,
        posOnlineOrderSoundName: posOnlineOrderSoundName,
        posOnlineOrderAlertStyle: posOnlineOrderAlertStyle,
        posOnlineOrderReminders: posOnlineOrderReminders,
        posGroupedMenu: posGroupedMenu,
        posDesign: posDesign,
        kitchenRecipesEnabled: kitchenRecipesEnabled,
        modifiersEnabled: modifiersEnabled,
        stockTrackingEnabled: stockTrackingEnabled,
        ingredientDeductionMode: ingredientDeductionMode,
        customerDisplayEnabled: customerDisplayEnabled,
        deliveryStatusSmsEnabled: deliveryStatusSmsEnabled,
        orderSmsEnabled: orderSmsEnabled,
        onlinePayEnabled: onlinePayEnabled,
        onlineProcessingFeePercent: onlineProcessingFeePercent,
        publicShowOrdering: publicShowOrdering ?? this.publicShowOrdering,
        publicShowFeedback: publicShowFeedback ?? this.publicShowFeedback,
        publicShowGift: publicShowGift ?? this.publicShowGift,
        publicShowBuckets: publicShowBuckets ?? this.publicShowBuckets,
        publicOrderBranchMode: publicOrderBranchMode ?? this.publicOrderBranchMode,
        publicOrderFields: publicOrderFields ?? this.publicOrderFields,
        storefrontOrderTypes: storefrontOrderTypes,
        passwordExpiryDays: passwordExpiryDays,
        customDomainHost: customDomainHost,
        posBranch: posBranch,
      );
}

/// Which POS settings the active branch set for itself (Settings → POS, "this
/// branch only"). A branch holds only what differs from the store; everything
/// else follows the store. Mirrors `posBranch` from `GET /api/settings`
/// (server `lib/branch-pos-settings.ts`).
class PosBranchSettings {
  const PosBranchSettings({
    required this.branchId,
    required this.keys,
    required this.storeWide,
  });

  final String branchId;

  /// The settings this branch set for itself.
  final Set<String> keys;

  /// The store's settings with this branch's exceptions taken back out.
  final StoreSettings storeWide;

  static PosBranchSettings? fromSettingsJson(Map<String, dynamic> json) {
    final raw = json['posBranch'];
    if (raw is! Map) return null;
    final branchId = (raw['branchId'] ?? '').toString();
    if (branchId.isEmpty) return null;
    final keys = <String>{
      if (raw['keys'] case final List<dynamic> ks)
        for (final k in ks)
          if (k is String) k,
    };
    final store = raw['store'] is Map ? raw['store'] as Map : const {};
    // Put the store's value back for each exception; one the store never set
    // (null) is removed, so it reads as its default.
    final base = Map<String, dynamic>.of(json)..remove('posBranch');
    for (final k in keys) {
      final v = store[k];
      if (v == null) {
        base.remove(k);
      } else {
        base[k] = v;
      }
    }
    return PosBranchSettings(
      branchId: branchId,
      keys: keys,
      storeWide: StoreSettings.fromJson(base),
    );
  }
}

/// How the POS shows a new online order (Settings → POS → New-order alerts).
/// Absent, unknown or corrupt values read as [banner], the original look, so a
/// shop that never chose sees exactly what it always did.
enum OnlineOrderAlertStyle {
  /// A bar across the top of every screen. Selling carries on underneath.
  banner('BANNER', 'Banner'),

  /// A card that covers the screen until a cashier answers it.
  popup('POPUP', 'Pop-up');

  const OnlineOrderAlertStyle(this.wire, this.label);
  final String wire;
  final String label;

  static OnlineOrderAlertStyle fromWire(String? v) =>
      v == popup.wire ? popup : banner;
}
