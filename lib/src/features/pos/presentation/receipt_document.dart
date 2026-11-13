import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../models/receipt_config.dart';
import '../../../models/sale.dart';
import '../../../models/store_settings.dart';
import 'receipt_html.dart';
import 'web_printer_stub.dart' if (dart.library.js_interop) 'web_printer.dart';

/// Builds a receipt PDF for a completed [Sale], laid out per a single copy's
/// [ReceiptConfig] — paper/printer type, font size, and which blocks print and
/// in what order. Used after checkout, when reprinting from sales history, and
/// for the live preview in receipt settings.
Future<Uint8List> buildReceiptPdf(
    Sale sale, StoreSettings settings, ReceiptConfig config) async {
  final cfg = config.sections.isEmpty
      ? ReceiptConfig.defaultFor(ReceiptCopy.customer)
      : config;

  // Kitchen-style tickets hide money: when Totals is off, drop line prices too.
  final showLinePrices = cfg.isEnabled(ReceiptSection.totals);

  final format = switch (cfg.paperType) {
    ReceiptPaperType.thermal58 => PdfPageFormat.roll57,
    ReceiptPaperType.thermal80 => PdfPageFormat.roll80,
    ReceiptPaperType.a4 => PdfPageFormat.a4,
  };
  final scale = cfg.fontScale.factor;
  double fs(double base) => base * scale;

  final symbol = settings.currencySymbol;
  String money(double v) => '$symbol${v.toStringAsFixed(2)}';
  final dateStr = DateFormat('dd MMM yyyy · HH:mm').format(sale.createdAt);

  // Logo is async + may fail (bad URL / not an image) — load defensively.
  pw.ImageProvider? logo;
  if (cfg.isEnabled(ReceiptSection.logo)) {
    logo = await _loadLogo(settings.logo);
  }

  // The amount always prints whole; at the biggest sizes on a narrow roll the
  // label wraps instead (same rule as the web receipt).
  pw.Widget line(String label, String value, {bool bold = false}) => pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Expanded(
            child: pw.Text(label,
                style: pw.TextStyle(
                    fontSize: fs(9),
                    fontWeight:
                        bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
          ),
          pw.SizedBox(width: 4),
          pw.Text(value,
              style: pw.TextStyle(
                  fontSize: fs(9),
                  fontWeight:
                      bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
        ],
      );

  pw.Widget? section(ReceiptSection s) {
    switch (s) {
      case ReceiptSection.logo:
        return logo == null
            ? null
            : pw.Center(child: pw.Image(logo, height: fs(38)));
      case ReceiptSection.businessName:
        return pw.Center(
          child: pw.Text(settings.name,
              style: pw.TextStyle(
                  fontSize: fs(14), fontWeight: pw.FontWeight.bold)),
        );
      case ReceiptSection.businessInfo:
        final parts = [
          if ((settings.address ?? '').isNotEmpty) settings.address!,
          if ((settings.phone ?? '').isNotEmpty) settings.phone!,
        ];
        if (parts.isEmpty) return null;
        return pw.Center(
          child: pw.Text(parts.join('\n'),
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: fs(8))),
        );
      case ReceiptSection.headerText:
        if ((settings.receiptHeader ?? '').isEmpty) return null;
        return pw.Center(
          child: pw.Text(settings.receiptHeader!,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: fs(8))),
        );
      case ReceiptSection.meta:
        return pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(sale.receiptNumber, style: pw.TextStyle(fontSize: fs(9))),
            pw.Text(dateStr, style: pw.TextStyle(fontSize: fs(8))),
          ],
        );
      case ReceiptSection.cashier:
        final name = sale.user?.name;
        if (name == null || name.isEmpty) return null;
        return pw.Text('Served by $name', style: pw.TextStyle(fontSize: fs(8)));
      case ReceiptSection.customer:
        final c = sale.customer;
        if (c == null) return null;
        final label =
            [c.name, if ((c.phone ?? '').isNotEmpty) c.phone!].join(' · ');
        return pw.Text('Customer: $label', style: pw.TextStyle(fontSize: fs(8)));
      case ReceiptSection.items:
        return pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Divider(thickness: 0.5),
            for (final it in sale.items)
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 1),
                child: pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Expanded(
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text(
                              '${it.quantity.toStringAsFixed(0)} x ${it.productName}',
                              style: pw.TextStyle(fontSize: fs(9))),
                          if (cfg.showItemSku && (it.productSku ?? '').isNotEmpty)
                            pw.Text(it.productSku!,
                                style: pw.TextStyle(
                                    fontSize: fs(8), color: PdfColors.grey700)),
                          for (final m in it.modifiers)
                            pw.Text('  + ${m.modifierName}',
                                style: pw.TextStyle(
                                    fontSize: fs(8), color: PdfColors.grey700)),
                        ],
                      ),
                    ),
                    if (showLinePrices)
                      pw.Text(money(it.total),
                          style: pw.TextStyle(fontSize: fs(9))),
                  ],
                ),
              ),
            pw.Divider(thickness: 0.5),
          ],
        );
      case ReceiptSection.totals:
        return pw.Column(children: [
          line('Subtotal', money(sale.subtotal)),
          if (sale.discount > 0) line('Discount', '-${money(sale.discount)}'),
          if (sale.tax > 0) line('Tax', money(sale.tax)),
          line('Total', money(sale.total), bold: true),
        ]);
      case ReceiptSection.payment:
        // Show each split-payment line when present; otherwise the single method.
        final payLines = sale.payments.isNotEmpty
            ? [
                for (final p in sale.payments)
                  line(p.paymentMethod.label, money(p.amount))
              ]
            : [line(sale.paymentMethod.label, money(sale.amountPaid))];
        return pw.Column(children: [
          ...payLines,
          if (sale.change > 0) line('Change', money(sale.change)),
        ]);
      case ReceiptSection.footerText:
        final text = (settings.receiptFooter ?? '').isNotEmpty
            ? settings.receiptFooter!
            : 'Thank you!';
        return pw.Center(
          child: pw.Text(text,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: fs(8))),
        );
      case ReceiptSection.wifi:
        final wifiName = (settings.wifiName ?? '').trim();
        final wifiPass = (settings.wifiPassword ?? '').trim();
        if (wifiName.isEmpty && wifiPass.isEmpty) return null;
        final lines = <String>[
          if (wifiName.isNotEmpty) 'Wi-Fi: $wifiName',
          if (wifiPass.isNotEmpty)
            wifiName.isNotEmpty ? 'Password: $wifiPass' : 'Wi-Fi Password: $wifiPass',
        ];
        return pw.Center(
          child: pw.Text(lines.join('\n'),
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: fs(9))),
        );
      case ReceiptSection.qr:
        return pw.Center(
          child: pw.BarcodeWidget(
            barcode: pw.Barcode.qrCode(),
            data: sale.receiptNumber,
            width: fs(58),
            height: fs(58),
            drawText: false,
          ),
        );
    }
  }

  final blocks = <pw.Widget>[];
  for (final entry in cfg.sections) {
    if (!entry.enabled) continue;
    final w = section(entry.section);
    if (w == null) continue;
    if (blocks.isNotEmpty) blocks.add(pw.SizedBox(height: fs(4)));
    blocks.add(w);
  }
  // Thermal rolls end on a tear-off line, matching the web receipt (see
  // wrapReceiptCopy): whatever the print service adds after it isn't the
  // customer's. A4 sheets aren't torn.
  if (cfg.paperType != ReceiptPaperType.a4) {
    blocks
      ..add(pw.SizedBox(height: 5 * PdfPageFormat.mm))
      ..add(pw.Divider(thickness: 1, borderStyle: pw.BorderStyle.dashed));
  }

  final doc = pw.Document();
  // Inset the content horizontally by the configured side margin (mm → pts) so
  // the native print / direct-thermal path matches the web layout's edge gap.
  // A4 keeps the default. See ReceiptConfig.sideMarginMm.
  final sideMm =
      cfg.paperType == ReceiptPaperType.a4 ? 0.0 : clampSideMargin(cfg.sideMarginMm);
  doc.addPage(
    pw.Page(
      pageFormat: format,
      margin: pw.EdgeInsets.symmetric(
          horizontal: sideMm * PdfPageFormat.mm, vertical: 8),
      build: (context) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: blocks,
      ),
    ),
  );
  return doc.save();
}

