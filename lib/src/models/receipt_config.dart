import '../core/utils/json_utils.dart';

/// Printer / paper profile the receipt is formatted for.
enum ReceiptPaperType {
  thermal58('THERMAL_58', '58mm thermal'),
  thermal80('THERMAL_80', '80mm thermal'),
  a4('A4', 'A4 / office printer');

  const ReceiptPaperType(this.wire, this.label);
  final String wire;
  final String label;

  static ReceiptPaperType fromWire(String? v) => ReceiptPaperType.values
      .firstWhere((e) => e.wire == v, orElse: () => ReceiptPaperType.thermal80);
}

enum ReceiptFontScale {
  small('SMALL', 'Small', 0.85),
  medium('MEDIUM', 'Medium', 1.0),
  large('LARGE', 'Large', 1.2);

  const ReceiptFontScale(this.wire, this.label, this.factor);
  final String wire;
  final String label;
  final double factor;

  static ReceiptFontScale fromWire(String? v) => ReceiptFontScale.values
      .firstWhere((e) => e.wire == v, orElse: () => ReceiptFontScale.medium);
}

/// The three receipt outputs a sale can produce, each independently configured.
enum ReceiptCopy {
  customer('CUSTOMER', "Customer copy"),
  cashier('CASHIER', "Cashier copy"),
  kitchen('KITCHEN', 'Kitchen ticket');

  const ReceiptCopy(this.wire, this.label);
  final String wire;
  final String label;

  static ReceiptCopy fromWire(String? v) => ReceiptCopy.values
      .firstWhere((e) => e.wire == v, orElse: () => ReceiptCopy.customer);
}

/// The orderable / toggleable blocks of a receipt.
enum ReceiptSection {
  logo('logo', 'Store logo'),
  businessName('businessName', 'Business name'),
  businessInfo('businessInfo', 'Address & phone'),
  headerText('headerText', 'Header message'),
  meta('meta', 'Receipt no. & date'),
  cashier('cashier', 'Served by (cashier)'),
  customer('customer', 'Customer'),
  items('items', 'Line items'),
  totals('totals', 'Totals (subtotal/tax/total)'),
  payment('payment', 'Payment & change'),
  footerText('footerText', 'Footer message'),
  wifi('wifi', 'Wi-Fi password'),
  qr('qr', 'QR code');

  const ReceiptSection(this.wire, this.label);
  final String wire;
  final String label;

  static ReceiptSection? fromWire(String? v) {
    for (final s in ReceiptSection.values) {
      if (s.wire == v) return s;
    }
    return null;
  }
}

/// One row in the receipt layout: which block, and whether it prints.
class ReceiptSectionSetting {
  const ReceiptSectionSetting(this.section, this.enabled);
  final ReceiptSection section;
  final bool enabled;

  ReceiptSectionSetting copyWith({bool? enabled}) =>
      ReceiptSectionSetting(section, enabled ?? this.enabled);

  Map<String, dynamic> toJson() => {'key': section.wire, 'enabled': enabled};
}

const List<ReceiptSection> _defaultOrder = [
  ReceiptSection.logo,
  ReceiptSection.businessName,
  ReceiptSection.businessInfo,
  ReceiptSection.headerText,
  ReceiptSection.meta,
  ReceiptSection.cashier,
  ReceiptSection.customer,
  ReceiptSection.items,
  ReceiptSection.totals,
  ReceiptSection.payment,
  ReceiptSection.footerText,
  ReceiptSection.wifi,
  ReceiptSection.qr,
];

/// Content + layout for a single receipt copy.
class ReceiptConfig {
  const ReceiptConfig({
    required this.enabled,
    required this.paperType,
    required this.fontScale,
    required this.showItemSku,
    required this.sections,
  });

  /// Whether this copy is printed at all.
  final bool enabled;
  final ReceiptPaperType paperType;
  final ReceiptFontScale fontScale;
  final bool showItemSku;

  /// Ordered list of sections with their enabled state (drives layout order).
  final List<ReceiptSectionSetting> sections;

  bool isEnabled(ReceiptSection s) =>
      sections.any((e) => e.section == s && e.enabled);

  ReceiptConfig copyWith({
    bool? enabled,
    ReceiptPaperType? paperType,
    ReceiptFontScale? fontScale,
    bool? showItemSku,
    List<ReceiptSectionSetting>? sections,
  }) =>
      ReceiptConfig(
        enabled: enabled ?? this.enabled,
        paperType: paperType ?? this.paperType,
        fontScale: fontScale ?? this.fontScale,
        showItemSku: showItemSku ?? this.showItemSku,
        sections: sections ?? this.sections,
      );

