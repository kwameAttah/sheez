import '../../../core/utils/json_utils.dart';
import '../../../models/modifier.dart';

/// DTOs for the public storefront, ported 1:1 from `client/src/api/public.ts`.
///
/// IMPORTANT — units: prices here (`sellingPrice`, `total`, `unitPrice`,
/// `priceAdjustment`, …) are **major-currency doubles** (e.g. `45.0` = ₵45.00),
/// NOT integer cents. Format them with `Formatters.money(value, symbol: …)`
/// (which uses `NumberFormat.currency` and expects major units) — never treat
/// them as cents.

export '../../../models/modifier.dart' show ModifierGroup, ModifierOption, SelectedModifier;

/// Fulfilment type. Wire values match the server enum exactly
/// (`'DELIVERY' | 'PICKUP' | 'DINE_IN'`). Note this is the PUBLIC wire form —
/// the internal POS `OrderType` uses `TAKE_AWAY` for pickup, so the storefront
/// keeps its own type to avoid mismatches.
enum StoreOrderType {
  delivery('DELIVERY', 'Delivery'),
  pickup('PICKUP', 'Pickup'),
  dineIn('DINE_IN', 'Dine-in');

  const StoreOrderType(this.wire, this.label);
  final String wire;
  final String label;

  /// Only delivery requires a customer address (server enforces this too).
  bool get needsAddress => this == StoreOrderType.delivery;

  static StoreOrderType fromWire(String? v) => StoreOrderType.values
      .firstWhere((t) => t.wire == v, orElse: () => StoreOrderType.pickup);
}

/// Payment intent at order-creation time. `CASH` (default) sends the order
/// straight to the kitchen; `PAYSTACK` defers dispatch until payment verifies.
class PayMethod {
  static const cash = 'CASH';
  static const paystack = 'PAYSTACK';
}

// ---------------------------------------------------------------------------
// Menu
// ---------------------------------------------------------------------------

class MenuProduct {
  const MenuProduct({
    required this.id,
    required this.name,
    required this.sellingPrice,
    this.description,
    this.image,
    this.modifierGroups = const [],
  });

  final String id;
  final String name;
  final double sellingPrice;
  final String? description;
  final String? image;
  final List<ModifierGroup> modifierGroups;

  bool get hasModifiers => modifierGroups.isNotEmpty;

  factory MenuProduct.fromJson(Map<String, dynamic> json) {
    // Public shape: modifierGroups: [{ modifierGroup: {...}, sortOrder }].
    // Spread into a fresh growable list before sorting — asMapList returns a
    // `const []` when the field is absent/null (most products have no
    // modifiers), and sorting that unmodifiable list throws.
    final wrappers = [...asMapList(json['modifierGroups'])]
      ..sort((a, b) => asInt(a['sortOrder']).compareTo(asInt(b['sortOrder'])));
    return MenuProduct(
      id: json['id'].toString(),
      name: (json['name'] ?? '').toString(),
      sellingPrice: asDouble(json['sellingPrice'] ?? json['price']),
      description: asStringOrNull(json['description']),
      image: asStringOrNull(json['image']),
      modifierGroups: wrappers
          .map((w) => w['modifierGroup'])
          .whereType<Map<String, dynamic>>()
          .map(ModifierGroup.fromJson)
          .where((g) => g.isActive)
          .toList(),
    );
  }
}

class MenuCategory {
  const MenuCategory({
    required this.id,
    required this.name,
    required this.sortOrder,
    this.color,
    this.group,
    this.isBuckets = false,
    this.products = const [],
  });

  final String id;
  final String name;
  final int sortOrder;
  final String? color;

  /// The POS "main menu" this category sits under (`category.group`), or null
  /// when ungrouped. The "Menu sections" layout mirrors the till with it.
  final String? group;

  /// Marks the tenant's "Soups & Stew Buckets" category. Buckets are shown as
  /// their own storefront section (welcome-screen action), not in the regular
  /// menu, so the menu filters on this flag.
  final bool isBuckets;
  final List<MenuProduct> products;

  factory MenuCategory.fromJson(Map<String, dynamic> json) => MenuCategory(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        sortOrder: asInt(json['sortOrder']),
        color: asStringOrNull(json['color']),
        group: asStringOrNull(json['group']),
        isBuckets: asBool(json['isBuckets']),
        products: asMapList(json['products']).map(MenuProduct.fromJson).toList(),
      );
}

class MenuResponse {
  const MenuResponse({
    required this.categories,
    required this.uncategorized,
    this.featuredIds = const [],
    this.customMenu = const [],
  });

