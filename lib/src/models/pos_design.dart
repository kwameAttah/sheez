/// How the till's selling screen LOOKS — the shop's choice in Settings → POS
/// design. Only the look changes: cart, checkout, prices and stock never read
/// any of this.
///
/// Stored as four optional strings on `settings/store` (`posItemStyle`,
/// `posCategoryStyle`, `posTextSize`, `posImageSize`). **Absent means today**:
/// a missing, unknown or corrupt value resolves to the first value of its enum,
/// which is exactly how the till looked before the setting existed.
library;

/// How products are listed.
enum PosItemStyle {
  /// Photo cards in a grid (the original).
  cards('CARDS', 'Cards'),

  /// Compact rows: a small photo beside the name and price.
  tiles('TILES', 'Tiles');

  const PosItemStyle(this.wire, this.label);
  final String wire;
  final String label;

  static PosItemStyle fromWire(Object? v) => _byWire(values, v, (e) => e.wire);
}

/// How categories are offered.
enum PosCategoryStyle {
  /// A chip row above the products (the original).
  chips('CHIPS', 'Chips'),

  /// A card per category, tapped before its products (one more step).
  cards('CARDS', 'Cards');

  const PosCategoryStyle(this.wire, this.label);
  final String wire;
  final String label;

  static PosCategoryStyle fromWire(Object? v) =>
      _byWire(values, v, (e) => e.wire);
}

/// How big the names and prices are.
enum PosTextSize {
  normal('NORMAL', 'Normal', 1.0),
  small('SMALL', 'Small', 0.88),
  large('LARGE', 'Large', 1.2),
  xlarge('XLARGE', 'Extra large', 1.4);

  const PosTextSize(this.wire, this.label, this.scale);
  final String wire;
  final String label;

  /// Multiplier applied to the till's menu text.
  final double scale;

  static PosTextSize fromWire(Object? v) => _byWire(values, v, (e) => e.wire);

  /// Smallest → largest, for the settings picker.
  static const ordered = [small, normal, large, xlarge];
}

/// How big the product photos are.
enum PosImageSize {
  normal('NORMAL', 'Normal'),
  small('SMALL', 'Small'),

  /// No photo at all — the most items per screen.
  none('NONE', 'Hidden');

  const PosImageSize(this.wire, this.label);
  final String wire;
  final String label;

  static PosImageSize fromWire(Object? v) => _byWire(values, v, (e) => e.wire);
}

T _byWire<T>(List<T> values, Object? v, String Function(T) wire) {
  final s = v is String ? v.trim().toUpperCase() : '';
  for (final e in values) {
    if (wire(e) == s) return e;
  }
  return values.first;
}

class PosDesign {
  const PosDesign({
    this.itemStyle = PosItemStyle.cards,
    this.categoryStyle = PosCategoryStyle.chips,
    this.textSize = PosTextSize.normal,
    this.imageSize = PosImageSize.normal,
  });

  final PosItemStyle itemStyle;
  final PosCategoryStyle categoryStyle;
  final PosTextSize textSize;
  final PosImageSize imageSize;

  /// Reads the four keys straight off the store-settings JSON.
  factory PosDesign.fromJson(Map<String, dynamic> json) => PosDesign(
        itemStyle: PosItemStyle.fromWire(json['posItemStyle']),
        categoryStyle: PosCategoryStyle.fromWire(json['posCategoryStyle']),
        textSize: PosTextSize.fromWire(json['posTextSize']),
        imageSize: PosImageSize.fromWire(json['posImageSize']),
      );

  /// The settings patch for this design.
  Map<String, dynamic> toJson() => {
        'posItemStyle': itemStyle.wire,
        'posCategoryStyle': categoryStyle.wire,
        'posTextSize': textSize.wire,
        'posImageSize': imageSize.wire,
      };

  /// True when the till looks exactly as it did before POS design existed.
  bool get isDefault => this == const PosDesign();

  PosDesign copyWith({
    PosItemStyle? itemStyle,
    PosCategoryStyle? categoryStyle,
    PosTextSize? textSize,
    PosImageSize? imageSize,
  }) =>
      PosDesign(
        itemStyle: itemStyle ?? this.itemStyle,
        categoryStyle: categoryStyle ?? this.categoryStyle,
        textSize: textSize ?? this.textSize,
        imageSize: imageSize ?? this.imageSize,
      );

  @override
  bool operator ==(Object other) =>
      other is PosDesign &&
      other.itemStyle == itemStyle &&
      other.categoryStyle == categoryStyle &&
      other.textSize == textSize &&
      other.imageSize == imageSize;

  @override
  int get hashCode => Object.hash(itemStyle, categoryStyle, textSize, imageSize);
}
