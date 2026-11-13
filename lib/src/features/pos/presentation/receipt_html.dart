import 'package:intl/intl.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../models/receipt_config.dart';
import '../../../models/sale.dart';
import '../../../models/store_settings.dart';

/// Default id of the container the receipt is injected into for web printing.
const String receiptPrintRootId = 'fb-receipt-print-root';

/// Default id of the container the receipt is rendered into for the on-screen
/// web preview (see [buildReceiptScreenCss] and receipt_preview_web.dart).
const String receiptPreviewRootId = 'fb-receipt-preview-root';

/// Builds the inner HTML for a [Sale] receipt — the ordered receipt blocks only
/// (no `<html>/<head>/<style>`), laid out per a single copy's [ReceiptConfig].
///
/// This is the web counterpart of `buildReceiptPdf`. It is deliberately
/// **synchronous** and dependency-free: the QR is an inline SVG and the logo a
/// plain `<img src>`, so the whole receipt can be injected into the live page
/// and printed inside the user's tap gesture (see `printReceiptHtml`). It is
/// injected into a container element and shown only under `@media print` (see
/// [buildReceiptPrintCss]) — printing the live document, not a new tab, is the
/// only thing Android's print spooler handles reliably.
String buildReceiptInnerHtml(
    Sale sale, StoreSettings settings, ReceiptConfig config) {
  final cfg = config.sections.isEmpty
      ? ReceiptConfig.defaultFor(ReceiptCopy.customer)
      : config;

  // Kitchen-style tickets hide money: when Totals is off, drop line prices too.
  final showLinePrices = cfg.isEnabled(ReceiptSection.totals);

  final symbol = settings.currencySymbol;
  String money(double v) => '$symbol${v.toStringAsFixed(2)}';
  final dateStr = DateFormat('dd MMM yyyy · HH:mm').format(sale.createdAt);

  String row(String label, String value, {bool bold = false}) {
    final style = bold ? ' style="font-weight:700"' : '';
    return '<div class="row"$style><span>${_esc(label)}</span>'
        '<span>${_esc(value)}</span></div>';
  }

  String? section(ReceiptSection s) {
    switch (s) {
      case ReceiptSection.logo:
        final src = _logoSrc(settings.logo);
        return src == null
            ? null
            : '<div class="center"><img class="logo" alt="" src="${_esc(src)}"></div>';
      case ReceiptSection.businessName:
        return '<div class="center biz">${_esc(settings.name)}</div>';
      case ReceiptSection.businessInfo:
        final parts = [
          if ((settings.address ?? '').isNotEmpty) settings.address!,
          if ((settings.phone ?? '').isNotEmpty) settings.phone!,
        ];
        if (parts.isEmpty) return null;
        return '<div class="center muted">'
            '${parts.map(_esc).join('<br>')}</div>';
      case ReceiptSection.headerText:
        if ((settings.receiptHeader ?? '').isEmpty) return null;
        return '<div class="center muted">${_esc(settings.receiptHeader!)}</div>';
      case ReceiptSection.meta:
        return '<div>${_esc(sale.receiptNumber)}'
            '<div class="muted">${_esc(dateStr)}</div></div>';
      case ReceiptSection.cashier:
        final name = sale.user?.name;
        if (name == null || name.isEmpty) return null;
        return '<div class="muted">Served by ${_esc(name)}</div>';
      case ReceiptSection.customer:
        final c = sale.customer;
        if (c == null) return null;
        final label =
            [c.name, if ((c.phone ?? '').isNotEmpty) c.phone!].join(' · ');
        return '<div class="muted">Customer: ${_esc(label)}</div>';
      case ReceiptSection.items:
        final rows = <String>[];
        for (final it in sale.items) {
          final lines = <String>[
            '<div>${_esc('${it.quantity.toStringAsFixed(0)} x ${it.productName}')}</div>',
            if (cfg.showItemSku && (it.productSku ?? '').isNotEmpty)
              '<div class="sub">${_esc(it.productSku!)}</div>',
            for (final m in it.modifiers)
              '<div class="sub indent">+ ${_esc(m.modifierName)}</div>',
          ];
          rows.add(
            '<div class="item"><div class="item-name">${lines.join()}</div>'
            '${showLinePrices ? '<div class="item-price">${_esc(money(it.total))}</div>' : ''}'
            '</div>',
          );
        }
        return '<hr>${rows.join('<div class="item-sep"></div>')}<hr>';
      case ReceiptSection.totals:
        return '${row('Subtotal', money(sale.subtotal))}'
            '${sale.discount > 0 ? row('Discount', '-${money(sale.discount)}') : ''}'
            '${sale.tax > 0 ? row('Tax', money(sale.tax)) : ''}'
            '${row('Total', money(sale.total), bold: true)}';
      case ReceiptSection.payment:
        // Show each split-payment line when present; otherwise the single method.
        final payRows = sale.payments.isNotEmpty
            ? sale.payments
                .map((p) => row(p.paymentMethod.label, money(p.amount)))
                .join()
            : row(sale.paymentMethod.label, money(sale.amountPaid));
        return '$payRows'
            '${sale.change > 0 ? row('Change', money(sale.change)) : ''}';
      case ReceiptSection.footerText:
        final text = (settings.receiptFooter ?? '').isNotEmpty
            ? settings.receiptFooter!
            : 'Thank you!';
        return '<div class="center muted">${_esc(text)}</div>';
      case ReceiptSection.wifi:
        final wifiName = (settings.wifiName ?? '').trim();
        final wifiPass = (settings.wifiPassword ?? '').trim();
        if (wifiName.isEmpty && wifiPass.isEmpty) return null;
        final lines = <String>[
          if (wifiName.isNotEmpty) 'Wi-Fi: ${_esc(wifiName)}',
          if (wifiPass.isNotEmpty)
            wifiName.isNotEmpty
                ? 'Password: ${_esc(wifiPass)}'
                : 'Wi-Fi Password: ${_esc(wifiPass)}',
        ];
        return '<div class="center">${lines.join('<br>')}</div>';
      case ReceiptSection.qr:
        // toSvg returns a full, trusted <svg> element — not user data, so it is
        // intentionally not escaped. The QR payload (receipt number) is safe.
        final svg = pw.Barcode.qrCode()
            .toSvg(sale.receiptNumber, width: 58, height: 58, drawText: false);
        return '<div class="center qr">$svg</div>';
    }
  }

  final blocks = <String>[];
  for (final entry in cfg.sections) {
    if (!entry.enabled) continue;
    final html = section(entry.section);
    if (html == null) continue;
    blocks.add('<div class="block">$html</div>');
  }
  return blocks.join();
}