Future<pw.ImageProvider?> _loadLogo(String? logo) async {
  if (logo == null || logo.isEmpty) return null;
  try {
    if (logo.startsWith('http')) {
      return await networkImage(logo);
    }
    final b64 = logo.contains(',') ? logo.split(',').last : logo;
    return pw.MemoryImage(base64Decode(b64));
  } catch (_) {
    return null; // never block a receipt on a bad logo
  }
}

/// Prints every **enabled** receipt copy (Customer / Cashier / Kitchen) for
/// [sale]; falls back to the Customer copy if none are enabled.
///
/// On **web** all enabled copies are combined into a **single** print document —
/// each copy on its own page (see `wrapReceiptCopy` + `buildReceiptPrintCss`) —
/// so they come out as separate receipts in one print job (one preview, not one
/// per copy). The document is injected into the live page and printed via
/// `window.print()` ([printReceiptHtml]). This is deliberate: the `printing`
/// package's web plugin won't open a print dialog on any browser whose
/// user-agent contains "Mobile" — it downloads the PDF instead. A hidden iframe
/// prints the host app screen (Android rasterizes the top-level document), and a
/// new tab fails because Android's print spooler reads from the live document and
/// closing the tab tears it down mid-print. Injecting into the live page + a
/// `@media print` stylesheet that hides everything else avoids all three. Works
/// offline (no pdf.js CDN) and runs synchronously.
///
/// On **mobile/desktop (native)** each enabled copy is sent as its own
/// `Printing.layoutPdf` job (native print sheet / thermal printers).
Future<void> printEnabledReceipts(Sale sale, StoreSettings settings) async {
  final enabled = ReceiptCopy.values
      .where((c) => settings.receiptTemplates.forCopy(c).enabled)
      .toList();
  final copies = enabled.isEmpty ? [ReceiptCopy.customer] : enabled;

  if (kIsWeb) {
    printReceiptHtml(
      buildReceiptsInnerHtml(sale, settings, copies),
      buildReceiptPrintCss(settings.receiptTemplates.forCopy(copies.first)),
    );
    return;
  }

  for (final c in copies) {
    final cfg = settings.receiptTemplates.forCopy(c);
    await Printing.layoutPdf(onLayout: (_) => buildReceiptPdf(sale, settings, cfg));
  }
}