  final List<MenuCategory> categories;
  final List<MenuProduct> uncategorized;

  /// Showcase featured row, in the shop's order — and the List layout's
  /// "Popular" badge. Already filtered server-side to products on sale; empty
  /// unless the store uses one of those two layouts.
  final List<String> featuredIds;

  /// The shop's own menu tree. Empty unless the store uses the Menu sections
  /// or List layout with a custom menu (the layout then falls back to the POS).
  final List<CustomMainMenu> customMenu;

  /// Flat list of every product (used for search across all categories).
  List<MenuProduct> get allProducts =>
      [...categories.expand((c) => c.products), ...uncategorized];

  factory MenuResponse.fromJson(Map<String, dynamic> json) => MenuResponse(
        categories: (asMapList(json['categories']).map(MenuCategory.fromJson).toList()
          ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder))),
        uncategorized:
            asMapList(json['uncategorized']).map(MenuProduct.fromJson).toList(),
        featuredIds: asStringList(json['featuredIds']),
        customMenu:
            asMapList(json['customMenu']).map(CustomMainMenu.fromJson).toList(),
      );
}

/// One sub-menu of a [CustomMainMenu]: a name and product ids in display order.
class CustomSubMenu {
  const CustomSubMenu({required this.id, required this.name, this.productIds = const []});

  final String id;
  final String name;
  final List<String> productIds;

  CustomSubMenu copyWith({String? name, List<String>? productIds}) => CustomSubMenu(
        id: id,
        name: name ?? this.name,
        productIds: productIds ?? this.productIds,
      );

  factory CustomSubMenu.fromJson(Map<String, dynamic> json) => CustomSubMenu(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        productIds: asStringList(json['productIds']),
      );

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'productIds': productIds};
}

/// A main menu the shop built itself (Online store › Custom menu). Product ids
/// only — prices, photos and stock always come from the products.
class CustomMainMenu {
  const CustomMainMenu({
    required this.id,
    required this.name,
    this.imageUrl,
    this.productIds = const [],
    this.subs = const [],
  });

  final String id;
  final String name;
  final String? imageUrl;

  /// Items shown ABOVE the sub-menus, with no heading.
  final List<String> productIds;
  final List<CustomSubMenu> subs;

  int get itemCount =>
      productIds.length + subs.fold(0, (n, s) => n + s.productIds.length);

  CustomMainMenu copyWith({
    String? name,
    String? Function()? imageUrl,
    List<String>? productIds,
    List<CustomSubMenu>? subs,
  }) =>
      CustomMainMenu(
        id: id,
        name: name ?? this.name,
        imageUrl: imageUrl != null ? imageUrl() : this.imageUrl,
        productIds: productIds ?? this.productIds,
        subs: subs ?? this.subs,
      );

  factory CustomMainMenu.fromJson(Map<String, dynamic> json) => CustomMainMenu(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        imageUrl: asStringOrNull(json['imageUrl']),
        productIds: asStringList(json['productIds']),
        subs: asMapList(json['subs']).map(CustomSubMenu.fromJson).toList(),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'imageUrl': imageUrl,
        'productIds': productIds,
        'subs': subs.map((s) => s.toJson()).toList(),
      };
}

/// How the public store looks. Wire values match the server. Anything unknown
/// reads as [classic], so a store that never chose looks exactly as it did.
enum StorefrontLayout {
  classic('CLASSIC', 'Classic'),
  menu('MENU', 'Menu sections'),
  showcase('SHOWCASE', 'Showcase'),

  /// One long page: category tabs that jump to a heading, a row per item with
  /// its photo on the right. Reads the same tree as [menu] (POS or custom).
  list('LIST', 'List');

  const StorefrontLayout(this.wire, this.label);
  final String wire;
  final String label;

  static StorefrontLayout fromWire(Object? v) {
    final s = v?.toString().toUpperCase();
    return StorefrontLayout.values
        .firstWhere((l) => l.wire == s, orElse: () => StorefrontLayout.classic);
  }
}

/// Where the "Menu sections" layout gets its menus.
enum StoreMenuSource {
  pos('POS'),
  custom('CUSTOM');

  const StoreMenuSource(this.wire);
  final String wire;

  static StoreMenuSource fromWire(Object? v) =>
      v?.toString().toUpperCase() == 'CUSTOM' ? StoreMenuSource.custom : StoreMenuSource.pos;
}

/// How the "Menu sections" layout lists items: [tiles] (a row each — photo,
/// name, description, price; how every store looked before) or [cards] (a grid
/// of photo-on-top cards, like Classic). Anything else reads as [tiles].
enum StorefrontItemStyle {
  tiles('TILES', 'Tiles'),
  cards('CARDS', 'Cards');