/// Combines all enabled [copies] into the HTML for a single print job.
///
/// A single copy is rendered as-is. When more than one copy prints, each copy is
/// labelled with its type ([ReceiptCopy.label]) at the top and separated from the
/// previous one by a dotted divider, so the receipts are obvious to tell apart
/// and tear off. See `.copy-label` / `.copy-sep` in [buildReceiptPrintCss].
String buildReceiptsInnerHtml(
    Sale sale, StoreSettings settings, List<ReceiptCopy> copies) {
  final multi = copies.length > 1;
  final parts = <String>[];
  for (var i = 0; i < copies.length; i++) {
    final c = copies[i];
    final cfg = settings.receiptTemplates.forCopy(c);
    if (multi && i > 0) parts.add('<div class="copy-sep"></div>');
    final label = multi ? '<div class="copy-label">${_esc(c.label)}</div>' : '';
    parts.add(
      wrapReceiptCopy('$label${buildReceiptInnerHtml(sale, settings, cfg)}', cfg),
    );
  }
  return parts.join();
}

/// Wraps a single copy's [innerHtml] in a `.copy` block carrying that copy's
/// printable width and font scale (from [config]), so multiple enabled copies
/// can share one print document — see [buildReceiptsInnerHtml].
String wrapReceiptCopy(String innerHtml, ReceiptConfig config) {
  final cfg = config.sections.isEmpty
      ? ReceiptConfig.defaultFor(ReceiptCopy.customer)
      : config;
  // Base body font in px (× font-scale). Sized up for thermal legibility: at
  // small sizes RawBT's rasterizer renders glyphs as mostly anti-aliased gray
  // edges so text reads faint even at weight 700; larger glyphs print darker.
  final px = (13.0 * cfg.fontScale.factor).toStringAsFixed(2);
  // Lay the copy out at the paper width minus a side margin each side, centered
  // on the page. The page itself comes from the print dialog, not from us (see
  // the NOTE in buildReceiptPrintCss). The centered inset leaves a real gap on
  // both edges so the amount column always prints; the margin is tenant-tunable
  // per copy (receipt settings) for printers that still clip.
  final margin = clampSideMargin(cfg.sideMarginMm);
  final (paperMm, isThermal) = switch (cfg.paperType) {
    ReceiptPaperType.thermal58 => (58.0, true),
    ReceiptPaperType.thermal80 => (80.0, true),
    ReceiptPaperType.a4 => (0.0, false),
  };
  final style = isThermal
      ? 'width:${(paperMm - 2 * margin).toStringAsFixed(1)}mm;margin:0 auto;font-size:${px}px'
      : 'max-width:100%;margin:0 auto;font-size:${px}px';
  // A thermal copy ends on a tear-off line. The print service can add its own
  // text after our page (RawBT's free version prints a licence notice), so the
  // line marks where the customer's receipt ends. A4 sheets aren't torn.
  final tear = isThermal ? '<div class="tear"></div>' : '';
  // At the two biggest sizes a name beside its price gets about half a line,
  // which broke names one word per line on 80mm and clipped them to a letter
  // or two on 58mm. Those copies stack instead (see the `.big` rules): the name
  // takes the whole line and the price sits under it on the right. Large and
  // below keep the side-by-side layout exactly.
  final big = cfg.fontScale.factor >= ReceiptFontScale.xlarge.factor;
  return '<div class="copy${big ? ' big' : ''}" style="$style">'
      '$innerHtml$tear</div>';
}

