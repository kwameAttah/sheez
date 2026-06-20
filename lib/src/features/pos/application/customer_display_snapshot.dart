import '../../../models/store_settings.dart';
import 'cart_controller.dart';

/// One line shown on the customer-facing display.
class CustomerDisplayLine {
  const CustomerDisplayLine({
    required this.name,
    required this.quantity,
    required this.lineTotal,
  });

  final String name;
  final int quantity;
  final double lineTotal;

  Map<String, dynamic> toJson() => {
        'name': name,
        'quantity': quantity,
        'lineTotal': lineTotal,
      };

  factory CustomerDisplayLine.fromJson(Map<String, dynamic> json) =>
      CustomerDisplayLine(
        name: (json['name'] ?? '').toString(),
        quantity: (json['quantity'] as num?)?.toInt() ?? 0,
        lineTotal: (json['lineTotal'] as num?)?.toDouble() ?? 0,
      );
}

/// Immutable, self-contained snapshot of what the customer-facing screen should
/// show. It carries everything the second display needs (branding, currency,
/// line items, total) so the secondary Flutter engine can render purely from
/// transferred data — no network or auth in the secondary isolate.
class CustomerDisplaySnapshot {
  const CustomerDisplaySnapshot({
    required this.storeName,
    required this.currencySymbol,
    required this.lines,
    required this.subtotal,
    this.logo,
  });

  final String storeName;
  final String? logo;
  final String currencySymbol;
  final List<CustomerDisplayLine> lines;
  final double subtotal;

  /// True when there is nothing in the active cart — the display shows a
  /// welcome / idle state instead of an order.
  bool get isIdle => lines.isEmpty;

  int get itemCount => lines.fold(0, (sum, l) => sum + l.quantity);

  /// Build from the live POS cart + the tenant's store settings.
  factory CustomerDisplaySnapshot.fromCart(
    CartState cart,
    StoreSettings settings,
  ) =>
      CustomerDisplaySnapshot(
        storeName: settings.name,
        logo: settings.logo,
        currencySymbol: settings.currencySymbol,
        subtotal: cart.subtotal,
        lines: [
          for (final l in cart.lines)
            CustomerDisplayLine(
              name: l.product.name,
              quantity: l.quantity,
              lineTotal: l.lineTotal,
            ),
        ],
      );

  Map<String, dynamic> toJson() => {
        'storeName': storeName,
        'logo': logo,
        'currencySymbol': currencySymbol,
        'subtotal': subtotal,
        'lines': [for (final l in lines) l.toJson()],
      };

  factory CustomerDisplaySnapshot.fromJson(Map<String, dynamic> json) =>
      CustomerDisplaySnapshot(
        storeName: (json['storeName'] ?? '').toString(),
        logo: json['logo']?.toString(),
        currencySymbol: (json['currencySymbol'] ?? '₵').toString(),
        subtotal: (json['subtotal'] as num?)?.toDouble() ?? 0,
        lines: [
          for (final l in (json['lines'] as List? ?? const []))
            CustomerDisplayLine.fromJson(
                Map<String, dynamic>.from(l as Map)),
        ],
      );

  /// An empty/idle snapshot for a given store (used as the initial state on the
  /// second screen before any cart activity).
  factory CustomerDisplaySnapshot.idle({
    required String storeName,
    String? logo,
    String currencySymbol = '₵',
  }) =>
      CustomerDisplaySnapshot(
        storeName: storeName,
        logo: logo,
        currencySymbol: currencySymbol,
        lines: const [],
        subtotal: 0,
      );
}