  const StorefrontItemStyle(this.wire, this.label);
  final String wire;
  final String label;

  static StorefrontItemStyle fromWire(Object? v) =>
      v?.toString().toUpperCase() == 'CARDS'
          ? StorefrontItemStyle.cards
          : StorefrontItemStyle.tiles;
}

/// How the "Menu sections" layout offers a main menu's categories: [chips] (a
/// chip row over every item; how every store looked before) or [cards] (a card
/// per category, tapped before its items — one more step). Anything else
/// reads as [chips].
enum StorefrontCategoryStyle {
  chips('CHIPS', 'Chips'),
  cards('CARDS', 'Cards');

  const StorefrontCategoryStyle(this.wire, this.label);
  final String wire;
  final String label;

  static StorefrontCategoryStyle fromWire(Object? v) =>
      v?.toString().toUpperCase() == 'CARDS'
          ? StorefrontCategoryStyle.cards
          : StorefrontCategoryStyle.chips;
}

/// The Showcase layout's banner. Every field optional: no banner draws a
/// placeholder, no headline shows the store name.
class StoreShowcase {
  const StoreShowcase({this.bannerUrl, this.headline, this.subline});

  final String? bannerUrl;
  final String? headline;
  final String? subline;

  factory StoreShowcase.fromJson(Map<String, dynamic>? json) => StoreShowcase(
        bannerUrl: asStringOrNull(json?['bannerUrl']),
        headline: asStringOrNull(json?['headline']),
        subline: asStringOrNull(json?['subline']),
      );
}

// ---------------------------------------------------------------------------
// Branding & features
// ---------------------------------------------------------------------------

/// What one fulfilment type can be paid with. `payLater` is the cash /
/// mobile-money-on-collection option the checkout labels "Pay on delivery" /
/// "Pay on pickup" / "Pay at the counter" depending on the type.
class PaymentModes {
  const PaymentModes({required this.online, required this.payLater});

  final bool online;
  final bool payLater;

  /// An absent entry means ENABLED — a store whose settings predate per-type payment
  /// modes sends no matrix at all, and must keep behaving exactly as it did.
  factory PaymentModes.fromJson(Map<String, dynamic>? j) => PaymentModes(
        online: j?['online'] != false,
        payLater: j?['payLater'] != false,
      );
}

class StoreBranding {
  const StoreBranding({
    required this.name,
    required this.currencySymbol,
    this.phone,
    this.logo,
    this.primaryColor,
    this.storefrontBackgroundUrl,
    this.onlinePayEnabled = false,
    this.paystackGatewayEnabled = false,
    this.paystackPublicKey,
    this.onlineProcessingFeePercent = 0,
    this.payOnDeliveryEnabled = true,
    this.storefrontPayments = const {},
    this.storefrontOrderTypes = const {},
    this.termsEnabled = false,
    this.termsText,
    this.termsVersion = 0,
    this.address,
    this.layout = StorefrontLayout.classic,
    this.takeOrders = true,
    this.menuSource = StoreMenuSource.pos,
    this.itemStyle = StorefrontItemStyle.tiles,
    this.categoryStyle = StorefrontCategoryStyle.chips,
    this.showcase = const StoreShowcase(),
  });

  final String name;

  /// Store address (shown as a chip by the Showcase layout). Null when unset.
  final String? address;

  /// Which storefront design the shop picked. Classic when never chosen.
  final StorefrontLayout layout;

  /// false = browse-only: no cart or checkout, a "Call to order" bar instead.
  /// The server refuses orders too (403 STORE_BROWSE_ONLY).
  final bool takeOrders;
  final StoreMenuSource menuSource;

  /// How the Menu sections layout lists items. Tiles when never chosen.
  final StorefrontItemStyle itemStyle;

  /// How the Menu sections layout offers categories. Chips when never chosen.
  final StorefrontCategoryStyle categoryStyle;
  final StoreShowcase showcase;
  final String currencySymbol;
  final String? phone;
  final String? logo;

  /// Online processing fee (%) added to the total when paying online. 0 = none.
  final double onlineProcessingFeePercent;

  /// Tenant brand colour as a `#RRGGBB` hex string (or null → storefront uses
  /// its default terracotta). Kept as a String here to keep this data layer
  /// free of a Flutter import; parsed to a `Color` in `storefront_theme.dart`.
  final String? primaryColor;

