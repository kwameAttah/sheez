import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import 'receipt_html.dart';

/// Renders a receipt [innerHtml] — the *same* HTML the app prints on web (see
/// `buildReceiptInnerHtml` / `wrapReceiptCopy`) — inside an [HtmlElementView],
/// styled by the scoped on-screen [css] (see [buildReceiptScreenCss]).
///
/// Web-only; selected via conditional import (native uses `PdfPreview`, which
/// works there because the OS rasterizes the PDF). On web `PdfPreview` shows
/// "Unable to display the document" because the printing package needs pdf.js,
/// which the app intentionally does not load — so the preview is rendered from
/// HTML instead, matching what actually prints on web.
///
/// [signature] changes whenever the receipt config changes, which re-renders the
/// HTML in place (no new platform view).
Widget buildReceiptPreview({
  required String innerHtml,
  required String css,
  required String signature,
}) =>
    _ReceiptHtmlPreview(innerHtml: innerHtml, css: css, signature: signature);

// Each preview instance registers its own view factory under a unique type, so
// re-entering the page (a fresh instance) never collides with a stale factory.
int _viewTypeCounter = 0;

class _ReceiptHtmlPreview extends StatefulWidget {
  const _ReceiptHtmlPreview({
    required this.innerHtml,
    required this.css,
    required this.signature,
  });

  final String innerHtml;
  final String css;
  final String signature;

  @override
  State<_ReceiptHtmlPreview> createState() => _ReceiptHtmlPreviewState();
}

class _ReceiptHtmlPreviewState extends State<_ReceiptHtmlPreview> {
  late final String _viewType = 'fb-receipt-preview-${_viewTypeCounter++}';
  late final web.HTMLElement _host;

  @override
  void initState() {
    super.initState();
    _host = web.document.createElement('div') as web.HTMLElement;
    // Carry the id the scoped screen CSS targets (see buildReceiptScreenCss).
    _host.id = receiptPreviewRootId;
    _host.style
      ..width = '100%'
      ..height = '100%';
    _render();
    ui_web.platformViewRegistry
        .registerViewFactory(_viewType, (int viewId) => _host);
  }

  @override
  void didUpdateWidget(_ReceiptHtmlPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The signature folds in css + innerHtml, so it changes on every edit.
    if (oldWidget.signature != widget.signature ||
        oldWidget.innerHtml != widget.innerHtml ||
        oldWidget.css != widget.css) {
      _render();
    }
  }

  // The <style> rules are all scoped to #receiptPreviewRootId, so injecting the
  // style inside the host (rather than the document head) keeps it self-contained
  // and torn down with the element.
  void _render() =>
      _host.innerHTML = '<style>${widget.css}</style>${widget.innerHtml}'.toJS;

  @override
  Widget build(BuildContext context) => HtmlElementView(viewType: _viewType);
}