  static List<ReceiptSectionSetting> _sections(Set<ReceiptSection> on) =>
      [for (final s in _defaultOrder) ReceiptSectionSetting(s, on.contains(s))];

  /// Sensible starting layout for each copy.
  static ReceiptConfig defaultFor(ReceiptCopy copy) {
    switch (copy) {
      case ReceiptCopy.customer:
        return ReceiptConfig(
          enabled: true,
          paperType: ReceiptPaperType.thermal80,
          fontScale: ReceiptFontScale.medium,
          showItemSku: false,
          sections: _sections({
            ReceiptSection.logo,
            ReceiptSection.businessName,
            ReceiptSection.businessInfo,
            ReceiptSection.headerText,
            ReceiptSection.meta,
            ReceiptSection.customer,
            ReceiptSection.items,
            ReceiptSection.totals,
            ReceiptSection.payment,
            ReceiptSection.footerText,
          }),
        );
      case ReceiptCopy.cashier:
        // Merchant's record — everything, including who served it.
        return ReceiptConfig(
          enabled: true,
          paperType: ReceiptPaperType.thermal80,
          fontScale: ReceiptFontScale.medium,
          showItemSku: true,
          sections: _sections({
            ReceiptSection.businessName,
            ReceiptSection.meta,
            ReceiptSection.cashier,
            ReceiptSection.customer,
            ReceiptSection.items,
            ReceiptSection.totals,
            ReceiptSection.payment,
          }),
        );
      case ReceiptCopy.kitchen:
        // Prep ticket — no money. Big font; items + who/where.
        return ReceiptConfig(
          enabled: false,
          paperType: ReceiptPaperType.thermal80,
          fontScale: ReceiptFontScale.large,
          showItemSku: false,
          sections: _sections({
            ReceiptSection.businessName,
            ReceiptSection.meta,
            ReceiptSection.cashier,
            ReceiptSection.customer,
            ReceiptSection.items,
          }),
        );
    }
  }

  factory ReceiptConfig.fromJson(Map<String, dynamic>? json, ReceiptCopy copy) {
    if (json == null) return defaultFor(copy);

    final rawSections = asMapList(json['sections']);
    final parsed = <ReceiptSectionSetting>[];
    final seen = <ReceiptSection>{};
    for (final m in rawSections) {
      final section = ReceiptSection.fromWire(m['key'] as String?);
      if (section == null || seen.contains(section)) continue;
      parsed.add(ReceiptSectionSetting(section, asBool(m['enabled'], true)));
      seen.add(section);
    }
    // Append any sections introduced after this config was saved (disabled),
    // so new blocks don't silently vanish for existing tenants.
    for (final s in _defaultOrder) {
      if (!seen.contains(s)) parsed.add(ReceiptSectionSetting(s, false));
    }

    return ReceiptConfig(
      enabled: asBool(json['enabled'], true),
      paperType: ReceiptPaperType.fromWire(json['paperType'] as String?),
      fontScale: ReceiptFontScale.fromWire(json['fontScale'] as String?),
      showItemSku: asBool(json['showItemSku']),
      sections: parsed.isEmpty ? defaultFor(copy).sections : parsed,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'paperType': paperType.wire,
        'fontScale': fontScale.wire,
        'showItemSku': showItemSku,
        'sections': [for (final s in sections) s.toJson()],
      };
}

/// The full set of per-copy receipt configs, stored tenant-wide.
class ReceiptTemplates {
  const ReceiptTemplates(this._byCopy);

  final Map<ReceiptCopy, ReceiptConfig> _byCopy;

  ReceiptConfig forCopy(ReceiptCopy copy) =>
      _byCopy[copy] ?? ReceiptConfig.defaultFor(copy);

  bool get isEmpty => _byCopy.isEmpty;

  ReceiptTemplates withCopy(ReceiptCopy copy, ReceiptConfig config) =>
      ReceiptTemplates({..._byCopy, copy: config});

  static ReceiptTemplates get defaults => ReceiptTemplates({
        for (final c in ReceiptCopy.values) c: ReceiptConfig.defaultFor(c),
      });

  factory ReceiptTemplates.fromJson(Map<String, dynamic>? json) {
    if (json == null) return defaults;
    return ReceiptTemplates({
      for (final c in ReceiptCopy.values)
        c: ReceiptConfig.fromJson(json[c.wire] as Map<String, dynamic>?, c),
    });
  }

  Map<String, dynamic> toJson() =>
      {for (final c in ReceiptCopy.values) c.wire: forCopy(c).toJson()};
}