  /// Tenant-set landing-page background image URL (or null → flat default
  /// background). Rendered behind a readability scrim by `SfBackdrop`.
  final String? storefrontBackgroundUrl;
  final bool onlinePayEnabled;
  final bool paystackGatewayEnabled;
  final String? paystackPublicKey;

  /// Whether the storefront offers pay-on-delivery / collection (cash) AT ALL — the
  /// store-wide master. Default true; only an explicit admin opt-out disables it.
  /// Prefer [canPayCashFor]: a store can accept cash for pickup but not for delivery.
  final bool payOnDeliveryEnabled;

  /// What each fulfilment type can be paid with, keyed `DELIVERY` / `PICKUP` /
  /// `DINE_IN`. Empty when the server predates per-type modes — every lookup then
  /// falls back to the masters, which is exactly the old behaviour.
  final Map<String, PaymentModes> storefrontPayments;

  /// Which fulfilment types the storefront offers, keyed `DELIVERY` / `PICKUP` /
  /// `DINE_IN`. Empty map, or a missing key, means OFFERED — a server that predates this
  /// field (or an untouched tenant) offers all three, exactly the old behaviour. Read it
  /// through [offersOrderType] / [offeredOrderTypes], never raw.
  final Map<String, bool> storefrontOrderTypes;

  /// Storefront Terms of Service + Refund Policy. When [termsEnabled] the
  /// customer must accept [termsText] before paying; [termsVersion] is the policy
  /// version stamped onto the order. Text is null when the tenant has terms off.
  final bool termsEnabled;
  final String? termsText;
  final int termsVersion;

  /// The masters, for the paths that have no fulfilment type of their own (the gift
  /// flow, and any older screen). Online also needs a usable public key — mirrors the
  /// web storefront's `onlinePayEnabled && paystackPublicKey`.
  bool get canPayOnline =>
      onlinePayEnabled &&
      (paystackPublicKey != null && paystackPublicKey!.isNotEmpty);
  bool get canPayCash => payOnDeliveryEnabled;

  /// Whether [type] can be paid online. The server has already folded key-readiness
  /// into the matrix, but we still require a public key — without one there is nothing
  /// to open a checkout with.
  bool canPayOnlineFor(StoreOrderType type) =>
      (storefrontPayments[type.wire]?.online ?? onlinePayEnabled) &&
      (paystackPublicKey != null && paystackPublicKey!.isNotEmpty);

  /// Whether [type] can be paid on collection (cash / momo on the day).
  bool canPayCashFor(StoreOrderType type) =>
      storefrontPayments[type.wire]?.payLater ?? payOnDeliveryEnabled;

  /// Whether [type] is offered on the storefront at all. Absent = offered (the legacy
  /// default), so an older server or an untouched tenant shows all three as before.
  /// Independent of the payment accessors: a type can be offered but require prepayment.
  bool offersOrderType(StoreOrderType type) =>
      storefrontOrderTypes[type.wire] != false;

  /// The fulfilment types to show at checkout, in enum order. Never empty in practice —
  /// the server keeps at least one on — but callers should still fall back defensively.
  List<StoreOrderType> get offeredOrderTypes =>
      StoreOrderType.values.where(offersOrderType).toList();

  factory StoreBranding.fromJson(Map<String, dynamic> json) => StoreBranding(
        name: (json['name'] ?? 'Store').toString(),
        currencySymbol: (json['currencySymbol'] ?? '₵').toString(),
        phone: asStringOrNull(json['phone']),
        logo: asStringOrNull(json['logo']),
        primaryColor: asStringOrNull(json['primaryColor']),
        storefrontBackgroundUrl:
            asStringOrNull(json['storefrontBackgroundUrl']),
        onlinePayEnabled: asBool(json['onlinePayEnabled']),
        paystackGatewayEnabled: asBool(json['paystackGatewayEnabled']),
        paystackPublicKey: asStringOrNull(json['paystackPublicKey']),
        onlineProcessingFeePercent:
            (json['onlineProcessingFeePercent'] as num?)?.toDouble() ?? 0,
        payOnDeliveryEnabled: json['payOnDeliveryEnabled'] != false,
        storefrontPayments: switch (json['storefrontPayments']) {
          final Map<String, dynamic> m => {
              for (final e in m.entries)
                e.key: PaymentModes.fromJson(e.value as Map<String, dynamic>?),
            },
          // Older server → no matrix → every lookup falls back to the masters.
          _ => const <String, PaymentModes>{},
        },
        storefrontOrderTypes: switch (json['storefrontOrderTypes']) {
          final Map<String, dynamic> m => {
              for (final e in m.entries) e.key: e.value != false,
            },
          // Older server → no map → offersOrderType falls back to "offered".
          _ => const <String, bool>{},
        },
        termsEnabled: asBool(json['termsEnabled']),
        termsText: asStringOrNull(json['termsText']),
        termsVersion: (json['termsVersion'] as num?)?.toInt() ?? 0,
        address: asStringOrNull(json['address']),
        layout: StorefrontLayout.fromWire(json['layout']),
        // `!= false` on purpose: an older server sends no key and must mean "takes orders".
        takeOrders: json['takeOrders'] != false,
        menuSource: StoreMenuSource.fromWire(json['menuSource']),
        itemStyle: StorefrontItemStyle.fromWire(json['itemStyle']),
        categoryStyle: StorefrontCategoryStyle.fromWire(json['categoryStyle']),
        showcase: StoreShowcase.fromJson(json['showcase'] as Map<String, dynamic>?),
      );