/// Builds the print stylesheet for receipts laid out per [config] (a
/// representative copy, used for the `@page` paper), scoped to the injected
/// container `#`[rootId].
///
/// The receipt is hidden on screen and revealed only when printing; under
/// `@media print` every other direct child of `<body>` (the Flutter app) is
/// hidden so the printout contains only the receipt(s). All receipt rules are
/// scoped under `#rootId` and confined to `@media print`, so they never affect
/// the live app's on-screen styling.
String buildReceiptPrintCss(ReceiptConfig config,
    {String rootId = receiptPrintRootId}) {
  final cfg = config.sections.isEmpty
      ? ReceiptConfig.defaultFor(ReceiptCopy.customer)
      : config;

  // NOTE: Chrome DROPS the thermal `size: 80mm auto` (`auto` can't pair with a
  // length — CSSOM reads size "" while margin "0px"), so the page is whatever
  // the print dialog / print service hands over and the copy is centered inside
  // THAT. A receipt printing in the left ~2/3 of an 80mm roll is RawBT set to
  // 58mm (384 dots; its own notice wraps at ~32 chars) — fix it in RawBT, the
  // side margin cannot. Only `margin: 0` (and A4's size) take effect here.
  final pageSize = switch (cfg.paperType) {
    ReceiptPaperType.thermal58 => '58mm auto',
    ReceiptPaperType.thermal80 => '80mm auto',
    ReceiptPaperType.a4 => 'A4',
  };
  final r = '#$rootId';

  return '''
$r { display: none; }
@media print {
  @page { size: $pageSize; margin: 0; }
  html, body {
    margin: 0 !important;
    padding: 0 !important;
    background: #fff !important;
    height: auto !important;
    overflow: visible !important;
  }
  body > :not($r) { display: none !important; }
  $r {
    display: block !important;
    line-height: 1.3;
    color: #000;
    /* Thermal printers dither grays/thin strokes into a faint pattern, so the
       whole receipt is pure black and bold to print dark and crisp. */
    font-weight: 700;
    font-family: ui-monospace, "Courier New", Courier, monospace;
    -webkit-print-color-adjust: exact;
    print-color-adjust: exact;
  }
  $r * { box-sizing: border-box; color: #000 !important; }
  /* Each enabled copy carries its own width + font-size (see wrapReceiptCopy).
     When several print, they are labelled and split by a dotted divider so the
     receipts are obvious to tell apart and tear off on the continuous roll. */
  $r .copy { padding: 2mm 3mm; }
  $r .copy-sep { border-top: 2px dotted #000; margin: 5mm 3mm; }
  $r .copy-label {
    text-align: center;
    font-weight: 700;
    font-size: 1.1em;
    text-transform: uppercase;
    letter-spacing: 1px;
    padding-bottom: 2mm;
  }
  $r .center { text-align: center; }
  /* Secondary lines (date, served by, customer, options, SKU) stay close to
     the body size: at 78-85% they were the lines customers could not read. */
  $r .muted { font-size: 0.92em; }
  $r .sub { font-size: 0.9em; }
  $r .indent { padding-left: 8px; }
  $r .biz { font-weight: 700; font-size: 1.55em; line-height: 1.15; }
  $r .row { display: flex; justify-content: space-between; gap: 8px; }
  /* The amount must always print: the value never shrinks, the label truncates. */
  $r .row > span:first-child { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  $r .row > span:last-child { flex-shrink: 0; padding-left: 6px; }
  $r .block + .block { margin-top: 0.5em; }
  $r hr { border: 0; border-top: 1px dashed #000; margin: 4px 0; }
  /* Lighter dotted rule between individual line items (the dashed hr marks the
     section boundaries). */
  $r .item-sep { border-top: 1px dotted #000; margin: 4px 0; }
  /* Tear-off line ending a thermal copy: heavier than the section rules, with
     room above so tearing along it never clips the last printed line. */
  $r .tear { border-top: 2px dashed #000; margin-top: 5mm; }
  $r .item { display: flex; justify-content: space-between; align-items: flex-start; gap: 8px; page-break-inside: avoid; }
  /* A word longer than the name column breaks onto the next line instead of
     being clipped (58mm at Large printed "grille" for "grilled"). */
  $r .item-name { flex: 1; min-width: 0; overflow: hidden; overflow-wrap: anywhere; }
  $r .item-price { white-space: nowrap; flex-shrink: 0; padding-left: 6px; }
  $r .logo { max-height: 46px; max-width: 100%; }
  $r .qr svg { width: 58px; height: 58px; }
  /* Extra large / Largest: stack instead of squeezing (see wrapReceiptCopy). */
  $r .big .item { display: block; }
  $r .big .item-name { overflow: visible; overflow-wrap: anywhere; }
  $r .big .item-price { text-align: right; padding-left: 0; }
  $r .big .row { flex-wrap: wrap; }
  $r .big .row > span:first-child { white-space: normal; overflow: visible; text-overflow: clip; overflow-wrap: anywhere; }
  $r .big .row > span:last-child { margin-left: auto; }
  $r img { display: inline-block; }
}''';
}