  /// A copy with the design fields replaced — how the admin preview shows the
  /// store with unsaved choices.
  StoreBranding withDesign({
    StorefrontLayout? layout,
    bool? takeOrders,
    StoreMenuSource? menuSource,
    StorefrontItemStyle? itemStyle,
    StorefrontCategoryStyle? categoryStyle,
    StoreShowcase? showcase,
  }) =>
      StoreBranding(
        name: name,
        currencySymbol: currencySymbol,
        phone: phone,
        logo: logo,
        primaryColor: primaryColor,
        storefrontBackgroundUrl: storefrontBackgroundUrl,
        onlinePayEnabled: onlinePayEnabled,
        paystackGatewayEnabled: paystackGatewayEnabled,
        paystackPublicKey: paystackPublicKey,
        onlineProcessingFeePercent: onlineProcessingFeePercent,
        payOnDeliveryEnabled: payOnDeliveryEnabled,
        storefrontPayments: storefrontPayments,
        storefrontOrderTypes: storefrontOrderTypes,
        termsEnabled: termsEnabled,
        termsText: termsText,
        termsVersion: termsVersion,
        address: address,
        layout: layout ?? this.layout,
        takeOrders: takeOrders ?? this.takeOrders,
        menuSource: menuSource ?? this.menuSource,
        itemStyle: itemStyle ?? this.itemStyle,
        categoryStyle: categoryStyle ?? this.categoryStyle,
        showcase: showcase ?? this.showcase,
      );
}

class PublicFeatures {
  const PublicFeatures({
    required this.ordering,
    required this.giftPackages,
    required this.feedback,
    required this.buckets,
    this.welcome = true,
  });

  final bool ordering;
  final bool giftPackages;
  final bool feedback;

  /// Soups & Stew Buckets storefront section (own welcome-screen action).
  final bool buckets;

  /// false = the store opens straight on its menu, and the welcome screen (with
  /// the actions only it offers) is gone. Missing → shown, as before the toggle.
  final bool welcome;

  /// Whether a visitor lands on the menu. A store that also switched Place Order
  /// off has no menu to land on, so it keeps its welcome screen (which says so).
  bool get opensOnMenu => !welcome && ordering;

  factory PublicFeatures.fromJson(Map<String, dynamic> json) => PublicFeatures(
        // ordering defaults to true (store can take orders unless told otherwise)
        ordering: asBool(json['ordering'], true),
        giftPackages: asBool(json['giftPackages']),
        feedback: asBool(json['feedback']),
        buckets: asBool(json['buckets']),
        welcome: asBool(json['welcome'], true),
      );
}

// ---------------------------------------------------------------------------
// Delivery zones
// ---------------------------------------------------------------------------

/// A customer-selectable delivery zone (from the public `storefront-config`).
/// `deliveryFee` and `minOrderAmount` are **major-currency doubles** (the server
/// `listActivePublic()` returns them via `fromCents`), NOT cents.
class DeliveryZone {
  const DeliveryZone({
    required this.id,
    required this.name,
    required this.deliveryFee,
    required this.minOrderAmount,
    this.description,
    this.areas = const [],
    this.estimatedTime = 0,
  });

  final String id;
  final String name;
  final double deliveryFee;
  final double minOrderAmount;
  final String? description;
  final List<String> areas;
  final int estimatedTime;

  factory DeliveryZone.fromJson(Map<String, dynamic> json) => DeliveryZone(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        deliveryFee: asDouble(json['deliveryFee']),
        minOrderAmount: asDouble(json['minOrderAmount']),
        description: asStringOrNull(json['description']),
        areas: (json['areas'] is List)
            ? (json['areas'] as List).map((e) => e.toString()).toList()
            : const [],
        estimatedTime: asInt(json['estimatedTime']),
      );
}

// ---------------------------------------------------------------------------
// Coupons
// ---------------------------------------------------------------------------

class CouponValidationResult {
  const CouponValidationResult({
    required this.valid,
    this.reason,
    this.code,
    this.name,
    this.appliesTo,
    this.discountAmount,
    this.itemDiscount,
    this.deliveryDiscount,
  });

  final bool valid;
  final String? reason;
  final String? code;
  final String? name;
  final String? appliesTo; // ORDER_ITEMS | DELIVERY_FEE | ENTIRE_ORDER
  final double? discountAmount;
  final double? itemDiscount;
  final double? deliveryDiscount;

  factory CouponValidationResult.fromJson(Map<String, dynamic> json) =>
      CouponValidationResult(
        valid: asBool(json['valid']),
        reason: asStringOrNull(json['reason']),
        code: asStringOrNull(json['code']),
        name: asStringOrNull(json['name']),
        appliesTo: asStringOrNull(json['appliesTo']),
        discountAmount: asDoubleOrNull(json['discountAmount']),
        itemDiscount: asDoubleOrNull(json['itemDiscount']),
        deliveryDiscount: asDoubleOrNull(json['deliveryDiscount']),
      );
}

// ---------------------------------------------------------------------------
// Order create / response / tracking
// ---------------------------------------------------------------------------

/// One line of a create-order request.
class PublicOrderLine {
  const PublicOrderLine({
    required this.productId,
    required this.quantity,
    this.notes,
    this.modifiers = const [],
  });

  final String productId;
  final int quantity;
  final String? notes;

  /// Selected modifiers reduced to the wire shape `{ modifierId, groupId }`.
  final List<SelectedModifier> modifiers;

  Map<String, dynamic> toJson() => {
        'productId': productId,
        'quantity': quantity,
        if (notes != null && notes!.isNotEmpty) 'notes': notes,
        if (modifiers.isNotEmpty)
          'modifiers': modifiers
              .map((m) => {'modifierId': m.modifierId, 'groupId': m.groupId})
              .toList(),
      };
}

class OrderLineSummary {
  const OrderLineSummary({
    required this.name,
    required this.quantity,
    required this.unitPrice,
    required this.total,
  });

  final String name;
  final int quantity;
  final double unitPrice;
  final double total;

  factory OrderLineSummary.fromJson(Map<String, dynamic> json) =>
      OrderLineSummary(
        name: (json['name'] ?? '').toString(),
        quantity: asInt(json['quantity']),
        unitPrice: asDouble(json['unitPrice']),
        total: asDouble(json['total']),
      );
}

class PublicOrderResponse {
  const PublicOrderResponse({
    required this.orderId,
    required this.orderNumber,
    required this.status,
    required this.orderType,
    required this.total,
    required this.items,
  });

  final String orderId;
  final String orderNumber;
  final String status;
  final StoreOrderType orderType;
  final double total;
  final List<OrderLineSummary> items;

  int get itemCount => items.fold(0, (s, i) => s + i.quantity);

  factory PublicOrderResponse.fromJson(Map<String, dynamic> json) =>
      PublicOrderResponse(
        orderId: (json['orderId'] ?? '').toString(),
        orderNumber: (json['orderNumber'] ?? '').toString(),
        status: (json['status'] ?? 'PENDING').toString(),
        orderType: StoreOrderType.fromWire(asStringOrNull(json['orderType'])),
        total: asDouble(json['total']),
        items: asMapList(json['items']).map(OrderLineSummary.fromJson).toList(),
      );
}

class OrderTrackingResponse {
  const OrderTrackingResponse({
    required this.orderNumber,
    required this.status,
    required this.orderType,
    required this.customerName,
    required this.items,
    required this.subtotal,
    required this.deliveryFee,
    required this.tax,
    required this.total,
    this.createdAt,
    this.confirmedAt,
    this.preparingAt,
    this.readyAt,
    this.deliveredAt,
    this.paymentStatus,
  });

  final String orderNumber;
  final String status;
  final StoreOrderType orderType;
  final String customerName;
  final List<OrderLineSummary> items;
  final double subtotal;
  final double deliveryFee;
  final double tax;
  final double total;
  final DateTime? createdAt;
  final DateTime? confirmedAt;
  final DateTime? preparingAt;
  final DateTime? readyAt;
  final DateTime? deliveredAt;
  final String? paymentStatus;