/// Builds the **on-screen** stylesheet for the receipt preview, scoped to the
/// container `#`[rootId].
///
/// This is the screen counterpart of [buildReceiptPrintCss]: it carries the same
/// visual class rules (laid out by [buildReceiptInnerHtml] / [wrapReceiptCopy])
/// but is **not** confined to `@media print` and never hides the page, so the
/// receipt can be shown live inside an `HtmlElementView` (see
/// receipt_preview_web.dart) — the web preview that replaces `PdfPreview`, which
/// can't raster a PDF on web without pdf.js. Each `.copy` block carries its own
/// printable width + font scale inline (from [wrapReceiptCopy]), so the preview
/// tracks the selected paper type and font size exactly like the printout.
///
/// Every rule stays scoped under `#rootId` (same id-prefix technique as
/// [buildReceiptPrintCss]) so the preview never leaks into the live app.
String buildReceiptScreenCss({String rootId = receiptPreviewRootId}) {
  final r = '#$rootId';
  return '''
$r {
  display: block;
  box-sizing: border-box;
  width: 100%;
  height: 100%;
  overflow: auto;
  padding: 16px 8px;
  background: transparent;
}
$r .copy {
  margin: 0 auto;
  max-width: 100%;
  background: #fff;
  color: #1a1a1a;
  font-family: ui-monospace, "Courier New", Courier, monospace;
  line-height: 1.3;
  padding: 12px 14px;
  border-radius: 4px;
  box-shadow: 0 1px 8px rgba(0, 0, 0, 0.15);
}
$r .copy * { box-sizing: border-box; }
$r .copy-sep { border-top: 2px dotted #1a1a1a; margin: 16px 10px; }
$r .copy-label {
  text-align: center;
  font-weight: 700;
  font-size: 1.1em;
  text-transform: uppercase;
  letter-spacing: 1px;
  padding-bottom: 8px;
}
$r .center { text-align: center; }
$r .muted { font-size: 0.92em; color: #555; }
$r .sub { font-size: 0.9em; color: #666; }
$r .indent { padding-left: 8px; }
$r .biz { font-weight: 700; font-size: 1.55em; line-height: 1.15; }
$r .row { display: flex; justify-content: space-between; gap: 8px; }
$r .row > span:first-child { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
$r .row > span:last-child { flex-shrink: 0; padding-left: 6px; }
$r .block + .block { margin-top: 0.5em; }
$r hr { border: 0; border-top: 1px dashed #1a1a1a; margin: 4px 0; }
$r .item-sep { border-top: 1px dotted #1a1a1a; margin: 4px 0; }
$r .tear { border-top: 2px dashed #1a1a1a; margin-top: 5mm; }
$r .item { display: flex; justify-content: space-between; align-items: flex-start; gap: 8px; }
$r .item-name { flex: 1; min-width: 0; overflow: hidden; overflow-wrap: anywhere; }
$r .item-price { white-space: nowrap; flex-shrink: 0; padding-left: 6px; }
$r .logo { max-height: 46px; max-width: 100%; }
$r .qr svg { width: 58px; height: 58px; }
$r .big .item { display: block; }
$r .big .item-name { overflow: visible; overflow-wrap: anywhere; }
$r .big .item-price { text-align: right; padding-left: 0; }
$r .big .row { flex-wrap: wrap; }
$r .big .row > span:first-child { white-space: normal; overflow: visible; text-overflow: clip; overflow-wrap: anywhere; }
$r .big .row > span:last-child { margin-left: auto; }
$r img { display: inline-block; }
''';
}

/// Resolves [logo] to an `<img>`-usable src: HTTP URLs and `data:` URIs pass
/// through; a bare base64 payload (optionally `data:...,`-prefixed) is wrapped.
/// Mirrors `_loadLogo`'s comma split. A broken/missing image simply renders
/// nothing and never blocks the receipt.
String? _logoSrc(String? logo) {
  if (logo == null || logo.isEmpty) return null;
  if (logo.startsWith('http') || logo.startsWith('data:')) return logo;
  final b64 = logo.contains(',') ? logo.split(',').last : logo;
  return 'data:image/png;base64,$b64';
}

/// Escapes tenant-entered text for safe interpolation into HTML (text or
/// double-quoted attribute context).
String _esc(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');