  factory OrderTrackingResponse.fromJson(Map<String, dynamic> json) {
    final customer = json['customer'];
    return OrderTrackingResponse(
      orderNumber: (json['orderNumber'] ?? '').toString(),
      status: (json['status'] ?? 'PENDING').toString(),
      orderType: StoreOrderType.fromWire(asStringOrNull(json['orderType'])),
      customerName: customer is Map ? (customer['name'] ?? '').toString() : '',
      items: asMapList(json['items']).map(OrderLineSummary.fromJson).toList(),
      subtotal: asDouble(json['subtotal']),
      deliveryFee: asDouble(json['deliveryFee']),
      tax: asDouble(json['tax']),
      total: asDouble(json['total']),
      createdAt: asDateOrNull(json['createdAt']),
      confirmedAt: asDateOrNull(json['confirmedAt']),
      preparingAt: asDateOrNull(json['preparingAt']),
      readyAt: asDateOrNull(json['readyAt']),
      deliveredAt: asDateOrNull(json['deliveredAt']),
      paymentStatus: asStringOrNull(json['paymentStatus']),
    );
  }
}

// ---------------------------------------------------------------------------
// Payments (Paystack)
// ---------------------------------------------------------------------------

class PaymentInitResult {
  const PaymentInitResult({
    required this.accessCode,
    required this.reference,
    required this.authorizationUrl,
  });

  final String accessCode;
  final String reference;
  final String authorizationUrl;

  factory PaymentInitResult.fromJson(Map<String, dynamic> json) =>
      PaymentInitResult(
        accessCode: (json['accessCode'] ?? '').toString(),
        reference: (json['reference'] ?? '').toString(),
        authorizationUrl: (json['authorizationUrl'] ?? '').toString(),
      );
}

class PaymentVerifyResult {
  const PaymentVerifyResult({
    required this.verified,
    required this.status,
    required this.amount,
    required this.reference,
    this.batch,
  });

  final bool verified;
  final String status;
  final double amount;
  final String reference;

  /// Present only when the verified reference was a multi-day batch (`ORDB-…`).
  final PaymentVerifyBatch? batch;

  factory PaymentVerifyResult.fromJson(Map<String, dynamic> json) =>
      PaymentVerifyResult(
        verified: asBool(json['verified']),
        status: (json['status'] ?? '').toString(),
        amount: asDouble(json['amount']),
        reference: (json['reference'] ?? '').toString(),
        batch: json['batch'] is Map<String, dynamic>
            ? PaymentVerifyBatch.fromJson(json['batch'] as Map<String, dynamic>)
            : null,
      );
}

/// The batch summary returned by a multi-day payment verification.
class PaymentVerifyBatch {
  const PaymentVerifyBatch({required this.batchId, required this.orders});

  final String batchId;
  final List<PaymentVerifyBatchOrder> orders;

  factory PaymentVerifyBatch.fromJson(Map<String, dynamic> json) => PaymentVerifyBatch(
        batchId: (json['batchId'] ?? '').toString(),
        orders: asMapList(json['orders'])
            .map(PaymentVerifyBatchOrder.fromJson)
            .toList(),
      );
}

class PaymentVerifyBatchOrder {
  const PaymentVerifyBatchOrder({required this.trackingCode, required this.deliveryDate});

  final String trackingCode;
  final String deliveryDate;

  factory PaymentVerifyBatchOrder.fromJson(Map<String, dynamic> json) =>
      PaymentVerifyBatchOrder(
        trackingCode: (json['trackingCode'] ?? '').toString(),
        deliveryDate: (json['deliveryDate'] ?? '').toString(),
      );
}

// ---------------------------------------------------------------------------
// Gift packages
// ---------------------------------------------------------------------------

class GiftPackageItem {
  const GiftPackageItem({
    required this.id,
    required this.productId,
    required this.quantity,
    required this.isOptional,
    required this.isDefault,
    required this.productName,
    this.productImage,
    this.productPrice = 0,
  });

  final String id;
  final String productId;
  final int quantity;
  final bool isOptional;
  final bool isDefault;
  final String productName;
  final String? productImage;
  final double productPrice;

  factory GiftPackageItem.fromJson(Map<String, dynamic> json) {
    final p = json['product'];
    final product = p is Map<String, dynamic> ? p : const <String, dynamic>{};
    return GiftPackageItem(
      id: (json['id'] ?? '').toString(),
      productId: (json['productId'] ?? product['id'] ?? '').toString(),
      quantity: asInt(json['quantity'], 1),
      isOptional: asBool(json['isOptional']),
      isDefault: asBool(json['isDefault']),
      productName: (product['name'] ?? '').toString(),
      productImage: asStringOrNull(product['image']),
      productPrice: asDouble(product['sellingPrice']),
    );
  }
}

class PublicGiftPackage {
  const PublicGiftPackage({
    required this.id,
    required this.name,
    required this.price,
    required this.allowCustomization,
    this.description,
    this.compareAtPrice,
    this.image,
    this.occasions = const [],
    this.items = const [],
  });

  final String id;
  final String name;
  final double price;
  final bool allowCustomization;
  final String? description;
  final double? compareAtPrice;
  final String? image;
  final List<String> occasions;
  final List<GiftPackageItem> items;

  factory PublicGiftPackage.fromJson(Map<String, dynamic> json) =>
      PublicGiftPackage(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        price: asDouble(json['price']),
        allowCustomization: asBool(json['allowCustomization']),
        description: asStringOrNull(json['description']),
        compareAtPrice: asDoubleOrNull(json['compareAtPrice']),
        image: asStringOrNull(json['image']),
        occasions: (json['occasions'] is List)
            ? (json['occasions'] as List).map((e) => e.toString()).toList()
            : const [],
        items: asMapList(json['items']).map(GiftPackageItem.fromJson).toList(),
      );
}

class GiftOrderResponse {
  const GiftOrderResponse({
    required this.orderId,
    required this.orderNumber,
    required this.status,
    required this.total,
    required this.items,
  });

  final String orderId;
  final String orderNumber;
  final String status;
  final double total;
  final List<OrderLineSummary> items;

  factory GiftOrderResponse.fromJson(Map<String, dynamic> json) =>
      GiftOrderResponse(
        orderId: (json['orderId'] ?? '').toString(),
        orderNumber: (json['orderNumber'] ?? '').toString(),
        status: (json['status'] ?? 'PENDING').toString(),
        total: asDouble(json['total']),
        items: asMapList(json['items']).map(OrderLineSummary.fromJson).toList(),
      );
}

// ---------------------------------------------------------------------------
// Feedback
// ---------------------------------------------------------------------------

class FeedbackOption {
  const FeedbackOption({
    required this.id,
    required this.label,
    required this.sentiment,
    required this.action,
    this.iconName,
    this.nextQuestionId,
    this.followUpPrompt,
  });

  final String id;
  final String label;
  final String sentiment; // POSITIVE | NEUTRAL | NEGATIVE
  final String action; // NEXT_QUESTION | THANK_YOU | FOLLOW_UP_TEXT
  final String? iconName;
  final String? nextQuestionId;
  final String? followUpPrompt;

  factory FeedbackOption.fromJson(Map<String, dynamic> json) => FeedbackOption(
        id: (json['id'] ?? '').toString(),
        label: (json['label'] ?? '').toString(),
        sentiment: (json['sentiment'] ?? 'NEUTRAL').toString(),
        action: (json['action'] ?? 'NEXT_QUESTION').toString(),
        iconName: asStringOrNull(json['iconName']),
        nextQuestionId: asStringOrNull(json['nextQuestionId']),
        followUpPrompt: asStringOrNull(json['followUpPrompt']),
      );
}

class FeedbackQuestion {
  const FeedbackQuestion({
    required this.id,
    required this.text,
    required this.type,
    required this.isRequired,
    this.placeholder,
    this.options = const [],
  });

  final String id;
  final String text;
  final String type; // ICON_CARDS | TEXT_INPUT | RATING
  final bool isRequired;
  final String? placeholder;
  final List<FeedbackOption> options;

  factory FeedbackQuestion.fromJson(Map<String, dynamic> json) =>
      FeedbackQuestion(
        id: (json['id'] ?? '').toString(),
        text: (json['text'] ?? '').toString(),
        type: (json['type'] ?? 'ICON_CARDS').toString(),
        isRequired: asBool(json['isRequired']),
        placeholder: asStringOrNull(json['placeholder']),
        options: asMapList(json['options']).map(FeedbackOption.fromJson).toList(),
      );
}

class FeedbackFormData {
  const FeedbackFormData({
    required this.id,
    required this.title,
    required this.questions,
    this.description,
  });

  final String id;
  final String title;
  final List<FeedbackQuestion> questions;
  final String? description;

  factory FeedbackFormData.fromJson(Map<String, dynamic> json) =>
      FeedbackFormData(
        id: (json['id'] ?? '').toString(),
        title: (json['title'] ?? 'Feedback').toString(),
        description: asStringOrNull(json['description']),
        // Server returns questions already ordered by sortOrder.
        questions:
            asMapList(json['questions']).map(FeedbackQuestion.fromJson).toList(),
      );
}
